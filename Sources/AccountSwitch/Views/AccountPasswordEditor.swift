import SwiftUI

struct AccountPasswordEditor: View {
    let profile: AccountProfile
    let store: AccountStore
    let onChange: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AccountAuthorization.self) private var authorization
    @State private var status: AccountPasswordVault.Status?
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false
    private var actionsBusy: Bool { busy || authorization.isAuthenticating }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 11) {
                Image(systemName: "key")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("App Store 密码").font(.title3.weight(.semibold))
                    Text(profile.displayName).foregroundStyle(.secondary)
                }
            }
            if !profile.login.isEmpty {
                Label(profile.login, systemImage: AccountProfile.loginIcon(for: profile.login))
                    .foregroundStyle(.secondary)
            }
            if status == .differentLogin {
                Text("已保存的密码属于旧登录标识，更新密码后才能自动登录。").foregroundStyle(.secondary)
            } else if status == .missing {
                Text("使用 Touch ID 验证后，密码将保存到本机钥匙串，用于自动登录。")
                    .foregroundStyle(.secondary)
            }
            if profile.login.isEmpty {
                Text("请先为此账号填写登录邮箱或手机号。").foregroundStyle(.secondary)
            } else if let status {
                HStack(spacing: 8) {
                    Image(systemName: "lock").foregroundStyle(.secondary).accessibilityHidden(true)
                    SecureField(status == .saved ? "新密码" : "密码", text: $password)
                        .textFieldStyle(.plain)
                        .disabled(busy)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
            Divider()
            HStack {
                if status == .saved || status == .differentLogin {
                    Button(role: .destructive) {
                        update(.removePassword(profile.id), reason: "从本机钥匙串移除「\(profile.displayName)」的 App Store 密码。",
                               message: "密码已移除") { approval in
                            try await AccountPasswordVault.shared.remove(for: profile, approval: approval)
                        }
                    } label: {
                        passwordActionLabel("验证并移除密码", action: .removePassword(profile.id))
                    }
                    .help("使用 Touch ID 验证后移除已保存的密码")
                    .disabled(actionsBusy)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(actionsBusy)
                if status != nil, !profile.login.isEmpty {
                    Button {
                        let input = password
                        update(.savePassword(profile.id), reason: "将「\(profile.displayName)」的 App Store 密码保存到本机钥匙串。",
                               message: "密码已保存") { approval in
                            try await AccountPasswordVault.shared.save(input, for: profile, approval: approval)
                        }
                    } label: {
                        passwordActionLabel(status == .saved || status == .differentLogin ? "验证并更换" : "验证并保存",
                                            action: .savePassword(profile.id))
                    }
                    .help("使用 Touch ID 验证后保存到本机钥匙串")
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || actionsBusy)
                }
            }
        }
        .padding(22)
        .frame(width: 440)
        .interactiveDismissDisabled(actionsBusy)
        .task { await refresh() }
    }

    private func passwordActionLabel(_ title: String, action: AccountAuthorization.Action) -> some View {
        let waiting = authorization.activeAction == action
        return AccountActionLabel(title: waiting ? "等待 Touch ID…" : title, icon: "touchid", isWorking: waiting)
    }

    private func update(_ action: AccountAuthorization.Action, reason: String, message: String,
                        _ change: @escaping (AccountAuthorization.PasswordApproval) async throws -> Void) {
        guard !actionsBusy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                guard let approval = try await authorization.approvePasswordAction(action, reason: reason) else { return }
                try await store.editPassword(for: profile) { try await change(approval) }
                password = ""
                dismiss()
                onChange(message)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func refresh() async {
        do {
            status = try await AccountPasswordVault.shared.status(for: profile)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
