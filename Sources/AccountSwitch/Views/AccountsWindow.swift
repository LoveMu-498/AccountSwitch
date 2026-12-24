import SwiftUI

struct AccountsWindow: View {
    @Environment(\.openWindow) private var openWindow
    let store: AccountStore
    let handoff: AppStoreHandoff
    let delegate: AccountSwitchDelegate
    @Binding var showsPreferences: Bool

    var body: some View {
        AccountLibrary(store: store, handoff: handoff, isCompact: false, showsPreferences: $showsPreferences)
            .frame(minWidth: 560, minHeight: 340)
            .onAppear {
                delegate.openAccountsWindow = { [openWindow] in
                    openWindow(id: AccountSwitchApp.windowID)
                }
            }
    }
}
