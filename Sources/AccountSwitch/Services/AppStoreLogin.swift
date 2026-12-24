import ApplicationServices
import CoreGraphics
import Foundation
import OSLog

enum AppStoreLogin {
    enum Stage: Sendable {
        case checkingAccess, waitingForSignOut(String?), signingOut, checkingConnection, openingSignIn
        case fillingAccount, fillingPassword, waitingForApple, waitingForVerification

        var shortTitle: String {
            switch self {
            case .checkingAccess: "正在检查 App Store…"
            case .waitingForSignOut(let login): login == nil ? "等待核对当前账号" : "等待确认退出"
            case .signingOut: "正在退出当前账号…"
            case .checkingConnection: "正在检查 Apple 认证线路…"
            case .openingSignIn: "正在打开登录窗口…"
            case .fillingAccount: "正在填写账号…"
            case .fillingPassword: "正在填写密码…"
            case .waitingForApple: "正在等待登录结果…"
            case .waitingForVerification: "请在 App Store 完成双重认证"
            }
        }
    }

    enum Outcome: Sendable { case alreadySignedIn, signedIn }

    enum Failure: LocalizedError {
        case accessibility
        case signInUnavailable
        case notReady
        case storeWelcome
        case waitingForSignOut
        case signOutUnavailable
        case manualSignIn
        case unsupportedForm
        case differentAccountAtPasswordStep
        case existingInput
        case unexpectedStep
        case authenticationFailed(AuthenticationFailure)
        case verificationRequired
        case stillSignedOut
        case submissionUnknown
        case passwordCleanupUnconfirmed(String)

        var canRetry: Bool {
            switch self {
            case .notReady, .signInUnavailable, .storeWelcome, .waitingForSignOut, .signOutUnavailable: true
            default: false
            }
        }

        var errorDescription: String? {
            switch self {
            case .accessibility:
                if #available(macOS 27.3, *) {
                    "系统未允许 AccountSwitch 控制 App Store。请在「隐私与安全性」中为 AccountSwitch 检查 App Store 的单独授权，然后重试。"
                } else {
                    "系统未允许 AccountSwitch 控制 App Store。请在「隐私与安全性」的「辅助功能」中检查授权，然后重试。"
                }
            case .signInUnavailable:
                "App Store 已打开，但登录窗口还不可用。请在 App Store 关闭其他弹窗，或打开「登录」，然后重试。"
            case .notReady:
                "请确认 App Store 的窗口已打开，然后重试。"
            case .storeWelcome:
                "App Store 正在显示欢迎页面。请在 App Store 中处理后再重试。"
            case .waitingForSignOut:
                "等待退出登录超时。请在 App Store 核对当前账号，需要换号时可重试。"
            case .signOutUnavailable:
                "无法确认当前账号仍可退出。请在 App Store 核对账号后重试。"
            case .manualSignIn:
                "App Store 已显示登录窗口，自动填写不可用。请在 App Store 输入所选账号和密码。"
            case .unsupportedForm:
                "无法识别当前 App Store 弹窗的登录结构。请在 App Store 中继续。"
            case .differentAccountAtPasswordStep:
                "App Store 已进入另一个账号的密码步骤。请返回账号输入步骤后重试。"
            case .existingInput:
                "当前登录窗口已有密码。请在 App Store 中继续，或取消后再切换。"
            case .unexpectedStep:
                "无法继续自动填写。请在 App Store 中查看当前步骤。"
            case .authenticationFailed(.unknown):
                "App Store 返回「发生未知错误」，登录未完成。请在 App Store 中重试。"
            case .authenticationFailed(.credentials):
                "App Store 未接受登录凭据。请核对账号和已保存的密码。"
            case .verificationRequired:
                "请在 App Store 中完成双重认证。"
            case .stillSignedOut:
                "App Store 仍显示未登录。请在 App Store 中查看结果。"
            case .submissionUnknown:
                "尚未确认 App Store 的登录结果，请在 App Store 中查看。"
            case .passwordCleanupUnconfirmed(let message):
                "\(message) 请在 App Store 中清空密码框或关闭登录窗口。"
            }
        }
    }

    private static let logger = Logger(subsystem: "org.accountswitch.AccountSwitch", category: "AppStoreLogin")

    static func submit(pid: pid_t, profile: AccountProfile, approval: AccountAuthorization.PasswordApproval,
                       bringStoreForward: @MainActor @Sendable () async throws -> Void,
                       consumeSignOutConfirmation: @MainActor @Sendable () -> Bool,
                       prepareConnection: @Sendable () async throws -> Bool = { false },
                       update: @MainActor @Sendable (Stage) -> Void) async throws -> Outcome {
        try Task.checkCancellation()
        let app = Element(AXUIElementCreateApplication(pid))
        _ = AXUIElementSetMessagingTimeout(app.raw, 0.5)
        logger.notice("Reading the App Store session")
        var entry = try await waitForEntry(in: app, bringStoreForward: bringStoreForward)
        if case .signedIn(let existingLogin) = entry {
            let currentLogin = if let existingLogin { existingLogin } else { try await readSignedInIdentifier(in: app) }
            entry = .signedIn(currentLogin)
            if !entry.isSignedIn(as: profile.login) {
                entry = try await waitForSessionChange(in: app, currentLogin: currentLogin, target: profile.login,
                                                       bringStoreForward: bringStoreForward,
                                                       consumeConfirmation: consumeSignOutConfirmation, update: update)
            }
        }
        if entry.isSignedIn(as: profile.login) {
            logger.notice("App Store is already signed in to the selected account")
            return .alreadySignedIn
        }
        if case .welcome = entry { throw Failure.storeWelcome }
        if profile.surgePolicy != nil { await update(.checkingConnection) }
        let usingFallback = try await prepareConnection()
        try Task.checkCancellation()
        let initial = try await openForm(for: entry, in: app, bringStoreForward: bringStoreForward, update: update)
        guard initial.purpose.acceptsCredentials else { throw Failure.unsupportedForm }
        try await bringStoreForward()
        try Task.checkCancellation()
        let secret = try await AccountPasswordVault.shared.password(for: profile, approval: approval)
        try Task.checkCancellation()

        guard let current = form(in: app), current.sheet == initial.sheet, current.purpose.acceptsCredentials
        else { throw Failure.unexpectedStep }

        if current.password == nil {
            await update(.fillingAccount)
            let accountStep = try await prepareAccount(profile.login, in: current, app: app)
            let result = try accountStep.primary.press()
            guard result == .success || result == .cannotComplete else { throw Failure.unexpectedStep }
            logger.notice("Submitted the account identifier")
        } else if current.login.text(kAXValueAttribute) != profile.login {
            throw Failure.differentAccountAtPasswordStep
        }

        guard let passwordStep = try await waitForForm(in: app, timeout: .seconds(16), matching: {
            $0.window == current.window && $0.purpose.acceptsCredentials &&
                $0.password != nil && $0.login.text(kAXValueAttribute) == profile.login
        }), let field = passwordStep.password
        else { throw Failure.unexpectedStep }
        logger.notice("Verified password step for the selected account")
        await update(.fillingPassword)
        guard passwordStep.primary.enabled == false,
              field.text(kAXValueAttribute)?.isEmpty != false else { throw Failure.existingInput }
        try Task.checkCancellation()
        guard try field.setValue(""), let cleared = form(in: app),
              cleared.matches(passwordStep, account: profile.login),
              cleared.primary.enabled == false,
              field.text(kAXValueAttribute)?.isEmpty != false
        else { throw Failure.unexpectedStep }

        let inputBeforeFill = inputEventCount
        var passwordWrite: AXError?
        var didSendRequest = false
        do {
            let write = try field.writePassword(secret)
            guard write == .success || write == .cannotComplete else { throw Failure.unexpectedStep }
            passwordWrite = write
            guard let ready = try await waitForForm(in: app, matching: {
                $0.matches(passwordStep, account: profile.login) && $0.primary.enabled == true
            })
            else { throw Failure.unexpectedStep }
            let value = passwordFieldValue(field.text(kAXValueAttribute), written: secret)
            let inputUnchanged = inputBeforeFill != nil && inputBeforeFill == inputEventCount
            guard value == .autofilled || ((value == .matchingMask || value == .unreadable) && inputUnchanged)
            else { throw Failure.unexpectedStep }
            try Task.checkCancellation()
            let result = try ready.primary.press()
            didSendRequest = result == .success || result == .cannotComplete
            if didSendRequest { await update(.waitingForApple) }
            guard didSendRequest else { throw Failure.submissionUnknown }
            logger.notice("Sent one password submission action")
            try await observeLoginResult(in: app, submitted: ready, account: profile.login,
                                         usingFallback: usingFallback, update: update)
        } catch {
            // A successful or indeterminate submission belongs to App Store. Stopping
            // observation must not touch the form while Apple may still be using it.
            if let passwordWrite, !didSendRequest || !Task.isCancelled {
                let sameForm = form(in: app)?.matches(passwordStep, account: profile.login) == true
                let value = sameForm ? passwordFieldValue(field.text(kAXValueAttribute), written: secret) : .unreadable
                let inputUnchanged = inputBeforeFill != nil && inputBeforeFill == inputEventCount
                if !didSendRequest || sameForm, !finishPasswordCleanup(
                    sameForm: sameForm, value: value, inputUnchanged: inputUnchanged,
                    writeUnconfirmed: passwordWrite == .cannotComplete,
                    clearAndConfirm: {
                        // Revalidate the matching form and ownership immediately before the
                        // only AX write allowed to proceed after cancellation.
                        let cleared = try? field.clearPasswordAfterFailure {
                            form(in: app)?.matches(passwordStep, account: profile.login) == true &&
                                canClearPassword(
                                    passwordFieldValue(field.text(kAXValueAttribute), written: secret),
                                    inputUnchanged: inputBeforeFill != nil && inputBeforeFill == inputEventCount
                                )
                        }
                        return cleared == true && field.text(kAXValueAttribute)?.isEmpty == true
                    }) {
                    let message = Task.isCancelled ? "已停止切换。" : error.localizedDescription
                    throw Failure.passwordCleanupUnconfirmed(message)
                }
            }
            throw error
        }
        logger.notice("App Store reported a signed-in session")
        return .signedIn
    }

    private static func prepareAccount(_ account: String, in current: Form, app: Element) async throws -> Form {
        try Task.checkCancellation()
        guard try current.login.setValue(""), let cleared = form(in: app),
              cleared.hasSameFields(as: current), cleared.login.text(kAXValueAttribute)?.isEmpty != false,
              try cleared.login.setValue(account),
              let ready = try await waitForForm(in: app, matching: {
                  $0.matches(current, account: account) && $0.primary.enabled == true
              })
        else { throw Failure.unexpectedStep }
        return ready
    }

    enum PasswordFieldValue { case empty, autofilled, matchingMask, differentLengthMask, changed, unreadable }

    static func passwordFieldValue(_ value: String?, written: String) -> PasswordFieldValue {
        guard let value else { return .unreadable }
        if value.isEmpty { return .empty }
        if value.utf8.elementsEqual(written.utf8) { return .autofilled }
        // App Store can expose its secure field with AppKit's private-use masking glyph.
        if value.allSatisfy({ $0 == "\u{F79A}" || $0 == "•" || $0 == "●" || $0 == "*" }) {
            return value.utf16.count == written.utf16.count ? .matchingMask : .differentLengthMask
        }
        return .changed
    }

    static func canClearPassword(_ value: PasswordFieldValue, inputUnchanged: Bool) -> Bool {
        value == .autofilled || (value == .matchingMask && inputUnchanged)
    }

    static func finishPasswordCleanup(sameForm: Bool, value: PasswordFieldValue,
                                      inputUnchanged: Bool, writeUnconfirmed: Bool = false,
                                      clearAndConfirm: () -> Bool) -> Bool {
        guard sameForm else { return false }
        switch value {
        case .empty, .changed:
            // A write that timed out might still arrive after this read.
            return !writeUnconfirmed
        default:
            return canClearPassword(value, inputUnchanged: inputUnchanged) && clearAndConfirm()
        }
    }

    private static var inputEventCount: UInt32? {
        // Quartz uses UInt32.max for its aggregate input-event counter.
        guard let anyInput = CGEventType(rawValue: UInt32.max) else { return nil }
        return CGEventSource.counterForEventType(.combinedSessionState, eventType: anyInput)
    }

    private static func observeLoginResult(in app: Element, submitted: Form, account: String,
                                           usingFallback: Bool, update: @MainActor @Sendable (Stage) -> Void) async throws {
        let clock = ContinuousClock()
        var deadline = clock.now + .seconds(45)
        var verificationObserved = false
        var resultChanged = submitted.failure == nil
        repeat {
            try Task.checkCancellation()
            let sheets = try app.windows().flatMap { $0.nestedSheets(depth: 4) }
            if sheets.contains(where: { hasVerificationPrompt($0) }) {
                guard usingFallback else { throw Failure.verificationRequired }
                if !verificationObserved {
                    deadline = clock.now + .seconds(90)
                    verificationObserved = true
                    await update(.waitingForVerification)
                }
            } else if let current = form(in: app) {
                if current.window == submitted.window, current.login.text(kAXValueAttribute) == account {
                    if let failure = current.failure, resultChanged || current.primary.enabled == false {
                        logger.notice("App Store reported an authentication error")
                        throw Failure.authenticationFailed(failure)
                    }
                    if current.failure == nil { resultChanged = true }
                }
            } else {
                resultChanged = true
                if sheets.isEmpty, storeMenuAction(in: app, titles: signOutTitles) != nil { return }
            }
            try await Task.sleep(for: .milliseconds(200))
        } while clock.now < deadline

        if verificationObserved { throw Failure.verificationRequired }
        if storeMenuAction(in: app, titles: signInTitles) != nil { throw Failure.stillSignedOut }
        throw Failure.submissionUnknown
    }

    private static func waitForEntry(in app: Element,
                                     bringStoreForward: @MainActor @Sendable () async throws -> Void) async throws -> Entry {
        if let entry = try await waitFor(timeout: .seconds(3), { try discoverEntry(in: app) }) { return entry }
        // On a cold launch the storefront and menu may not be published until the app is active.
        try await bringStoreForward()
        guard let entry = try await waitFor(timeout: .seconds(12), { try discoverEntry(in: app) }) else {
            logger.notice("Timed out waiting for an App Store sign-in entry")
            let windows = openWindows(try app.windows())
            if windows.isEmpty { throw Failure.notReady }
            if windows.contains(where: { !$0.sheets.isEmpty }),
               storeMenuItem(in: app, titles: signInTitles) != nil { throw Failure.manualSignIn }
            throw Failure.signInUnavailable
        }
        return entry
    }

    private static func openForm(for entry: Entry, in app: Element,
                                 bringStoreForward: @MainActor @Sendable () async throws -> Void,
                                 update: @MainActor @Sendable (Stage) -> Void) async throws -> Form {
        switch entry {
        case .signedIn:
            throw Failure.waitingForSignOut
        case .form(let existing):
            return existing
        case .signIn:
            await update(.openingSignIn)
            try await bringStoreForward()
            try raiseStorefront(in: app)
            if let existing = form(in: app), storeMenuItem(in: app, titles: signOutTitles) == nil {
                return existing
            }
            guard let action = try await waitFor(timeout: .seconds(5), {
                guard storeMenuItem(in: app, titles: signOutTitles) == nil else { throw Failure.signInUnavailable }
                return signInEntry(in: app)
            }) else { throw Failure.signInUnavailable }
            let result = try action.press()
            guard result == .success || result == .cannotComplete else { throw Failure.signInUnavailable }
            guard let opened = try await waitForForm(in: app, timeout: .seconds(12)) else {
                if try app.windows().contains(where: { !$0.sheets.isEmpty }) { throw Failure.manualSignIn }
                throw Failure.signInUnavailable
            }
            return opened
        case .welcome:
            throw Failure.storeWelcome
        }
    }

    private static func waitForSessionChange(
        in app: Element, currentLogin: String?, target: String,
        bringStoreForward: @MainActor @Sendable () async throws -> Void,
        consumeConfirmation: @MainActor @Sendable () -> Bool,
        update: @MainActor @Sendable (Stage) -> Void
    ) async throws -> Entry {
        await update(.waitingForSignOut(currentLogin))
        logger.notice("Waiting for sign-out confirmation or an App Store session change")
        var sentSignOut = false
        let next: Entry? = try await waitFor(timeout: .seconds(120), interval: .milliseconds(400)) {
            guard let entry = try discoverEntry(in: app) else { return nil }
            guard case .signedIn = entry, !entry.isSignedIn(as: target) else { return entry }
            if !sentSignOut, let currentLogin, await consumeConfirmation() {
                await update(.signingOut)
                try await bringStoreForward()
                try raiseStorefront(in: app)
                guard let action = try await waitFor(timeout: .seconds(5), {
                    let windows = openWindows(try app.windows())
                    guard let liveLogin = signedInIdentifier(in: windows), sameLogin(liveLogin, currentLogin),
                          !sameLogin(liveLogin, target), windows.allSatisfy({ $0.sheets.isEmpty })
                    else { throw Failure.signOutUnavailable }
                    return storeMenuAction(in: app, titles: signOutTitles)
                }) else { throw Failure.signOutUnavailable }
                let result = try action.press()
                guard result == .success || result == .cannotComplete else { throw Failure.signOutUnavailable }
                sentSignOut = true
                logger.notice("Sent user-confirmed App Store sign-out")
            }
            return nil
        }
        guard let next else { throw Failure.waitingForSignOut }
        return next
    }

    private static func raiseStorefront(in app: Element) throws {
        let windows = openWindows(try app.windows())
        guard windows.allSatisfy({ $0.sheets.isEmpty }),
              let storefront = one(windows.filter { $0.children.contains { $0.role == kAXSplitGroupRole } })
        else { return }
        try Task.checkCancellation()
        _ = AXUIElementPerformAction(storefront.raw, kAXRaiseAction as CFString)
    }

    private static func readSignedInIdentifier(in app: Element) async throws -> String? {
        guard let item = menuItems(in: app, menuTitles: ["App Store"]).first(where: {
            $0.enabled == true && settingsWindowTitles.contains(normalizedTitle($0.title))
        }) else { return nil }
        let result = try item.press()
        guard result == .success || result == .cannotComplete else { return nil }
        return try await waitFor(timeout: .seconds(3)) {
            signedInIdentifier(in: openWindows(try app.windows()))
        }
    }

    private enum Entry {
        case signedIn(String?), form(Form), signIn, welcome

        func isSignedIn(as login: String) -> Bool {
            guard case .signedIn(let identifier?) = self else { return false }
            return sameLogin(identifier, login)
        }
    }

    private static func discoverEntry(in app: Element) throws -> Entry? {
        let windows = openWindows(try app.windows())
        guard !windows.isEmpty else { return nil }
        let sheets = windows.flatMap { $0.nestedSheets(depth: 4) }
        if sheets.flatMap(\.children).contains(where: { $0.identifier == "AppStore.onboarding.continueButton" }) {
            return .welcome
        }
        if storeMenuItem(in: app, titles: signOutTitles) != nil {
            return .signedIn(signedInIdentifier(in: windows))
        }
        if let existing = form(in: app) { return .form(existing) }
        return signInEntry(in: app, requireEnabled: false) == nil ? nil : .signIn
    }

    private static func openWindows(_ windows: [Element]) -> [Element] {
        windows.filter { $0.role == kAXWindowRole && $0.minimized != true }
    }

    private static let settingsWindowTitles = ["设置", "設定", "偏好设置", "偏好設定", "Settings", "Preferences",
                                               "App Store 设置", "App Store 設定", "App Store Settings"]

    private static func normalizedTitle(_ title: String) -> String {
        title.replacingOccurrences(of: "\u{00a0}", with: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
    }

    private static func signedInIdentifier(in windows: [Element]) -> String? {
        // Only read the explicit session label in App Store settings. The sidebar shows a display name.
        let settings = windows.filter { settingsWindowTitles.contains(normalizedTitle($0.title)) }
        let labels = settings.flatMap { staticText(in: $0.descendants(depth: 6)) }
        return one(Array(Set(labels.compactMap(sessionIdentifier))))
    }

    static func sessionIdentifier(_ label: String) -> String? {
        let normalized = label.replacingOccurrences(of: "\u{00a0}", with: " ")
        let formats = [
            ("你在App Store中以", "身份登录。"),
            ("你已在App Store中以", "的身分登入。"),
            ("You’re signed in as ", " in the App Store."),
            ("You're signed in as ", " in the App Store.")
        ]
        for (prefix, suffix) in formats where normalized.hasPrefix(prefix) && normalized.hasSuffix(suffix) {
            let identifier = String(normalized.dropFirst(prefix.count).dropLast(suffix.count))
            if loginKey(identifier) != nil { return identifier }
        }
        return nil
    }

    static func sameLogin(_ first: String, _ second: String) -> Bool {
        guard let key = loginKey(first) else { return false }
        return key == loginKey(second)
    }

    private static func loginKey(_ value: String) -> String? {
        let login = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if login.wholeMatch(of: /[^\s@*•…]+@[^\s@*•…]+\.[^\s@*•…]+/) != nil { return login.lowercased() }
        let number = login.filter { !$0.isWhitespace && !"-().".contains($0) }
        if number.wholeMatch(of: /\+[1-9][0-9]{6,14}/) != nil { return number }
        return nil
    }

    private static let signInTitles = ["登录", "登入", "Sign In"]
    private static let signOutTitles = ["退出登录", "退出登入", "登出", "Sign Out"]

    private static func signInEntry(in app: Element, requireEnabled: Bool = true) -> Element? {
        let sheets = app.elements(kAXWindowsAttribute).flatMap(\.sheets)
        if sheets.isEmpty {
            return requireEnabled ? storeMenuAction(in: app, titles: signInTitles)
                : storeMenuItem(in: app, titles: signInTitles)
        }
        guard sheets.count == 1, let sheet = sheets.first, sheet.sheets.isEmpty else { return nil }
        return one(sheet.descendants(depth: 8).filter {
            $0.role == kAXButtonRole && $0.identifier == "AppStore.account.AppleAccountSignIn"
                && (!requireEnabled || $0.enabled == true)
        })
    }

    private static func storeMenuAction(in app: Element, titles: [String]) -> Element? {
        guard let item = storeMenuItem(in: app, titles: titles), item.enabled == true else { return nil }
        return item
    }

    private static func storeMenuItem(in app: Element, titles: [String]) -> Element? {
        one(menuItems(in: app, menuTitles: ["商店", "Store"]).filter { titles.contains(normalizedTitle($0.title)) })
    }

    private static func menuItems(in app: Element, menuTitles: [String]) -> [Element] {
        guard let bar: AXUIElement = app.attribute(kAXMenuBarAttribute),
              let menu = one(Element(bar).children.filter { $0.role == kAXMenuBarItemRole && menuTitles.contains($0.title) })
        else { return [] }
        return menu.children.flatMap(\.children).filter { $0.role == kAXMenuItemRole }
    }

    private static func waitForForm(in app: Element, timeout: Duration = .seconds(4),
                                    matching: (Form) -> Bool = { _ in true }) async throws -> Form? {
        try await waitFor(timeout: timeout) {
            _ = try app.windows()
            guard let current = form(in: app), matching(current) else { return nil }
            return current
        }
    }

    private static func waitFor<Value>(timeout: Duration, interval: Duration = .milliseconds(100),
                                       _ read: () async throws -> Value?) async throws -> Value? {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        repeat {
            try Task.checkCancellation()
            if let value = try await read() {
                try Task.checkCancellation()
                return value
            }
            try await Task.sleep(for: interval)
        } while clock.now < deadline
        return nil
    }

    private static func form(in app: Element) -> Form? {
        let sheets = app.elements(kAXWindowsAttribute).flatMap { window in
            window.nestedSheets(depth: 4).map { (window, $0) }
        }
        return one(sheets.compactMap { window, sheet -> Form? in
            let controls = sheet.children
            guard let primary = one(controls.filter {
                $0.role == kAXButtonRole && $0.identifier == "Primary Button" && signInTitles.contains($0.title)
            }), one(controls.filter { $0.role == kAXButtonRole && $0.identifier == "Cancel Button" }) != nil,
            let scroll = one(controls.filter { $0.role == kAXScrollAreaRole })
            else { return nil }
            let fields = scroll.children.filter { $0.role == kAXTextFieldRole }
            let logins = fields.filter {
                $0.subrole != kAXSecureTextFieldSubrole &&
                ["电子邮件或电话号码", "電子郵件或電話號碼", "Email or Phone Number"].contains($0.placeholder)
            }
            let passwords = fields.filter {
                $0.subrole == kAXSecureTextFieldSubrole && ["密码", "密碼", "Password"].contains($0.placeholder)
            }
            guard let login = one(logins), passwords.count <= 1, fields.count == 1 + passwords.count else { return nil }
            let titles = staticText(in: scroll.children)
            return Form(window: window, sheet: sheet, login: login, password: passwords.first, primary: primary,
                        purpose: purpose(of: titles), failure: authenticationFailure(in: titles))
        })
    }

    enum AuthenticationFailure { case unknown, credentials }

    private static func staticText(in elements: [Element]) -> [String] {
        elements.filter { $0.role == kAXStaticTextRole }
            .flatMap { [$0.title, $0.text(kAXValueAttribute) ?? "", $0.text(kAXDescriptionAttribute) ?? ""] }
    }

    static func authenticationFailure(in titles: [String]) -> AuthenticationFailure? {
        let text = titles.joined(separator: "\n").lowercased()
        if ["密码不正确", "帳號或密碼不正確", "密碼不正確", "incorrect password", "password is incorrect",
            "apple账户或密码不正确", "incorrect apple account or password"].contains(where: text.contains) {
            return .credentials
        }
        if ["发生未知错误", "發生未知錯誤", "unknown error occurred", "an unknown error"].contains(where: text.contains) {
            return .unknown
        }
        return nil
    }

    private static func hasVerificationPrompt(_ sheet: Element) -> Bool {
        let content = staticText(in: sheet.descendants(depth: 3)).joined(separator: "\n").lowercased()
        return ["输入验证码", "输入验证代码", "輸入驗證碼", "enter the verification code",
                "two-factor authentication"].contains(where: content.contains)
    }

    enum Purpose {
        case account, download, other

        var acceptsCredentials: Bool { self != .other }
    }

    static func purpose(of titles: [String]) -> Purpose {
        let headings = titles.map {
            $0.lowercased().filter { !$0.isWhitespace }
        }
        let protected = ["登录以购买", "登录以从appstore购买", "登入以購買", "登入以從appstore購買",
                         "登录以订阅", "登入以訂閱", "signintopurchase", "signintosubscribe", "signintobuy"]
        if headings.contains(where: { title in protected.contains(where: title.hasPrefix) }) { return .other }
        let downloads = ["登录以从appstore下载", "登入以從appstore下載", "signintodownload"]
        if headings.contains(where: { title in downloads.contains(where: title.hasPrefix) }) { return .download }
        let accounts = ["登录apple账户", "登入apple帳號", "登入apple帳戶", "signinwithyourappleaccount", "signintoyourappleaccount", "signinwithappleaccount"]
        if headings.contains(where: { title in accounts.contains(where: title.hasPrefix) }) { return .account }
        return .other
    }

    private static func one<Value>(_ values: [Value]) -> Value? {
        values.count == 1 ? values.first : nil
    }

    private struct Form {
        let window: Element
        let sheet: Element
        let login: Element
        let password: Element?
        let primary: Element
        let purpose: Purpose
        let failure: AuthenticationFailure?

        func hasSameFields(as original: Self) -> Bool {
            window == original.window && sheet == original.sheet && login == original.login &&
                password == original.password && purpose == original.purpose
        }

        func matches(_ original: Self, account: String) -> Bool {
            hasSameFields(as: original) && login.text(kAXValueAttribute) == account
        }
    }

    private struct Element: Equatable {
        let raw: AXUIElement

        init(_ raw: AXUIElement) { self.raw = raw }
        static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.raw, rhs.raw) }

        func attribute<Value>(_ name: String) -> Value? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(raw, name as CFString, &result) == .success else { return nil }
            return result as? Value
        }

        func elements(_ name: String) -> [Element] {
            let nodes: [AXUIElement] = attribute(name) ?? []
            return nodes.map(Element.init)
        }

        func windows() throws -> [Element] {
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(raw, kAXWindowsAttribute as CFString, &value)
            try Self.checkAccess(result)
            return (value as? [AXUIElement] ?? []).map(Element.init)
        }

        private static func checkAccess(_ result: AXError) throws {
            if result == .apiDisabled {
                logger.notice("The system denied accessibility messaging to App Store")
                throw Failure.accessibility
            }
        }

        func text(_ name: String) -> String? { attribute(name) }
        var title: String { text(kAXTitleAttribute) ?? "" }
        var role: String? { text(kAXRoleAttribute) }
        var subrole: String? { text(kAXSubroleAttribute) }
        var identifier: String? { text(kAXIdentifierAttribute) }
        var enabled: Bool? { attribute(kAXEnabledAttribute) }
        var minimized: Bool? { attribute(kAXMinimizedAttribute) }
        var placeholder: String { text(kAXPlaceholderValueAttribute) ?? "" }
        var children: [Element] { elements(kAXChildrenAttribute) }
        var sheets: [Element] { children.filter { $0.role == kAXSheetRole } }

        func nestedSheets(depth: Int) -> [Element] {
            let direct = sheets
            return depth == 0 ? direct : direct + direct.flatMap { $0.nestedSheets(depth: depth - 1) }
        }

        func descendants(depth: Int) -> [Element] {
            [self] + (depth > 0 ? children.prefix(30).flatMap { $0.descendants(depth: depth - 1) } : [])
        }

        func press() throws -> AXError {
            try Task.checkCancellation()
            let result = AXUIElementPerformAction(raw, kAXPressAction as CFString)
            try Self.checkAccess(result)
            if result != .success { logger.notice("App Store AXPress returned \(result.rawValue)") }
            return result
        }

        func setValue(_ value: String) throws -> Bool {
            let result = try writeValue(value)
            return result == .success || result == .cannotComplete
        }

        func writePassword(_ value: String) throws -> AXError {
            try writeValue(value)
        }

        func clearPasswordAfterFailure(ifStillOwned: @escaping () -> Bool) throws -> Bool {
            try writeValue("", clearance: ifStillOwned) == .success
        }

        private func writeValue(_ value: String, clearance: (() -> Bool)? = nil) throws -> AXError {
            if clearance == nil { try Task.checkCancellation() }
            var writable = DarwinBoolean(false)
            let key = kAXValueAttribute as CFString
            let check = AXUIElementIsAttributeSettable(raw, key, &writable)
            try Self.checkAccess(check)
            guard check == .success, writable.boolValue else { return .failure }
            if let clearance {
                guard clearance() else { return .failure }
            } else {
                try Task.checkCancellation()
            }
            let result = AXUIElementSetAttributeValue(raw, key, value as CFString)
            try Self.checkAccess(result)
            if result != .success { logger.notice("App Store AXSetValue returned \(result.rawValue)") }
            // A timed-out write can still complete in App Store. Every filling step verifies the value before advancing.
            return result
        }
    }
}
