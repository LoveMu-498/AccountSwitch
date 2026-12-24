import Foundation
import LocalAuthentication
import Observation
import os

enum AccountPreferences {
    static let verifyActions = "verifyAccountActions"
    static let showMenuBar = "showAccountSwitchInMenuBar"
}

@MainActor
@Observable
final class AccountAuthorization {
    enum Action: Equatable {
        case switchAccount(UUID)
        case removeAccount(UUID)
        case permanentlyRemoveAccount(UUID)
        case savePassword(UUID)
        case removePassword(UUID)
        case disableVerification

        var passwordOperation: PasswordOperation? {
            switch self {
            case .switchAccount(let id): .read(id)
            case .savePassword(let id): .save(id)
            case .removePassword(let id), .permanentlyRemoveAccount(let id): .remove(id)
            case .removeAccount, .disableVerification: nil
            }
        }
    }

    enum PasswordOperation: Equatable, Sendable {
        case read(UUID), save(UUID), remove(UUID)
    }

    final class PasswordApproval: Sendable {
        private let pending: OSAllocatedUnfairLock<PasswordOperation?>

        fileprivate init(_ operation: PasswordOperation) {
            pending = OSAllocatedUnfairLock(initialState: operation)
        }

        func consume(for operation: PasswordOperation) -> Bool {
            pending.withLock { approved in
                guard approved == operation else { return false }
                approved = nil
                return true
            }
        }
    }

    enum Method: Equatable {
        case deviceOwner, touchID
    }

    private(set) var activeAction: Action?
    private var verificationID: UUID?
    private(set) var canUseTouchID = false
    var isAuthenticating: Bool { activeAction != nil }
    private let preferences: UserDefaults
    private let evaluate: @MainActor (String, Method) async throws -> Bool

    init(preferences: UserDefaults = .standard,
         evaluate: @escaping @MainActor (String, Method) async throws -> Bool = AccountAuthorization.evaluateOwner) {
        self.preferences = preferences
        self.evaluate = evaluate
        refreshAuthenticationMethod()
    }

    func refreshAuthenticationMethod() {
        let context = LAContext()
        canUseTouchID = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            && context.biometryType == .touchID
    }

    func verify(_ action: Action, reason: String) async throws -> Bool {
        guard !isAuthenticating, case .removeAccount = action else { return false }
        guard verificationRequired else { return true }
        return try await verifyOwner(action, reason: reason, method: .deviceOwner)
    }

    func approvePasswordAction(_ action: Action, reason: String) async throws -> PasswordApproval? {
        guard !isAuthenticating, let operation = action.passwordOperation,
              try await verifyOwner(action, reason: reason, method: .touchID) else { return nil }
        return PasswordApproval(operation)
    }

    func setVerificationRequired(_ required: Bool) async throws {
        guard !isAuthenticating, required != verificationRequired else { return }
        if !required {
            guard try await verifyOwner(.disableVerification, reason: "关闭移除账号时的身份验证。",
                                        method: .deviceOwner) else { return }
        }
        preferences.set(required, forKey: AccountPreferences.verifyActions)
    }

    private var verificationRequired: Bool {
        preferences.object(forKey: AccountPreferences.verifyActions) as? Bool ?? true
    }

    func releaseSwitchVerification(for profileID: UUID) {
        guard activeAction == .switchAccount(profileID) else { return }
        verificationID = nil
        activeAction = nil
    }

    private func verifyOwner(_ action: Action, reason: String, method: Method) async throws -> Bool {
        try Task.checkCancellation()
        refreshAuthenticationMethod()
        let id = UUID()
        verificationID = id
        activeAction = action
        defer {
            if verificationID == id {
                verificationID = nil
                activeAction = nil
            }
        }
        let verified = try await evaluate(reason, method)
        try Task.checkCancellation()
        guard verificationID == id else { throw CancellationError() }
        return verified
    }

    private static func evaluateOwner(_ reason: String, method: Method) async throws -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "取消"
        context.touchIDAuthenticationAllowableReuseDuration = 0
        let policy: LAPolicy = method == .touchID ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
        if method == .touchID { context.localizedFallbackTitle = "" }
        var error: NSError?
        guard context.canEvaluatePolicy(policy, error: &error),
              method != .touchID || context.biometryType == .touchID else {
            throw method == .touchID ? Failure.touchIDUnavailable : Failure.unavailable
        }

        let invalidate: @MainActor @Sendable () -> Void = { context.invalidate() }
        defer { invalidate() }
        do {
            return try await withTaskCancellationHandler {
                try await context.evaluatePolicy(policy, localizedReason: reason)
            } onCancel: {
                Task { @MainActor in invalidate() }
            }
        } catch let error as LAError where [.userCancel, .systemCancel, .appCancel, .userFallback].contains(error.code) {
            return false
        } catch let error as LAError where method == .touchID
            && [.biometryLockout, .biometryNotAvailable, .biometryNotEnrolled].contains(error.code) {
            throw Failure.touchIDUnavailable
        } catch let error as LAError where error.code == .authenticationFailed {
            throw Failure.rejected
        }
    }

    private enum Failure: LocalizedError {
        case unavailable
        case touchIDUnavailable
        case rejected

        var errorDescription: String? {
            switch self {
            case .unavailable: "此 Mac 暂时无法验证身份，请检查 Touch ID 或登录密码。"
            case .touchIDUnavailable: "此操作需要 Touch ID。请确认已录入指纹，或解锁 Mac 后重试。"
            case .rejected: "身份验证未通过，请重试。"
            }
        }
    }
}
