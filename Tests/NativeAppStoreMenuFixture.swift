import AppKit
import Foundation

// Exercises AppStoreLogin against an isolated AppKit menu, including the disabled
// menu state that a real App Store window reports while in the background.
@MainActor
private final class StoreFixture: NSObject {
    private let folder: URL
    private let window = NSWindow(contentRect: NSRect(x: 160, y: 160, width: 360, height: 160),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let sessionItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var events: [String] = []

    init(folder: URL, signedIn: Bool) {
        self.folder = folder
        super.init()
        sessionItem.target = self
        sessionItem.title = signedIn ? "退出登录" : "登录"
        sessionItem.action = signedIn ? #selector(signOut) : #selector(openSignIn)
        if signedIn {
            window.title = "App Store 设置"
            let label = NSTextField(labelWithString: "你在App Store中以current@example.invalid身份登录。")
            label.frame = NSRect(x: 12, y: 40, width: 330, height: 24)
            window.contentView?.addSubview(label)
        } else {
            window.title = "Test Store"
        }
    }

    func run() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let bar = NSMenu()
        let appItem = NSMenuItem(title: "Fixture", action: nil, keyEquivalent: "")
        appItem.submenu = NSMenu(title: "Fixture")
        bar.addItem(appItem)
        let store = NSMenuItem(title: "商店", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "商店")
        menu.autoenablesItems = false
        menu.addItem(sessionItem)
        sessionItem.isEnabled = false
        store.submenu = menu
        bar.addItem(store)
        app.mainMenu = bar
        window.orderFrontRegardless()
        try String(ProcessInfo.processInfo.processIdentifier).write(
            to: folder.appending(path: "pid"), atomically: true, encoding: .utf8
        )
        let timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.enableMenuWhenRequested() }
        }
        defer { timer.invalidate() }
        app.run()
    }

    private func enableMenuWhenRequested() {
        guard !sessionItem.isEnabled,
              FileManager.default.fileExists(atPath: folder.appending(path: "foreground").path) else { return }
        sessionItem.isEnabled = true
        record("foreground")
    }

    @objc private func signOut() {
        record("sign-out")
        window.title = "Test Store"
        sessionItem.title = "登录"
        sessionItem.action = #selector(openSignIn)
    }

    @objc private func openSignIn() { record("open-sign-in") }

    private func record(_ event: String) {
        events.append(event)
        do {
            try events.joined(separator: "\n").write(to: folder.appending(path: "events"), atomically: true, encoding: .utf8)
        } catch {
            fputs("Could not record fixture menu event.\n", stderr)
            exit(2)
        }
    }
}

@main
private struct NativeAppStoreMenuCheck {
    private enum Failed: Error { case wrongProcess, noApproval, wrongEvents([String]), confirmationNotPresented, connectionOrder }

    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 4 else { exit(2) }
        let folder = URL(filePath: args[3], directoryHint: .isDirectory)
        if args[1] == "fixture" {
            let fixture = StoreFixture(folder: folder, signedIn: args[2] != "signed-out")
            try withExtendedLifetime(fixture) { try fixture.run() }
            return
        }

        let pidText = try String(contentsOf: folder.appending(path: "pid"), encoding: .utf8)
        guard let pid = Int32(pidText),
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "org.accountswitch.AccountSwitch.NativeMenuFixture"
        else { throw Failed.wrongProcess }
        let target = args[2] == "same" ? "current@example.invalid" : "target@example.invalid"
        let profile = AccountProfile(name: "Fixture target", login: target)
        let auth = AccountAuthorization { _, _ in true }
        guard let approval = try await auth.approvePasswordAction(.switchAccount(profile.id), reason: "Fixture")
        else { throw Failed.noApproval }

        let clock = ContinuousClock()
        var waitingForConfirmation = false
        var confirmed = false
        let connectionCheck = folder.appending(path: "connection-checked")
        let attempt = Task {
            try await AppStoreLogin.submit(pid: pid, profile: profile, approval: approval, bringStoreForward: {
                try Data().write(to: folder.appending(path: "foreground"), options: .atomic)
                let deadline = clock.now + .seconds(2)
                while !events(in: folder).contains("foreground"), clock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
            }, consumeSignOutConfirmation: {
                confirmed
            }, prepareConnection: {
                let prior = events(in: folder)
                guard !prior.contains("open-sign-in"), (args[2] == "switch") == prior.contains("sign-out")
                else { throw Failed.connectionOrder }
                try Data().write(to: connectionCheck, options: .atomic)
                return false
            }) { stage in
                if case .waitingForSignOut("current@example.invalid") = stage { waitingForConfirmation = true }
            }
        }
        defer { attempt.cancel() }
        if args[2] == "same" {
            guard case .alreadySignedIn = try await attempt.value, events(in: folder).isEmpty,
                  !FileManager.default.fileExists(atPath: connectionCheck.path)
            else { throw Failed.wrongEvents(events(in: folder)) }
        } else {
            if args[2] == "switch" {
                let deadline = clock.now + .seconds(5)
                while !waitingForConfirmation, clock.now < deadline {
                    try await Task.sleep(for: .milliseconds(30))
                }
                guard waitingForConfirmation else { throw Failed.confirmationNotPresented }
                guard events(in: folder).isEmpty else { throw Failed.wrongEvents(events(in: folder)) }
                confirmed = true
            }
            let deadline = clock.now + .seconds(8)
            while !events(in: folder).contains("open-sign-in"), clock.now < deadline {
                try await Task.sleep(for: .milliseconds(30))
            }
            let expected = args[2] == "switch"
                ? ["foreground", "sign-out", "open-sign-in"]
                : ["foreground", "open-sign-in"]
            let actual = events(in: folder)
            guard actual == expected else { throw Failed.wrongEvents(actual) }
            guard FileManager.default.fileExists(atPath: connectionCheck.path) else { throw Failed.connectionOrder }
            attempt.cancel()
            _ = try? await attempt.value
        }
        print("PASS: \(args[2])")
    }

    private static func events(in folder: URL) -> [String] {
        (try? String(contentsOf: folder.appending(path: "events"), encoding: .utf8))?
            .split(separator: "\n").map(String.init) ?? []
    }
}
