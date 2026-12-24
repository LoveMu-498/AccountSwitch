import SwiftUI

struct ActionConfirmation: View {
    let title: String
    let message: String
    let actionTitle: String
    var destructive = false
    var verificationIcon: String?
    var cancelTitle = "取消"
    let action: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var cancelFocused: Bool
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button(cancelTitle) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .focused($cancelFocused)
                Button(role: destructive ? .destructive : nil) {
                    dismiss()
                    action()
                } label: {
                    if let verificationIcon {
                        Label {
                            Text(actionTitle)
                        } icon: {
                            Image(systemName: verificationIcon)
                                .symbolEffect(.bounce, options: .nonRepeating, value: appeared && !reduceMotion)
                        }
                    } else {
                        Text(actionTitle)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(destructive ? .red : .accentColor)
            }
            .padding(.top, 3)
        }
        .padding(14)
        .frame(width: 284)
        .defaultFocus($cancelFocused, true, priority: .userInitiated)
        .task {
            cancelFocused = true
            if !reduceMotion {
                appeared = true
            }
        }
    }
}
