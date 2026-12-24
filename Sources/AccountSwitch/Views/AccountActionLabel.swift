import SwiftUI

extension AccountAuthorization {
    var verificationIcon: String { canUseTouchID ? "touchid" : "lock.shield" }
}

struct AccountActionLabel: View {
    let title: String
    let icon: String
    var isWorking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .frame(minWidth: 15)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: isWorking && !reduceMotion)
                .accessibilityHidden(true)
            Text(title)
                .contentTransition(reduceMotion ? .identity : .opacity)
        }
        .fixedSize(horizontal: true, vertical: false)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: title)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: icon)
        .accessibilityElement(children: .combine)
    }
}
