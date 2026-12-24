import AppKit
import SwiftUI

struct AppStoreSwitchButton: View {
    let handoff: AppStoreHandoff
    let profile: AccountProfile
    let isCompact: Bool
    let actionsBusy: Bool
    let start: () -> Void
    @State private var confirmation: Confirmation?
    @FocusState private var isFocused: Bool

    private enum Confirmation: String, Identifiable {
        case signOut, stop
        var id: Self { self }
    }

    private var isSwitching: Bool { handoff.switchingProfileID == profile.id }
    private var currentLogin: String? { isSwitching ? handoff.loginAwaitingSignOut : nil }
    private var showsStop: Bool { isSwitching && handoff.canStopFromCard }
    private var shouldOpenStopConfirmation: Bool {
        !isCompact && isSwitching && handoff.stopConfirmationRequested
    }

    private var button: some View {
        Button(role: showsStop ? .destructive : nil) {
            if showsStop { confirmation = .stop }
            else if currentLogin != nil { confirmation = .signOut }
            else { start() }
        } label: {
            AccountActionLabel(title: showsStop ? "停止切换" : "验证并切换", icon: showsStop ? "xmark" : "touchid")
                .frame(minWidth: isCompact ? nil : 83)
        }
        .disabled(actionsBusy && !showsStop && currentLogin == nil)
        .focused($isFocused)
        .accessibilityHint(profile.displayName)
        .accessibilityValue(confirmation != nil ? "已展开" : (showsStop || currentLogin != nil ? "已收起" : ""))
    }

    var body: some View {
        Group {
            if showsStop {
                button.buttonStyle(.borderedProminent).tint(.red)
            } else if !isCompact {
                button.buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .tint(.accentColor)
                    .foregroundStyle(Color.accentColor)
            } else {
                button.buttonStyle(.bordered)
            }
        }
        .popover(item: $confirmation, arrowEdge: .bottom) { item in
            switch item {
            case .signOut:
                if let currentLogin {
                    ActionConfirmation(
                        title: "退出当前账号？",
                        message: "退出 \(currentLogin) 后，将尝试登录 \(profile.login)。",
                        actionTitle: "确认退出",
                        destructive: true
                    ) { handoff.confirmSignOut() }
                }
            case .stop:
                ActionConfirmation(
                    title: "停止切换？",
                    message: handoff.stopConfirmationMessage,
                    actionTitle: "确认停止",
                    destructive: true,
                    cancelTitle: "继续切换"
                ) { handoff.stopSwitch() }
            }
        }
        .onChange(of: currentLogin, initial: true) {
            if currentLogin != nil, confirmation == nil, !shouldOpenStopConfirmation { confirmation = .signOut }
            if currentLogin == nil, confirmation == .signOut { confirmation = nil }
        }
        .onChange(of: shouldOpenStopConfirmation, initial: true) {
            if shouldOpenStopConfirmation { confirmation = .stop }
        }
        .onChange(of: isSwitching) {
            if !isSwitching { confirmation = nil }
        }
        .onChange(of: confirmation) { previous, next in
            if previous != nil, next == nil {
                if previous == .stop, !isCompact { handoff.stopConfirmationRequested = false }
                isFocused = true
            }
        }
    }
}

struct AppStoreSwitchDetails: View {
    private static let iconWidth: CGFloat = 13
    private static let iconSpacing: CGFloat = 5
    static var iconInset: CGFloat { iconWidth + iconSpacing }

    let handoff: AppStoreHandoff
    let profile: AccountProfile
    let openAppStore: () -> Void
    @State private var copied = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let result = handoff.feedback, !result.isTransient {
            HStack(alignment: .top, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        status(result.text, symbol: feedbackSymbol(result)).fixedSize()
                        HStack(spacing: 10) { recoveryButtons(result) }
                            .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        status(result.text, symbol: feedbackSymbol(result))
                        if result.needsAccess || result.canCopyLogin || result.canOpenStore || result.canRetry {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 10) { recoveryButtons(result) }
                                    .fixedSize()
                                VStack(alignment: .leading, spacing: 6) { recoveryButtons(result) }
                            }
                            .padding(.leading, Self.iconInset)
                        }
                    }
                }
                .buttonStyle(.link)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { handoff.dismissSwitch() } label: {
                    Label("关闭提示", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(width: 24, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("关闭提示")
            }
            .font(.caption)
            .onChange(of: result.id) {
                copied = false
            }
        }
    }

    private func feedbackSymbol(_ result: AppStoreHandoff.Feedback) -> String {
        result.failed ? "exclamationmark.circle" : "info.circle"
    }

    private func status(_ text: String, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.iconSpacing) {
            Image(systemName: symbol)
                .frame(width: Self.iconWidth)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func recoveryButtons(_ result: AppStoreHandoff.Feedback) -> some View {
        if result.needsAccess {
            recoveryButton("打开隐私与安全性") { handoff.openAccessSettings() }
        }
        if result.canCopyLogin {
            recoveryButton(copied ? "已复制账号" : "复制登录账号") {
                copied = AppStoreHandoff.copyLogin(profile.login)
            }
        }
        if result.canOpenStore {
            recoveryButton("查看 App Store", enabled: !handoff.isBusy, action: openAppStore)
        }
        if result.canRetry {
            recoveryButton("重试") { handoff.retrySwitch() }
        }
    }

    private func recoveryButton(_ title: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).foregroundStyle(enabled ? recoveryLinkColor : Color.secondary)
        }
        .disabled(!enabled)
    }

    private var recoveryLinkColor: Color {
        let link = NSColor.linkColor
        let readableLink = colorScheme == .light ? link.blended(withFraction: 0.2, of: .labelColor) ?? link : link
        return Color(nsColor: readableLink)
    }
}
