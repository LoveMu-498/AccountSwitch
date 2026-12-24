import AppKit
import SwiftUI

struct AccountLibrary: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AccountAuthorization.self) private var authorization
    @AppStorage(AccountPreferences.verifyActions) private var verifyActions = true
    let store: AccountStore
    let handoff: AppStoreHandoff
    let isCompact: Bool
    @Binding var showsPreferences: Bool
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var editing: Editing?
    @State private var passwordProfile: AccountProfile?
    @State private var nextPasswordProfile: AccountProfile?
    @State private var passwordStates: [UUID: PasswordState] = [:]
    @State private var toast: Toast?
    @State private var pendingRemoval: AccountProfile?
    @State private var recentlyRemoved: AccountStore.RemovedAccount?
    @State private var showsRemovedAccounts = false
    @State private var hoveringUndo = false
    @FocusState private var undoFocused: Bool
    @State private var revealedCard: UUID?
    @State private var errorMessage: String?
    @State private var compactContentHeight: CGFloat?

    private struct Editing: Identifiable {
        let id = UUID()
        let profile: AccountProfile?
    }

    private struct Toast: Identifiable {
        let id = UUID()
        let title: String
        let copiedID: UUID?
    }

    private struct PasswordState {
        let login: String
        let status: AccountPasswordVault.Status?
    }

    private struct PasswordQuery: Equatable {
        let revision: Int
        let identifiers: [UUID]
        let logins: [String]
    }

    private var actionsBusy: Bool { handoff.isBusy || authorization.isAuthenticating }
    private var cardInset: CGFloat { isCompact ? 9 : 14 }
    private var avatarSize: CGFloat { isCompact ? 29 : 48 }
    private var identitySpacing: CGFloat { isCompact ? 9 : 12 }
    private var rowHeight: CGFloat { isCompact ? 66 : 80 }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 10 : 16) {
            if isCompact { header }
            library
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isCompact { compactFooter }
        }
        .padding(.horizontal, isCompact ? 14 : 20)
        .padding(.vertical, isCompact ? 14 : 12)
        .frame(width: isCompact ? 366 : nil)
        .frame(maxWidth: isCompact ? nil : 850, maxHeight: isCompact ? nil : .infinity, alignment: .topLeading)
        .frame(maxWidth: isCompact ? nil : .infinity)
        .toolbar {
            if !isCompact {
                ToolbarItem(placement: .automatic) {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索账号或地区", text: $query)
                            .textFieldStyle(.plain)
                            .focused($searching)
                            .onExitCommand { query = ""; searching = false }
                        if !query.isEmpty {
                            Button("清除搜索", systemImage: "xmark.circle.fill") { query = "" }
                                .buttonStyle(.plain)
                                .labelStyle(.iconOnly)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(width: 164, height: 30)
                    .background(.quaternary.opacity(0.55), in: Capsule())
                    .overlay { Capsule().stroke(searching ? Color.accentColor : .clear, lineWidth: 2) }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("打开 App Store", systemImage: "arrow.up.right.square") { open() }
                        .help("打开 App Store")
                        .disabled(actionsBusy)
                    if !store.removedAccounts.isEmpty { removedAccountsButton }
                    if store.isLoaded { addButton.help("添加账号") }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("设置", systemImage: "gearshape") { showsPreferences.toggle() }
                        .help("设置")
                        .popover(isPresented: $showsPreferences, arrowEdge: .bottom) {
                            AccountPreferencesView()
                                .environment(authorization)
                        }
                }
            }
        }
        .onChange(of: query) { revealedCard = nil }
        .overlay(alignment: .bottom) {
            if let toast {
                feedbackBanner(toast.title) { EmptyView() }
                    .allowsHitTesting(false)
                    .id(toast.id)
            } else if let result = handoff.feedback, result.isTransient, isCompact || !showsPreferences {
                feedbackBanner(result.text) { EmptyView() }
                    .allowsHitTesting(false)
                    .id(result.id)
            } else if let entry = recentlyRemoved {
                feedbackBanner("账号已移除", announcement: "账号已移除，可以撤销。") {
                    Button("撤销") { undoRemoval(entry) }
                        .focused($undoFocused)
                        .keyboardShortcut("z")
                        .accessibilityHint("恢复\(entry.profile.displayName)")
                }
                .onHover { hoveringUndo = $0 }
                .id(entry.id)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: recentlyRemoved?.id)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: handoff.feedback?.isTransient == true)
        .onChange(of: handoff.switchingProfileID) {
            if handoff.switchingProfileID != nil { revealedCard = nil }
        }
        .task(id: hoveringUndo || undoFocused ? nil : recentlyRemoved?.id) {
            guard !hoveringUndo, !undoFocused, let entry = recentlyRemoved else { return }
            do {
                try await Task.sleep(for: .seconds(10))
                if recentlyRemoved?.id == entry.id { recentlyRemoved = nil }
            } catch {}
        }
        .onChange(of: store.removedAccounts.map(\.id)) {
            if let entry = recentlyRemoved, !store.removedAccounts.contains(where: { $0.id == entry.id }) {
                recentlyRemoved = nil
            }
        }
        .task(id: toast?.id) {
            guard let active = toast else { return }
            do {
                try await Task.sleep(for: .seconds(2.6))
                if toast?.id == active.id {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { toast = nil }
                }
            } catch {}
        }
        .task(id: PasswordQuery(revision: store.passwordRevision, identifiers: store.profiles.map(\.id), logins: store.profiles.map(\.login))) {
            await refreshPasswordStates()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !authorization.isAuthenticating { authorization.refreshAuthenticationMethod() }
            store.passwordDidChange()
        }
        .sheet(item: $editing, onDismiss: showNextPassword) { request in
            AccountEditor(profile: request.profile, store: store, onRemove: showRemoval) { profile, configurePassword in
                if !profile.matchesSearch(query) { query = "" }
                if configurePassword { nextPasswordProfile = profile }
                else { showToast("账号已保存") }
            }
        }
        .sheet(item: $passwordProfile) { profile in
            AccountPasswordEditor(profile: profile, store: store) { message in
                store.passwordDidChange()
                showToast(message)
            }
        }
        .sheet(isPresented: $showsRemovedAccounts) { RemovedAccountsView(store: store) }
    }

    private func feedbackBanner<Actions: View>(_ title: String, announcement: String? = nil,
                                               @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 12) {
            Label(title, systemImage: "checkmark.circle.fill")
            actions()
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)
        .frame(minHeight: 36)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        .padding(.bottom, 50)
        .onAppear {
            AccessibilityNotification.Announcement(announcement ?? title).post()
        }
        .transition(.opacity.combined(with: reduceMotion ? .identity : .offset(y: 5)))
    }

    private var header: some View {
        Text("App Store 账号")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var library: some View {
        if !store.isLoaded {
            ContentUnavailableView {
                Label("无法读取本机账号档案", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("重试") { store.load() }
            }
            .frame(maxWidth: .infinity, maxHeight: isCompact ? nil : .infinity)
        } else if store.profiles.isEmpty {
            if isCompact {
                Label("还没有账号档案", systemImage: "person.crop.circle")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 5)
            } else {
                ContentUnavailableView {
                    Label("还没有账号档案", systemImage: "person.crop.rectangle.stack")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            let visible = store.profiles.filter { profile in
                profile.matchesSearch(query) || handoff.switchingProfileID == profile.id
                    || (handoff.target?.id == profile.id && showsSwitchDetails)
            }
            if visible.isEmpty {
                ContentUnavailableView {
                    Label("没有匹配的账号", systemImage: "magnifyingglass")
                } actions: {
                    Button("清除搜索") { query = ""; searching = true }
                }
            } else {
                accountScroll(visible)
            }
        }
    }

    private func accountScroll(_ profiles: [AccountProfile]) -> some View {
        let gap: CGFloat = isCompact ? 6 : 0
        let initialHeight = CGFloat(store.profiles.count) * (rowHeight + gap) - gap
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: gap) {
                    ForEach(profiles) { profile in
                        card(profile)
                            .overlay(alignment: .bottom) {
                                if !isCompact, profile.id != profiles.last?.id {
                                    Divider().padding(.leading, cardInset + avatarSize + identitySpacing)
                                        .padding(.trailing, cardInset)
                                }
                            }
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 5)))
                    }
                }
                .background {
                    if !isCompact {
                        RoundedRectangle(cornerRadius: 17).fill(Color(nsColor: .controlBackgroundColor))
                    }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: profiles.map(\.id))
                .animation(reduceMotion ? nil : switchDetailsAnimation, value: showsSwitchDetails)
                .animation(reduceMotion ? nil : switchDetailsAnimation, value: handoff.feedback?.id)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    ceil(geometry.size.height)
                } action: { height in
                    guard isCompact, height > 0 else { return }
                    compactContentHeight = height
                }
            }
            .defaultScrollAnchor(.top)
            .onChange(of: handoff.switchingProfileID) {
                if let id = handoff.switchingProfileID {
                    withAnimation(reduceMotion ? nil : switchDetailsAnimation) {
                        proxy.scrollTo(id)
                    }
                }
            }
            .onChange(of: handoff.stopConfirmationRequested, initial: true) {
                if !isCompact, handoff.stopConfirmationRequested, let id = handoff.switchingProfileID {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
        .frame(height: isCompact ? min(275, compactContentHeight ?? initialHeight) : nil)
        .animation(reduceMotion ? nil : switchDetailsAnimation, value: compactContentHeight)
        .frame(maxHeight: isCompact ? nil : .infinity, alignment: .top)
    }

    private var switchDetailsAnimation: Animation {
        .easeOut(duration: showsSwitchDetails ? 0.15 : 0.12)
    }

    private var showsSwitchDetails: Bool {
        if let result = handoff.feedback { return !result.isTransient || result.cue == .success }
        return handoff.switchingProfileID != nil
    }

    private func card(_ profile: AccountProfile) -> some View {
        let hasLogin = !profile.normalized.login.isEmpty
        let canRemove = !actionsBusy && !store.isRemoving(profile)
        let isCurrentAction = authorization.activeAction == .switchAccount(profile.id)
            || authorization.activeAction == .removeAccount(profile.id)
            || handoff.switchingProfileID == profile.id
        let isSwitching = handoff.switchingProfileID == profile.id
        let hasSwitchDetails = handoff.target?.id == profile.id && showsSwitchDetails
        let surface = RoundedRectangle(cornerRadius: isCompact ? 12 : 17)
        let shortcuts: [SwipeCardAction] = [
            .init(title: "编辑", icon: "pencil", color: .gray, action: { edit(profile) })
        ] + (hasLogin ? [.init(title: "密码", icon: "key", color: .blue, action: { passwordProfile = profile })] : [])
        return AccountSwipeCard(id: profile.id, revealedCard: $revealedCard,
                                copy: hasLogin && !isSwitching ? { copy(profile) } : nil,
                                shortcuts: canRemove ? shortcuts : [],
                                remove: canRemove ? { pendingRemoval = profile } : nil) {
            VStack(spacing: 0) {
                row(profile)
                if hasSwitchDetails {
                    SwitchStepper(handoff: handoff)
                        .padding(.horizontal, cardInset)
                        .padding(.bottom, 9)
                    if handoff.feedback?.isTransient == false {
                        AppStoreSwitchDetails(handoff: handoff, profile: profile, openAppStore: open)
                            .id(handoff.feedback?.id)
                            .padding(.leading, cardInset + avatarSize + identitySpacing - AppStoreSwitchDetails.iconInset)
                            .padding(.trailing, cardInset)
                            .padding(.bottom, isCompact ? 10 : 13)
                            .transition(reduceMotion ? .identity : .asymmetric(
                                insertion: .opacity.animation(.easeOut(duration: 0.15)),
                                removal: .opacity.animation(.easeOut(duration: 0.12))
                            ))
                    }
                }
            }
                .background {
                    if isCompact {
                        surface.fill(.quaternary.opacity(0.34))
                    } else if isCurrentAction {
                        surface.fill(Color.accentColor.opacity(0.06))
                    }
                }
                .overlay {
                    surface.strokeBorder(Color.accentColor.opacity(isCurrentAction ? 0.62 : 0))
                        .allowsHitTesting(false)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isCurrentAction)
                }
        }
        .clipShape(surface)
        .contentShape(.interaction, surface)
        .popover(isPresented: Binding(
            get: { pendingRemoval?.id == profile.id },
            set: { if !$0, pendingRemoval?.id == profile.id { pendingRemoval = nil } }
        ), attachmentAnchor: .point(UnitPoint(x: 0.88, y: 0.5))) {
            ActionConfirmation(title: "移除账号？",
                               message: "「\(profile.displayName)」将移到「最近移除」，可恢复账号和密码。",
                               actionTitle: verifyActions ? "验证并移除" : "移除", destructive: true,
                               verificationIcon: verifyActions ? authorization.verificationIcon : nil) { remove(profile) }
        }
        .contextMenu {
            if hasLogin {
                Button("复制账号", systemImage: "document.on.document") { copy(profile) }
                Button("管理密码", systemImage: "key") { passwordProfile = profile }.disabled(actionsBusy)
            }
            Button("编辑账号", systemImage: "pencil") { edit(profile) }.disabled(actionsBusy)
            Button("移除账号…", systemImage: "trash", role: .destructive) { pendingRemoval = profile }
                .disabled(!canRemove)
        }
        .accessibilityActions {
            if hasLogin { Button("复制账号") { copy(profile) } }
            if canRemove { Button("移除账号…") { pendingRemoval = profile } }
        }
    }

    private var compactFooter: some View {
        VStack(spacing: 10) {
            Divider()
            HStack(spacing: 9) {
                Button("打开 App Store", systemImage: "arrow.up.right.square") { open() }
                    .disabled(handoff.isBusy)
                Button("管理账号…", systemImage: "slider.horizontal.3") { showManager() }
                Spacer()
                if !store.removedAccounts.isEmpty {
                    utility("最近移除", icon: "trash") { showsRemovedAccounts = true }
                }
                utility("设置", icon: "gearshape") { showManager(preferences: true) }
                utility("退出", icon: "power") { NSApp.terminate(nil) }
            }
        }
    }

    private var removedAccountsButton: some View {
        Button("最近移除", systemImage: "trash") { showsRemovedAccounts = true }
            .help("最近移除")
    }

    private var addButton: some View {
        Button("添加账号", systemImage: "plus") { edit(nil) }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("n")
            .disabled(actionsBusy)
    }

    private func row(_ profile: AccountProfile) -> some View {
        let hasLogin = !profile.normalized.login.isEmpty
        let copied = toast?.copiedID == profile.id
        let isSwitching = handoff.switchingProfileID == profile.id
        let status = passwordStates[profile.id].flatMap { $0.login == profile.login ? $0.status : nil }
        let canSwitch = hasLogin && status == .saved
        let action: String = switch status {
        case .saved: "切换"
        case .missing: "设置密码"
        case .differentLogin: "更新密码"
        case .none: "管理密码"
        }
        return HStack(spacing: isCompact ? 7 : 10) {
            if isCompact, !isSwitching, !canSwitch {
                Button { showManager() } label: {
                    HStack(spacing: 7) {
                        identity(profile)
                        Spacer(minLength: 5)
                        Image(systemName: "pencil")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("打开账号管理")
                .disabled(actionsBusy)
            } else {
                identity(profile)
                Spacer(minLength: 14)
            }

            if hasLogin {
                utility(copied ? "已复制账号" : "复制账号", icon: copied ? "checkmark" : "document.on.document") {
                    copy(profile)
                }
                .accessibilityHint(Text(profile.displayName))
            }
            if !isCompact {
                if hasLogin {
                    if status == .saved {
                        utility("管理密码", icon: "key") { passwordProfile = profile }
                            .accessibilityHint(Text(profile.displayName))
                            .disabled(actionsBusy)
                    }

                    utility("编辑账号", icon: "pencil") { edit(profile) }
                        .accessibilityHint(Text(profile.displayName))
                        .disabled(actionsBusy)
                }
            }
            if isSwitching || canSwitch {
                AppStoreSwitchButton(handoff: handoff, profile: profile, isCompact: isCompact, actionsBusy: actionsBusy) {
                    requestSwitch(profile)
                }
            } else if !isCompact {
                Button(hasLogin ? action : "补全账号", systemImage: hasLogin ? "key" : "pencil") {
                    if hasLogin { passwordProfile = profile } else { edit(profile) }
                }
                .disabled(actionsBusy)
                .accessibilityHint(Text(profile.displayName))
            }
        }
        .padding(.horizontal, cardInset)
        .padding(.vertical, isCompact ? 5 : 10)
        .frame(minHeight: rowHeight)
        .disabled(store.isRemoving(profile))
    }

    private struct RecentSelectionStyle: LabelStyle {
        let compact: Bool

        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 3) {
                configuration.icon
                if !compact { configuration.title }
            }
            .fixedSize()
        }
    }

    private func identity(_ profile: AccountProfile) -> some View {
        let recent = store.lastSelectedID == profile.id
        let login = profile.normalized.login
        return HStack(spacing: identitySpacing) {
            AccountAvatar(profile: profile, size: avatarSize)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(profile.name)
                        .font(isCompact ? .callout.weight(.semibold) : .title3.weight(.semibold))
                        .lineLimit(1)
                    if recent {
                        Label("最近选择", systemImage: "clock.arrow.circlepath")
                            .labelStyle(RecentSelectionStyle(compact: isCompact))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("最近选择")
                            .transition(reduceMotion ? .identity : .scale(scale: 0.75).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: recent)
                HStack(spacing: 9) {
                    if !profile.region.isEmpty {
                        HStack(spacing: 4) {
                            StorefrontFlag(code: profile.regionCode ?? StorefrontCatalog.shared.regionCode(for: profile.region))
                            Text(profile.region).lineLimit(1)
                        }
                        .lineLimit(1)
                        .layoutPriority(1)
                    }
                    if login.isEmpty {
                        Label("缺少登录标识", systemImage: "exclamationmark.circle")
                            .fixedSize()
                    } else {
                        Label(login, systemImage: AccountProfile.loginIcon(for: login))
                            .lineLimit(1)
                    }
                }
                .font(isCompact ? .caption : .callout)
                .foregroundStyle(.secondary)
                if authorization.activeAction == .removeAccount(profile.id) {
                    AccountActionLabel(title: "等待验证以移除账号", icon: authorization.verificationIcon, isWorking: true)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .transition(reduceMotion ? .identity : .opacity)
                } else if !login.isEmpty {
                    passwordLabel(profile)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18),
                       value: authorization.activeAction == .removeAccount(profile.id))
            .accessibilityElement(children: .combine)
        }
    }

    private func utility(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .frame(width: 28, height: 28)
                .background(.quaternary.opacity(!isCompact && icon == "pencil" ? 0.6 : 0), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
    }

    private func showManager(preferences: Bool = false) {
        showsPreferences = preferences
        openWindow(id: AccountSwitchApp.windowID)
        NSApp.activate()
    }

    @ViewBuilder private func passwordLabel(_ profile: AccountProfile) -> some View {
        if let state = passwordStates[profile.id], state.login == profile.login {
            switch state.status {
            case .saved: EmptyView()
            case .missing:
                Label("未保存密码，本账号无法自动登录", systemImage: "lock.open")
                    .foregroundStyle(.orange)
            case .differentLogin:
                Label("密码待更新，本账号无法自动登录", systemImage: "lock.open")
                    .foregroundStyle(.orange)
            case .none:
                Label("密码状态不可用", systemImage: "exclamationmark.circle")
            }
        }
    }

    private func refreshPasswordStates() async {
        var updated: [UUID: PasswordState] = [:]
        for profile in store.profiles where !profile.login.isEmpty {
            let status = try? await AccountPasswordVault.shared.status(for: profile)
            guard !Task.isCancelled else { return }
            updated[profile.id] = PasswordState(login: profile.login, status: status)
        }
        passwordStates = updated
    }

    private func showNextPassword() {
        guard let profile = nextPasswordProfile else { return }
        nextPasswordProfile = nil
        passwordProfile = profile
    }

    private func showToast(_ title: String, copiedID: UUID? = nil) {
        errorMessage = nil
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
            toast = Toast(title: title, copiedID: copiedID)
        }
    }

    private func requestSwitch(_ profile: AccountProfile) {
        guard !actionsBusy else { return }
        errorMessage = nil
        toast = nil
        handoff.startSwitch(profile, releaseVerification: { [weak authorization] in
            authorization?.releaseSwitchVerification(for: profile.id)
        }) { [weak handoff, store, authorization] progress in
            guard let handoff else { throw CancellationError() }
            guard store.profiles.contains(where: { $0.id == profile.id && $0.login == profile.login })
            else { throw AccountStore.ValidationError.changedAccount }
            guard let approval = try await authorization.approvePasswordAction(.switchAccount(profile.id),
                reason: "切换 App Store 到「\(profile.displayName)」。")
            else { throw CancellationError() }
            let outcome = try await handoff.switchTo(profile, approval: approval, progress: progress)
            try Task.checkCancellation()
            try store.select(profile)
            return outcome
        }
    }

    private func open() {
        guard !handoff.isBusy else { return }
        errorMessage = nil
        toast = nil
        Task {
            do {
                try await handoff.open()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "无法完成操作，请重试。"
            }
        }
    }

    private func copy(_ profile: AccountProfile) {
        errorMessage = nil
        if AppStoreHandoff.copyLogin(profile.login) {
            showToast(AccountProfile.copiedLoginMessage(for: profile.login), copiedID: profile.id)
        } else {
            toast = nil
            errorMessage = "复制失败，请重试。"
        }
    }

    private func edit(_ profile: AccountProfile?) {
        errorMessage = nil
        toast = nil
        editing = Editing(profile: profile)
    }

    private func remove(_ profile: AccountProfile) {
        guard !actionsBusy else { return }
        Task {
            do {
                guard try await authorization.verify(.removeAccount(profile.id),
                    reason: "将「\(profile.displayName)」移到最近移除。") else { return }
                if try store.remove(profile) { showRemoval(profile) }
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "无法移除账号，请重试。"
            }
        }
    }

    private func showRemoval(_ profile: AccountProfile) {
        errorMessage = nil
        toast = nil
        hoveringUndo = false
        recentlyRemoved = store.removedAccounts.first { $0.id == profile.id }
    }

    private func undoRemoval(_ entry: AccountStore.RemovedAccount) {
        do {
            try store.restore(entry)
            recentlyRemoved = nil
            showToast("账号已恢复")
        } catch {
            errorMessage = "无法恢复账号，请重试。"
        }
    }
}
