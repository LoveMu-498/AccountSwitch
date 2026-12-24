import AppKit
import SwiftUI

@main
struct AccountSwitchApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AccountSwitchDelegate
    @State private var accounts = AccountStore()
    @State private var handoff = AppStoreHandoff(notify: { $0.play() })
    @State private var authorization = AccountAuthorization()
    @State private var showsPreferences = false
    @AppStorage(AccountPreferences.showMenuBar) private var showMenuBar = false

    static let windowID = "accounts"

    var body: some Scene {
        Window("App Store 账号", id: Self.windowID) {
            AccountsWindow(store: accounts, handoff: handoff, delegate: delegate, showsPreferences: $showsPreferences)
                .environment(authorization)
        }
        .defaultSize(width: 688, height: 420)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("设置…") {
                    showsPreferences = true
                    delegate.openAccountsWindow?()
                    NSApp.activate()
                }
                .keyboardShortcut(",")
                Button("停止切换…") {
                    showsPreferences = false
                    delegate.openAccountsWindow?()
                    NSApp.activate()
                    handoff.stopConfirmationRequested = true
                }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(handoff.switchingProfileID == nil)
            }
        }

        MenuBarExtra("AccountSwitch", systemImage: "arrow.left.arrow.right", isInserted: $showMenuBar) {
            AccountLibrary(store: accounts, handoff: handoff, isCompact: true, showsPreferences: $showsPreferences)
                .environment(authorization)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AccountSwitchDelegate: NSObject, NSApplicationDelegate {
    var openAccountsWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await SurgeAuthenticationRoute.shared.recover() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, let openAccountsWindow else { return true }
        openAccountsWindow()
        return false
    }
}
