import Testing
@testable import AccountSwitch

@MainActor
struct SwitchProgressTests {
    @Test func optionalStagesShareStableSteps() {
        let stages: [AppStoreLogin.Stage] = [
            .checkingAccess, .waitingForSignOut(nil), .waitingForSignOut("example"), .signingOut,
            .checkingConnection, .openingSignIn, .fillingAccount, .fillingPassword,
            .waitingForApple, .waitingForVerification
        ]
        #expect(stages.map(\.step) == [2, 2, 2, 2, 3, 3, 3, 3, 4, 4])
        #expect(stages.filter(\.requiresAttention).count == 3)
    }

    @Test func cuesFollowOutcomes() async {
        var cues = [AppStoreHandoff.Cue]()
        let handoff = AppStoreHandoff(notify: { cues.append($0) })
        let profile = AccountProfile()
        handoff.startSwitch(profile) { update in
            update(.waitingForVerification)
            update(.waitingForVerification)
            return .signedIn
        }
        while handoff.isBusy { await Task.yield() }
        #expect(cues == [.attention, .success])
        handoff.startSwitch(profile) { _ in throw AppStoreLogin.Failure.manualSignIn }
        while handoff.isBusy { await Task.yield() }
        handoff.startSwitch(profile) { _ in throw AppStoreLogin.Failure.accessibility }
        while handoff.isBusy { await Task.yield() }
        handoff.startSwitch(profile) { _ in throw CancellationError() }
        while handoff.isBusy { await Task.yield() }
        #expect(cues == [.attention, .success, .attention, .failure, .stopped])
    }
}
