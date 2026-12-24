import Foundation
import OSLog

actor SurgeAuthenticationRoute {
    static let shared = SurgeAuthenticationRoute(
        journal: URL.applicationSupportDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "org.accountswitch.AccountSwitch", directoryHint: .isDirectory)
            .appending(path: "surge-authentication-rule.json")
    )

    enum Failure: LocalizedError {
        case cleanupPending

        var errorDescription: String? {
            "无法确认 Surge 临时规则已撤回。请启动 Surge，检查临时规则后重试。"
        }
    }

    enum Preparation: Equatable {
        case original, fallback, unavailable(Warning)
    }

    enum Warning: String, Sendable {
        case busy = "无法锁定临时规则记录。请关闭其他 AccountSwitch 实例并检查文件权限。"
        case invalidName = "备用策略名称无效。请编辑账号，核对策略名称。"
        case launch = "无法启动 surge-cli。请确认 Surge 已安装在「应用程序」中并可运行。"
        case timeout = "surge-cli 响应超时。请检查 Surge 和网络连接。"
        case command = "Surge 命令执行失败。请启动 Surge 并检查命令行工具是否可用。"
        case unsupported = "无法读取 Surge 返回的数据。请检查 Surge 版本及命令行支持。"
        case mode = "备用策略需要 Surge 使用规则模式。请检查出站模式。"
        case protectedRule = "已有临时规则或拒绝规则。请在 Surge 中检查 Apple 认证域名的匹配结果。"
        case policy = "无法通过备用策略连接 Apple。请检查策略名称和可用性。"
        case changed = "Surge 模式或规则已变化。请核对当前配置后重试。"
        case journal = "无法保存临时规则记录。请检查磁盘空间和文件权限。"
        case apply = "未能确认备用策略生效。请检查 Surge 的临时规则和网络连接。"
    }

    struct Response: Sendable {
        let status: Int32
        let data: Data

        init(_ status: Int32, _ data: Data = Data()) {
            self.status = status
            self.data = data
        }

        var timedOut: Bool { status == -1 }

        func decode<Value: Decodable>(_ type: Value.Type) -> Value? {
            guard status == 0 else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
    }

    private struct Mode: Decodable { let mode: String }
    private struct RuleList: Decodable { let rules: [String] }
    private struct Match: Decodable {
        struct Source: Decodable { let type: String }
        let rule: String?
        let policy: String
        let source: Source?

        enum CodingKeys: String, CodingKey {
            case rule, policy
            case source = "rule-source"
        }
    }
    private struct Probe: Decodable {
        let status: Int
        let policy: String
        let rule: String?

        var reachable: Bool { (200..<500).contains(status) }
    }

    private struct Lease: Codable, Equatable {
        let id: UUID
        let policy: String

        var rule: String {
            // The reserved .invalid name is an ownership marker; the exact host still gates the rule.
            let marker = "\(id.uuidString.lowercased()).accountswitch.invalid"
            return "AND,((DOMAIN,\(SurgeAuthenticationRoute.host)), (DEST-PORT,443), (NOT,((DOMAIN,\(marker))))),\(policy)"
        }

        func matches(_ text: String) -> Bool {
            let suffix = "," + policy
            guard text.hasSuffix(suffix) else { return false }
            return text.dropLast(suffix.count).filter { !$0.isWhitespace }
                == rule.dropLast(suffix.count).filter { !$0.isWhitespace }
        }
    }

    private enum Journal {
        case empty, lease(Lease), unreadable
    }

    private static let host = "gsa.apple.com"
    private static let cli = URL(filePath: "/Applications/Surge.app/Contents/Applications/surge-cli")
    private static let logger = Logger(subsystem: "org.accountswitch.AccountSwitch", category: "SurgeAuthenticationRoute")
    private let journal: URL
    private let command: @Sendable ([String]) async -> Response?
    private var owner: UUID?
    private var lock: FileHandle?

    init(journal: URL, command: @escaping @Sendable ([String]) async -> Response? = SurgeAuthenticationRoute.run) {
        self.journal = journal
        self.command = command
    }

    static func acceptsPolicy(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        name.count <= 200 && !name.contains(",") && !name.contains("#") &&
        !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    func recover() async {
        guard owner == nil, case .lease = readJournal(), acquireLock() else { return }
        let id = UUID()
        owner = id
        defer { releaseLock() }
        _ = await clearJournal()
    }

    @discardableResult
    func prepare(policy: String?, for id: UUID) async throws -> Preparation {
        try Task.checkCancellation()
        if policy == nil, owner == nil, case .empty = readJournal() { return .original }
        guard owner == nil else { throw Failure.cleanupPending }
        guard acquireLock() else {
            if case .empty = readJournal() { return policy == nil ? .original : .unavailable(.busy) }
            throw Failure.cleanupPending
        }
        owner = id

        guard await clearJournal() else { throw Failure.cleanupPending }
        try Task.checkCancellation()
        guard let policy else { return .original }
        guard Self.acceptsPolicy(policy) else { return .unavailable(.invalidName) }
        guard let response = await command(["mode", "get"]) else { return .unavailable(.launch) }
        if response.timedOut { return .unavailable(.timeout) }
        guard response.status == 0 else { return .unavailable(.command) }
        guard let mode = response.decode(Mode.self) else { return .unavailable(.unsupported) }
        guard mode.mode == "rule" else { return .unavailable(.mode) }
        guard let original = await match(), let source = original.source else { return .unavailable(.unsupported) }
        guard source.type != "runtime", !original.policy.hasPrefix("REJECT") else {
            return .unavailable(.protectedRule)
        }

        let url = "https://\(Self.host)/"
        guard let baseline = await command(["http", "probe", url]) else { return .unavailable(.launch) }
        if baseline.status == 0 {
            guard let probe = baseline.decode(Probe.self) else { return .unavailable(.unsupported) }
            if probe.reachable { return .original }
        }
        try Task.checkCancellation()
        guard let alternate = await command(["http", "probe", url, policy]) else { return .unavailable(.launch) }
        if alternate.timedOut { return .unavailable(.timeout) }
        guard let probe = alternate.decode(Probe.self), probe.policy == policy, probe.reachable else {
            return .unavailable(.policy)
        }
        try Task.checkCancellation()

        // Recheck after probing, so a profile change or a user's new temporary rule wins.
        guard await command(["mode", "get"])?.decode(Mode.self)?.mode == "rule",
              let current = await match(), current.source?.type == source.type,
              current.rule == original.rule, current.policy == original.policy else { return .unavailable(.changed) }
        guard let before = await list() else { return .unavailable(.command) }

        let lease = Lease(id: id, policy: policy)
        guard !before.rules.contains(where: lease.matches) else { return .unavailable(.protectedRule) }
        guard persist(lease) else { return .unavailable(.journal) }
        try Task.checkCancellation()
        let added = await command(["rule", "temp", "add", lease.rule])
        // A transport failure can arrive after Surge has applied the mutation.
        guard added?.status == 0, let applied = await match(),
              applied.source?.type == "runtime", let appliedRule = applied.rule, lease.matches(appliedRule),
              let probe = await command(["http", "probe", url])?.decode(Probe.self), probe.reachable,
              let probedRule = probe.rule, lease.matches(probedRule),
              await command(["mode", "get"])?.decode(Mode.self)?.mode == "rule"
        else {
            guard await clearJournal() else { throw Failure.cleanupPending }
            return .unavailable(.apply)
        }
        Self.logger.notice("Applied a temporary Apple authentication route")
        try Task.checkCancellation()
        return .fallback
    }

    func finish(_ id: UUID) async -> Bool {
        guard owner == id else { return true }
        defer { releaseLock() }
        return await clearJournal()
    }

    private func acquireLock() -> Bool {
        let directory = journal.deletingLastPathComponent()
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { return false }

        let path = journal.deletingPathExtension().appendingPathExtension("lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return false }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
        lock = file
        return true
    }

    private func releaseLock() {
        try? lock?.close()
        lock = nil
        owner = nil
    }

    private func match() async -> Match? {
        await command(["rule", "match", Self.host])?.decode(Match.self)
    }

    private func list() async -> RuleList? {
        await command(["rule", "temp", "list"])?.decode(RuleList.self)
    }

    private func readJournal() -> Journal {
        do {
            let lease = try JSONDecoder().decode(Lease.self, from: Data(contentsOf: journal))
            return Self.acceptsPolicy(lease.policy) ? .lease(lease) : .unreadable
        } catch CocoaError.fileReadNoSuchFile {
            return .empty
        } catch {
            return .unreadable
        }
    }

    private func persist(_ lease: Lease) -> Bool {
        do {
            try JSONEncoder().encode(lease).write(to: journal, options: .atomic)
            return true
        } catch {
            Self.logger.error("Could not record a temporary Surge rule")
            return false
        }
    }

    private func clearJournal() async -> Bool {
        let lease: Lease
        switch readJournal() {
        case .empty: return true
        case .unreadable: return false
        case .lease(let recorded): lease = recorded
        }

        for attempt in 0...2 {
            guard let rules = await list() else { continue }
            guard let exactRule = rules.rules.first(where: lease.matches) else {
                do {
                    try FileManager.default.removeItem(at: journal)
                    return true
                } catch CocoaError.fileNoSuchFile {
                    return true
                } catch {
                    return false
                }
            }
            if attempt < 2 { _ = await command(["rule", "temp", "remove", exactRule]) }
        }
        Self.logger.error("Temporary Surge rule cleanup is pending")
        return false
    }

    static func run(_ args: [String]) async -> Response? {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = cli
            process.arguments = ["--raw"] + args
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            do { try process.run() } catch { return nil }
            try? output.fileHandleForWriting.close()
            let timeout = DispatchWorkItem {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3, execute: timeout)
            defer { timeout.cancel() }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Response(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL ? -1 : process.terminationStatus, data)
        }.value
    }
}
