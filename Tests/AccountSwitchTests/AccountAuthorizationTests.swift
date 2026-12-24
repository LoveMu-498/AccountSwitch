import Foundation
import Testing
@testable import AccountSwitch

@MainActor
struct AccountAuthorizationTests {
    @Test(arguments: [false, true])
    func turningOffVerificationRequiresSuccessfulAuthentication(approved: Bool) async throws {
        let name = "AccountSwitchTests.\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        var prompts = 0
        let auth = AccountAuthorization(preferences: preferences) { _, method in
            prompts += 1
            #expect(method == .deviceOwner)
            #expect(preferences.object(forKey: AccountPreferences.verifyActions) == nil)
            return approved
        }
        try await auth.setVerificationRequired(false)
        #expect(prompts == 1)
        #expect(preferences.object(forKey: AccountPreferences.verifyActions) as? Bool == (approved ? false : nil))
    }

    @Test func turningVerificationBackOnDoesNotRequireAuthentication() async throws {
        let name = "AccountSwitchTests.\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        preferences.set(false, forKey: AccountPreferences.verifyActions)
        let auth = AccountAuthorization(preferences: preferences) { _, _ in
            Issue.record("Enabling the protection should not prompt")
            return false
        }
        try await auth.setVerificationRequired(true)
        #expect(preferences.bool(forKey: AccountPreferences.verifyActions))
    }

    @Test func cancelledAuthenticationCannotTurnOffVerification() async throws {
        let name = "AccountSwitchTests.\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let auth = AccountAuthorization(preferences: preferences) { _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        }
        let change = Task { try await auth.setVerificationRequired(false) }
        await #expect(throws: CancellationError.self) { try await change.value }
        #expect(preferences.object(forKey: AccountPreferences.verifyActions) == nil)
        #expect(!auth.isAuthenticating)
    }

    @Test func onlyTheRequestedActionIsActiveUntilVerificationEnds() async throws {
        let name = "AccountSwitchTests.\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        let (started, events) = AsyncStream<Void>.makeStream()
        let (replies, reply) = AsyncStream<Bool>.makeStream()
        let auth = AccountAuthorization(preferences: preferences) { _, method in
            #expect(method == .touchID)
            events.yield(())
            var responses = replies.makeAsyncIterator()
            return await responses.next() ?? false
        }
        let profileID = UUID()
        let operation = Task { try await auth.approvePasswordAction(.switchAccount(profileID), reason: "切换账号") }
        var startEvents = started.makeAsyncIterator()
        _ = await startEvents.next()
        #expect(auth.activeAction == .switchAccount(profileID))
        #expect(auth.isAuthenticating)
        let competingAction = try await auth.verify(.removeAccount(profileID), reason: "移除账号")
        #expect(!competingAction)
        reply.yield(false)
        reply.finish()
        #expect(try await operation.value == nil)
        #expect(auth.activeAction == nil)
    }

    @Test func stoppingReleasesTheUIBeforeVerificationReturnsAndIgnoresItsLateResult() async throws {
        let (requests, request) = AsyncStream<CheckedContinuation<Bool, Never>>.makeStream()
        let auth = AccountAuthorization { _, _ in await withCheckedContinuation { request.yield($0) } }
        let handoff = AppStoreHandoff()
        let first = AccountProfile(name: "First")
        let second = AccountProfile(name: "Second")
        let (firstFinished, finished) = AsyncStream<Void>.makeStream()
        handoff.startSwitch(first, releaseVerification: {
            auth.releaseSwitchVerification(for: first.id)
        }) { _ in
            defer { finished.yield(()) }
            _ = try await auth.approvePasswordAction(.switchAccount(first.id), reason: "切换账号")
            Issue.record("The stopped request must not advance")
            return .signedIn
        }
        var prompts = requests.makeAsyncIterator()
        let firstReply = try #require(await prompts.next())
        handoff.stopSwitch()
        #expect(!handoff.isBusy)
        #expect(!auth.isAuthenticating)
        #expect(handoff.feedback?.text == "已停止切换。")

        let (secondFinished, secondExit) = AsyncStream<Void>.makeStream()
        handoff.startSwitch(second) { _ in
            defer { secondExit.yield(()) }
            _ = try await auth.approvePasswordAction(.switchAccount(second.id), reason: "切换账号")
            return .alreadySignedIn
        }
        let secondReply = try #require(await prompts.next())
        firstReply.resume(returning: true)
        var firstExit = firstFinished.makeAsyncIterator()
        _ = await firstExit.next()
        #expect(handoff.switchingProfileID == second.id)
        #expect(handoff.feedback == nil)
        #expect(auth.activeAction == .switchAccount(second.id))

        secondReply.resume(returning: true)
        var secondExitEvents = secondFinished.makeAsyncIterator()
        _ = await secondExitEvents.next()
        #expect(handoff.feedback?.text == "App Store 已登录此账号。")
        #expect(!handoff.isBusy)
    }

    @Test func stoppingRetainsOwnershipOnlyDuringCredentialProcessing() {
        #expect(!AppStoreHandoff.needsStopDrain(nil)) // Touch ID remains immediately cancellable.
        #expect(!AppStoreHandoff.needsStopDrain(.fillingAccount))
        #expect(AppStoreHandoff.needsStopDrain(.fillingPassword))
        #expect(AppStoreHandoff.needsStopDrain(.waitingForApple))
        #expect(AppStoreHandoff.needsStopDrain(.waitingForVerification))
    }

    @Test(arguments: [false, true])
    func stoppingKeepsOwnerUntilCredentialCleanupReturns(alreadySubmitted: Bool) async throws {
        let handoff = AppStoreHandoff()
        let first = AccountProfile(name: "First")
        let second = AccountProfile(name: "Second")
        let (requests, request) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let (entered, enter) = AsyncStream<Void>.makeStream()
        handoff.startSwitch(first) { progress in
            progress(.fillingPassword)
            await withCheckedContinuation { request.yield($0) }
            #expect(Task.isCancelled)
            if alreadySubmitted { progress(.waitingForApple) }
            enter.yield(())
            try Task.checkCancellation()
            return .signedIn
        }
        var prompts = requests.makeAsyncIterator()
        let resume = try #require(await prompts.next())
        handoff.stopSwitch()
        #expect(handoff.isStopping)
        #expect(handoff.isBusy)
        #expect(handoff.switchingProfileID == first.id)
        #expect(!handoff.canStopFromCard)
        handoff.startSwitch(second) { _ in
            Issue.record("A second attempt cannot start while the first still owns the login form")
            return .signedIn
        }
        #expect(handoff.switchingProfileID == first.id)
        resume.resume()
        var phases = entered.makeAsyncIterator()
        _ = await phases.next()
        #expect(!handoff.isBusy)
        #expect(!handoff.isStopping)
        #expect(handoff.feedback?.text == (alreadySubmitted
            ? "已停止等待。请在 App Store 查看已提交的登录结果。"
            : "已停止切换。"))
    }

    @Test func uncertainCleanupSurfacesManualRecoveryAfterStopping() async throws {
        let handoff = AppStoreHandoff()
        let profile = AccountProfile(name: "Fixture")
        let (requests, request) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let (entered, enter) = AsyncStream<Void>.makeStream()
        handoff.startSwitch(profile) { progress in
            progress(.fillingPassword)
            await withCheckedContinuation { request.yield($0) }
            enter.yield(())
            throw AppStoreLogin.Failure.passwordCleanupUnconfirmed("已停止切换。")
        }
        var prompts = requests.makeAsyncIterator()
        let resume = try #require(await prompts.next())
        handoff.stopSwitch()
        resume.resume()
        var phases = entered.makeAsyncIterator()
        _ = await phases.next()
        #expect(!handoff.isBusy)
        #expect(handoff.feedback?.failed == true)
        #expect(handoff.feedback?.canOpenStore == true)
        #expect(handoff.feedback?.text.contains("清空密码框或关闭登录窗口") == true)
    }

    @Test func passwordOperationsAlwaysRequireTouchIDAndGrantOnlyOneUse() async throws {
        let name = "AccountSwitchTests.\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        preferences.set(false, forKey: AccountPreferences.verifyActions)
        var methodHistory: [AccountAuthorization.Method] = []
        let auth = AccountAuthorization(preferences: preferences) { _, method in
            methodHistory.append(method)
            return true
        }
        let id = UUID()
        let canMoveProfile = try await auth.verify(.removeAccount(id), reason: "移除账号")
        #expect(canMoveProfile)
        #expect(methodHistory.isEmpty)

        let cases: [(AccountAuthorization.Action, AccountAuthorization.PasswordOperation)] = [
            (.switchAccount(id), .read(id)),
            (.savePassword(id), .save(id)),
            (.removePassword(id), .remove(id)),
            (.permanentlyRemoveAccount(id), .remove(id))
        ]
        for (action, operation) in cases {
            let noOrdinaryApproval = try await auth.verify(action, reason: "钥匙串操作")
            #expect(!noOrdinaryApproval)
            let approval = try await auth.approvePasswordAction(action, reason: "钥匙串操作")
            let grant = try #require(approval)
            #expect(!grant.consume(for: .read(UUID())))
            let otherOperation: AccountAuthorization.PasswordOperation = operation == .read(id) ? .save(id) : .read(id)
            #expect(!grant.consume(for: otherOperation))
            #expect(grant.consume(for: operation))
            #expect(!grant.consume(for: operation))
        }
        #expect(methodHistory == [.touchID, .touchID, .touchID, .touchID])
    }
}
