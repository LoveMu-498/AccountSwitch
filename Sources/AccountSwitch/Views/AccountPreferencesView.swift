import SwiftUI

struct AccountPreferencesView: View {
    @AppStorage(AccountPreferences.verifyActions) private var verifyActions = true
    @AppStorage(AccountPreferences.showMenuBar) private var showMenuBar = false
    @Environment(AccountAuthorization.self) private var authorization
    @State private var error: String?
    @State private var verificationChange: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("设置").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .keyboardShortcut(.cancelAction)
            }
            let waiting = authorization.activeAction == .disableVerification
            Toggle(isOn: Binding(get: { verifyActions }, set: changeVerification)) {
                setting(waiting ? "等待验证…" : "移到「最近移除」时验证身份",
                        icon: verifyActions ? authorization.verificationIcon : "lock.open",
                        color: .blue)
            }
            .accessibilityLabel("移到「最近移除」时验证身份")
            .preferenceRow()
            .disabled(authorization.isAuthenticating || verificationChange != nil)
            VStack(alignment: .leading, spacing: 3) {
                Text(verifyActions ? "关闭前需按 macOS 提示验证身份。" : "移除账号时无需验证身份。")
                Text("读取、保存或删除钥匙串密码时始终需要 Touch ID。")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            Toggle(isOn: $showMenuBar) {
                setting("在菜单栏显示 AccountSwitch", icon: "menubar.rectangle", color: .indigo)
            }
            .accessibilityLabel("在菜单栏显示 AccountSwitch")
            .preferenceRow()
            menuPreview
        }
        .toggleStyle(.switch)
        .padding(17)
        .frame(width: 402)
        .onDisappear { verificationChange?.cancel() }
    }

    private func setting(_ title: String, icon: String, color: Color) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .accessibilityHidden(true)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 9))
            Text(title).font(.body.weight(.medium))
            Spacer(minLength: 4)
        }
    }

    private var menuPreview: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("访达").bold()
                Text("文件")
                Spacer()
                Image(systemName: "arrow.left.arrow.right")
                    .frame(width: 28, height: 20)
                    .foregroundStyle(.white)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 5))
                    .opacity(showMenuBar ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showMenuBar)
                Image(systemName: "wifi")
                Text("9:41")
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(.regularMaterial)
            Text("菜单栏预览").foregroundStyle(.white).padding(10)
        }
        .font(.callout)
        .background(LinearGradient(colors: [.blue, .indigo], startPoint: .leading, endPoint: .trailing))
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .accessibilityHidden(true)
    }

    private func changeVerification(_ required: Bool) {
        guard verificationChange == nil else { return }
        error = nil
        verificationChange = Task {
            defer { verificationChange = nil }
            do {
                try await authorization.setVerificationRequired(required)
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}


private extension View {
    func preferenceRow() -> some View {
        padding(11)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.7),
                        in: RoundedRectangle(cornerRadius: 14))
    }
}
