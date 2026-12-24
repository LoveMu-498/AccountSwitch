import SwiftUI

extension AppStoreLogin.Stage {
    var requiresAttention: Bool {
        switch self {
        case .waitingForSignOut, .waitingForVerification: true
        default: false
        }
    }

    var step: Int {
        switch self {
        case .checkingAccess, .waitingForSignOut, .signingOut: 2
        case .checkingConnection, .openingSignIn, .fillingAccount, .fillingPassword: 3
        case .waitingForApple, .waitingForVerification: 4
        }
    }

    var operation: String {
        switch self {
        case .checkingAccess: "检查商店"
        case .waitingForSignOut(let login): login == nil ? "核对账号" : "确认退出"
        case .signingOut: "退出账号"
        case .checkingConnection: "检查线路"
        case .openingSignIn: "打开登录窗口"
        case .fillingAccount: "填写账号"
        case .fillingPassword: "填写密码"
        case .waitingForApple: "等待登录结果"
        case .waitingForVerification: "双重认证"
        }
    }
}

struct SwitchStepper: View {
    let handoff: AppStoreHandoff
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var settled = false

    private var cue: AppStoreHandoff.Cue? { handoff.feedback?.cue }
    private var success: Bool { cue == .success }
    private var current: Int { success ? 4 : handoff.stage?.step ?? 1 }
    private var title: String {
        if handoff.isStopping { return "正在停止" }
        switch cue {
        case .success: return "已完成"
        case .stopped: return "已停止"
        case .failure: return "切换失败"
        case .attention: return "需要处理"
        case nil: return handoff.stage?.operation ?? "验证身份"
        }
    }

    private var detail: String {
        if cue != nil || handoff.isStopping { return title }
        if case .waitingForSignOut(nil) = handoff.stage {
            return "请在 App Store 核对当前账号。确认需要换号后，从「商店」菜单退出登录。"
        }
        return handoff.stage?.shortTitle ?? "等待 Touch ID…"
    }

    private var tint: Color {
        switch cue {
        case .failure: .red
        case .attention: .orange
        case .stopped: .secondary
        default: handoff.stage?.requiresAttention == true && !handoff.isStopping ? .orange : .accentColor
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...4, id: \.self) { index in
                node(index)
                if index < 4 {
                    Capsule().fill(.quaternary)
                        .frame(height: 3)
                        .overlay {
                            Capsule().fill(.green)
                                .scaleEffect(x: index < current ? 1 : 0, anchor: .leading)
                        }
                        .frame(minWidth: 10)
                }
            }
        }
        .frame(height: 28)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: current)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: cue)
        .task(id: success) {
            settled = false
            guard success, !reduceMotion else { return }
            do { try await Task.sleep(for: .milliseconds(360)) } catch { return }
            withAnimation(.smooth(duration: 0.28)) { settled = true }
        }
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("切换账号")
        .accessibilityValue(success ? "切换完成" : "第 \(current) 步，共 4 步，\(detail)")
    }

    private func node(_ index: Int) -> some View {
        let active = index == current && !success
        let done = index < current || success
        let final = success && index == 4
        let checked = !final || settled || reduceMotion
        return Capsule()
            .fill(done ? Color.green : active ? .clear : Color.secondary.opacity(0.09))
            .overlay {
                if active && cue == nil && !reduceMotion && (handoff.isStopping || handoff.stage?.requiresAttention != true) {
                    LoadingHighlight(tint: tint)
                }
                if !active && !done { Capsule().strokeBorder(.secondary.opacity(0.45)) }
            }
            .frame(width: active ? 126 : final && !checked ? 28 : 20,
                   height: active || (final && !checked) ? 28 : 20)
            .overlay {
                if done {
                    Image(systemName: "checkmark").foregroundStyle(.black.opacity(0.8))
                        .opacity(checked ? 1 : 0)
                } else if active {
                    HStack(spacing: 4) {
                        if cue == nil {
                            Image(systemName: handoff.stage?.requiresAttention == true ? "hand.tap.fill" : "ellipsis")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(tint)
                        }
                        Text("\(index)/4").monospacedDigit()
                        Text(title).contentTransition(.opacity)
                    }
                    .fixedSize()
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    .foregroundStyle(.primary)
                } else {
                    Text("\(index)").foregroundStyle(.secondary)
                }
            }
            .clipShape(Capsule())
            .background {
                if active {
                    if #available(macOS 26, *), !reduceTransparency {
                        Capsule().fill(.clear)
                            .glassEffect(.regular.tint(tint.opacity(0.25)), in: .capsule)
                    } else {
                        Capsule().fill(Color(nsColor: .controlBackgroundColor))
                            .overlay { Capsule().strokeBorder(tint.opacity(0.75)) }
                    }
                }
            }
            .font(.caption.weight(.semibold))
    }
}

private struct LoadingHighlight: View {
    let tint: Color
    @State private var moving = false

    var body: some View {
        LinearGradient(colors: [.clear, tint.opacity(0.32), .clear],
                       startPoint: .leading, endPoint: .trailing)
            .frame(width: 68)
            .offset(x: moving ? 100 : -100)
            .onAppear {
                withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                    moving = true
                }
            }
            .allowsHitTesting(false)
    }
}
