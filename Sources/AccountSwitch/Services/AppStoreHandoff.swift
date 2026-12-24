import AppKit
import Observation
import OSLog

@MainActor
@Observable
final class AppStoreHandoff {
    enum Cue: String {
        case success = "Glass", stopped = "Pop", attention = "Tink", failure = "Basso"

        func play() {
            guard let sound = NSSound(named: rawValue) else { return }
            sound.volume = 0.45
            sound.play()
        }
    }

    private let notify: (Cue) -> Void

    init(notify: @escaping (Cue) -> Void = { _ in }) {
        self.notify = notify
    }

    struct Feedback {
        let id = UUID()
        var text: String
        var failed = false
        var needsAccess = false
        var canRetry = false
        var canCopyLogin = false
        var canOpenStore = false
        var isTransient = false
        var completion: Cue?
        var cue: Cue { completion ?? (failed ? .failure : .attention) }
    }

    struct SwitchProgress: Sendable {
        fileprivate let update: @MainActor @Sendable (AppStoreLogin.Stage) -> Void

        @MainActor func callAsFunction(_ stage: AppStoreLogin.Stage) {
            update(stage)
        }
    }

    private static let logger = Logger(subsystem: "org.accountswitch.AccountSwitch", category: "AppStoreHandoff")
    private var waitingForRouteCleanup = false
    private var routeWarning: SurgeAuthenticationRoute.Warning?
    private var opening = false
    private var switchTask: Task<Void, Never>?
    private var switchID: UUID?
    @ObservationIgnored private var retryAction: (() -> Void)?
    @ObservationIgnored private var releaseVerification: (() -> Void)?
    private(set) var target: AccountProfile?
    private(set) var stage: AppStoreLogin.Stage?
    private var switchResult: Feedback? {
        didSet { if let switchResult { notify(switchResult.cue) } }
    }

    private(set) var feedback: Feedback? {
        get {
            guard var result = switchResult, let routeWarning else { return switchResult }
            result.text += "\n未启用 Surge 备用策略。\(routeWarning.rawValue)"
            result.isTransient = false
            return result
        }
        set { switchResult = newValue }
    }
    private(set) var signOutConfirmed = false
    private(set) var isStopping = false
    var stopConfirmationRequested = false

    var isBusy: Bool { opening || switchTask != nil }
    var switchingProfileID: UUID? { switchTask == nil ? nil : target?.id }
    var loginAwaitingSignOut: String? {
        guard switchTask != nil, !signOutConfirmed, case .waitingForSignOut(let login) = stage else { return nil }
        return login
    }

    var canStopFromCard: Bool {
        guard switchTask != nil, !isStopping else { return false }
        if signOutConfirmed { return true }
        switch stage {
        case .checkingAccess, .waitingForSignOut(.some), nil: return false
        default: return true
        }
    }

    var stopConfirmationMessage: String {
        switch stage {
        case .signingOut, .waitingForApple, .waitingForVerification:
            "AccountSwitch 将停止后续操作。已发出的请求仍由 App Store 处理。"
        case .fillingPassword:
            "AccountSwitch 将停止本次切换，并尝试清除本次已填入的密码。"
        default:
            "AccountSwitch 将停止本次账号切换。"
        }
    }

    func open() async throws {
        guard !isBusy else { return }
        opening = true
        defer { opening = false }
        _ = try await launch()
    }

    func switchTo(_ profile: AccountProfile,
                  approval: AccountAuthorization.PasswordApproval, progress: SwitchProgress) async throws -> AppStoreLogin.Outcome {
        guard let id = switchID else { throw CancellationError() }
        try Task.checkCancellation()
        progress(.checkingAccess)
        let passwordStatus = try await AccountPasswordVault.shared.status(for: profile)
        guard passwordStatus == .saved else {
            throw passwordStatus == .missing ? AccountPasswordVault.Failure.missing : .differentLogin
        }
        try Task.checkCancellation()
        let wasActive = NSApp.isActive
        let app = try await launch(activates: false)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(8)
        while !app.isFinishedLaunching {
            guard !app.isTerminated, clock.now < deadline else { throw AppStoreLogin.Failure.notReady }
            try await Task.sleep(for: .milliseconds(100))
        }
        let route = SurgeAuthenticationRoute.shared
        let result: Result<AppStoreLogin.Outcome, any Error>
        do {
            let outcome = try await AppStoreLogin.submit(
                pid: app.processIdentifier, profile: profile, approval: approval,
                bringStoreForward: {
                    guard self.switchID == id else { throw CancellationError() }
                    try Task.checkCancellation()
                    if !app.isActive {
                        let reopened = try await self.launch()
                        guard reopened.processIdentifier == app.processIdentifier else { throw AppStoreLogin.Failure.notReady }
                    }
                    let deadline = clock.now + .seconds(5)
                    while !app.isActive {
                        guard !app.isTerminated, clock.now < deadline else { throw AppStoreLogin.Failure.notReady }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    try Task.checkCancellation()
                }, consumeSignOutConfirmation: {
                    guard self.switchID == id, self.signOutConfirmed, case .waitingForSignOut = self.stage else { return false }
                    self.stage = .signingOut
                    return true
                }, prepareConnection: {
                    try await self.prepareRoute(profile.surgePolicy, id: id)
                }
            ) {
                guard self.switchID == id else { return }
                progress($0)
                guard !self.isStopping else { return }
                switch $0 {
                case .waitingForSignOut(.some) where wasActive && app.isActive:
                    NSApp.activate()
                case .waitingForSignOut(nil):
                    if !app.isActive { app.activate() }
                default:
                    break
                }
            }
            result = .success(outcome)
        } catch {
            result = .failure(error)
        }
        let restored = await route.finish(id)
        if switchID == id { waitingForRouteCleanup = false }
        if !restored {
            if case .failure(AppStoreLogin.Failure.passwordCleanupUnconfirmed(let message)) = result {
                throw AppStoreLogin.Failure.passwordCleanupUnconfirmed(
                    "\(message) \(SurgeAuthenticationRoute.Failure.cleanupPending.localizedDescription)"
                )
            }
            throw SurgeAuthenticationRoute.Failure.cleanupPending
        }
        return try result.get()
    }

    private func prepareRoute(_ policy: String?, id: UUID) async throws -> Bool {
        guard switchID == id else { throw CancellationError() }
        waitingForRouteCleanup = policy != nil
        switch try await SurgeAuthenticationRoute.shared.prepare(policy: policy, for: id) {
        case .original: return false
        case .fallback: return true
        case .unavailable(let warning):
            routeWarning = warning
            return false
        }
    }

    func startSwitch(_ profile: AccountProfile, releaseVerification: (() -> Void)? = nil,
                     _ action: @escaping @MainActor (SwitchProgress) async throws -> AppStoreLogin.Outcome) {
        guard !isBusy else { return }
        let id = UUID()
        switchID = id
        waitingForRouteCleanup = false
        routeWarning = nil
        target = profile
        stage = nil
        feedback = nil
        retryAction = nil
        self.releaseVerification = releaseVerification
        signOutConfirmed = false
        stopConfirmationRequested = false
        let progress = SwitchProgress { [weak self] next in
            guard let self, self.switchID == id else { return }
            // Accept the submitted stage even if Stop raced the AX press. That
            // request cannot be recalled, and the completion message must say so.
            if self.isStopping {
                if case .waitingForApple = next { self.stage = next }
                return
            }
            if next.requiresAttention && self.stage?.requiresAttention != true { self.notify(.attention) }
            self.stage = next
        }
        switchTask = Task { [self] in
            // An operation stopped before password filling can finish after another starts.
            let result: Result<AppStoreLogin.Outcome, Error>
            do {
                try Task.checkCancellation()
                result = .success(try await action(progress))
            } catch {
                result = .failure(error)
            }
            guard switchID == id else { return }
            switchTask = nil
            switchID = nil
            stopConfirmationRequested = false
            let stopPending = isStopping
            isStopping = false
            self.releaseVerification = nil
            if stopPending, case .success = result {
                reportStopped()
                return
            }
            switch result {
            case .success(let outcome):
                switch outcome {
                case .alreadySignedIn: showBriefFeedback("App Store 已登录此账号。")
                case .signedIn: showBriefFeedback("App Store 已登录。")
                }
                Self.logger.notice("Account switch completed")
            case .failure(is CancellationError):
                reportStopped()
            case .failure(AppStoreLogin.Failure.accessibility):
                feedback = Feedback(text: AppStoreLogin.Failure.accessibility.localizedDescription,
                                    failed: true, needsAccess: true, canRetry: true)
            case .failure(AppStoreLogin.Failure.manualSignIn):
                feedback = Feedback(text: AppStoreLogin.Failure.manualSignIn.localizedDescription,
                                    canCopyLogin: true, canOpenStore: true)
            case .failure(AppStoreLogin.Failure.passwordCleanupUnconfirmed(let message)):
                feedback = Feedback(text: AppStoreLogin.Failure.passwordCleanupUnconfirmed(message).localizedDescription,
                                    failed: true, canOpenStore: true)
            case .failure(AppStoreLogin.Failure.submissionUnknown):
                feedback = Feedback(text: "登录结果未确认", canOpenStore: true)
            case .failure(AppStoreLogin.Failure.stillSignedOut):
                feedback = Feedback(text: "App Store 仍未登录", canOpenStore: true)
            case .failure(AppStoreLogin.Failure.verificationRequired):
                feedback = Feedback(text: "等待双重认证", canOpenStore: true)
            case .failure(SurgeAuthenticationRoute.Failure.cleanupPending):
                feedback = Feedback(text: SurgeAuthenticationRoute.Failure.cleanupPending.localizedDescription,
                                    failed: true, canRetry: true, canOpenStore: true)
            case .failure(let failure as AppStoreLogin.Failure) where failure.canRetry:
                feedback = Feedback(text: failure.localizedDescription, failed: true, canRetry: true)
            case .failure(let error):
                feedback = Feedback(text: (error as? LocalizedError)?.errorDescription ?? "无法完成切换，请重试。",
                                    failed: true)
                Self.logger.notice("Account switch failed: \(String(reflecting: type(of: error)), privacy: .public)")
            }
            if feedback?.canRetry == true {
                retryAction = { [weak self] in
                    self?.startSwitch(profile, releaseVerification: releaseVerification, action)
                }
            }
        }
    }

    func stopSwitch() {
        guard let switchTask, !isStopping else { return }
        signOutConfirmed = false
        stopConfirmationRequested = false
        if waitingForRouteCleanup || Self.needsStopDrain(stage) {
            // Keep ownership until the cancelled task has finished its narrowly scoped
            // cleanup; otherwise a late clear could touch the next attempt's input.
            isStopping = true
            switchTask.cancel()
            return
        }
        switchID = nil
        self.switchTask = nil
        switchTask.cancel()
        releaseVerification?()
        releaseVerification = nil
        reportStopped()
    }

    static func needsStopDrain(_ stage: AppStoreLogin.Stage?) -> Bool {
        switch stage {
        case .fillingPassword, .waitingForApple, .waitingForVerification: true
        default: false
        }
    }

    func confirmSignOut() {
        guard switchTask != nil, case .waitingForSignOut(let login?) = stage, !login.isEmpty else { return }
        signOutConfirmed = true
    }

    private func reportStopped() {
        switch stage {
        case .waitingForApple, .waitingForVerification:
            feedback = Feedback(text: "已停止等待。请在 App Store 查看已提交的登录结果。", completion: .stopped)
        case .signingOut: feedback = Feedback(text: "已停止切换。请在 App Store 查看是否已退出登录。", completion: .stopped)
        default: showBriefFeedback("已停止切换。", cue: .stopped)
        }
        Self.logger.notice("Account switch stopped")
    }

    private func showBriefFeedback(_ text: String, cue: Cue = .success) {
        let result = Feedback(text: text, isTransient: routeWarning == nil, completion: cue)
        feedback = result
        guard result.isTransient else { return }
        Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            guard let self, feedback?.id == result.id else { return }
            dismissSwitch()
        }
    }

    func dismissSwitch() {
        guard switchTask == nil else { return }
        target = nil
        feedback = nil
        retryAction = nil
    }

    func retrySwitch() { retryAction?() }

    func openAccessSettings() {
        let url = if #available(macOS 27.3, *) {
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
        } else {
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        }
        if let settings = URL(string: url) { NSWorkspace.shared.open(settings) }
    }

    private func launch(activates: Bool = true) async throws -> NSRunningApplication {
        let workspace = NSWorkspace.shared
        let identifier = "com.apple.AppStore"
        let url = URL(filePath: "/System/Applications/App Store.app", directoryHint: .isDirectory)
        guard Bundle(url: url)?.bundleIdentifier == identifier else {
            throw CocoaError(.fileNoSuchFile)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        let app = try await workspace.openApplication(at: url, configuration: configuration)
        guard app.bundleIdentifier == identifier, app.bundleURL?.standardizedFileURL == url.standardizedFileURL
        else { throw CocoaError(.fileNoSuchFile) }
        return app
    }

    static func copyLogin(_ login: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(login, forType: .string)
    }
}
