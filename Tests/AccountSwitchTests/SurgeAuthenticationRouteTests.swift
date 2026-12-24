import Foundation
import Testing
@testable import AccountSwitch

struct SurgeAuthenticationRouteTests {
    private static let policy = "🇺🇸 美国出口"
    private static let good = SurgeAuthenticationRoute.Response(
        0, Data(#"{"status":404,"policy":"🇺🇸 美国出口"}"#.utf8)
    )

    @Test(arguments: ["reachable", "missing", "timeout", "stopped", "global", "runtime", "reject", "invalidJSON", "unknownPolicy"])
    func preservesExistingRouteWhenFallbackDoesNotApply(_ scenario: String) async throws {
        try await fixture(scenario) { route, cli, _ in
            let id = UUID()
            let result = try await route.prepare(policy: Self.policy, for: id)
            let expected: SurgeAuthenticationRoute.Preparation = switch scenario {
            case "reachable": .original
            case "missing": .unavailable(.launch)
            case "timeout": .unavailable(.timeout)
            case "stopped": .unavailable(.command)
            case "global": .unavailable(.mode)
            case "runtime", "reject": .unavailable(.protectedRule)
            case "invalidJSON": .unavailable(.unsupported)
            default: .unavailable(.policy)
            }
            #expect(result == expected)
            #expect(await route.finish(id))
            #expect(await cli.adds == 0)
            #expect(await cli.removals == 0)
        }
    }

    @Test func unconfiguredAccountDoesNotInvokeSurge() async throws {
        let route = SurgeAuthenticationRoute(journal: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)) { _ in
            Issue.record("An unconfigured account should not invoke Surge")
            return nil
        }
        let id = UUID()
        let result = try await route.prepare(policy: nil, for: id)
        #expect(result == .original)
        #expect(await route.finish(id))
    }

    @Test func appliesOnlyOneExactRuleAndPreservesUnrelatedRules() async throws {
        try await fixture("working") { route, cli, journal in
            let id = UUID()
            try await route.prepare(policy: Self.policy, for: id)
            #expect(await cli.adds == 1)
            let rules = await cli.rules
            let rule = try #require(rules.last)
            #expect(rule.contains("(DOMAIN,gsa.apple.com)"))
            #expect(rule.contains("(DEST-PORT,443)"))
            #expect(rule.hasSuffix(Self.policy))
            #expect(await route.finish(UUID()))
            #expect(await cli.rules == rules)
            #expect(await route.finish(id))
            #expect(await cli.rules == [CLI.unrelated])
            #expect(!FileManager.default.fileExists(atPath: journal.path))
        }
    }

    @Test(arguments: ["lostAddReply", "wrongMatch", "unreachableAfterAdd", "modeChanged"])
    func rollsBackWhenTheCLIResponseDoesNotVerifyTheChange(_ scenario: String) async throws {
        try await fixture(scenario) { route, cli, _ in
            let id = UUID()
            let result = try await route.prepare(policy: Self.policy, for: id)
            #expect(result == .unavailable(.apply))
            #expect(await route.finish(id))
            #expect(await cli.adds == 1)
            #expect(await cli.removals == 1)
            #expect(await cli.rules == [CLI.unrelated])
        }
    }

    @Test func cancellationDoesNotDeleteAnotherAttemptAndReleasesItsRule() async throws {
        try await fixture("working") { route, cli, _ in
            let id = UUID()
            let attempt = Task {
                do {
                    try await route.prepare(policy: Self.policy, for: id)
                    try await Task.sleep(for: .seconds(30))
                } catch {}
                return await route.finish(id)
            }
            while await cli.adds == 0 { await Task.yield() }
            let next = UUID()
            await #expect(throws: SurgeAuthenticationRoute.Failure.cleanupPending) {
                try await route.prepare(policy: nil, for: next)
            }
            #expect(await route.finish(next))
            attempt.cancel()
            #expect(await attempt.value)
            #expect(await cli.rules == [CLI.unrelated])
        }
    }

    @Test func failedRemovalCanBeRecoveredByTheNextRun() async throws {
        try await fixture("working") { route, cli, journal in
            let id = UUID()
            try await route.prepare(policy: Self.policy, for: id)
            await cli.setRemovalBlocked(true)
            #expect(await route.finish(id) == false)
            #expect(FileManager.default.fileExists(atPath: journal.path))
            let restarted = SurgeAuthenticationRoute(journal: journal) { await cli.run($0) }
            await cli.setRemovalBlocked(false)
            await restarted.recover()
            #expect(await cli.rules == [CLI.unrelated])
            #expect(!FileManager.default.fileExists(atPath: journal.path))
        }
    }

    @Test func existingProfilesAndInvalidPolicyNames() throws {
        let data = Data(#"{"id":"503478DE-0077-4E0A-B274-5488CC46209F","name":"测试","region":"美国","login":"fixture@example.invalid"}"#.utf8)
        let profile = try JSONDecoder().decode(AccountProfile.self, from: data)
        #expect(profile.surgePolicy == nil)
        #expect(SurgeAuthenticationRoute.acceptsPolicy(Self.policy))
        #expect(!SurgeAuthenticationRoute.acceptsPolicy("Proxy,DIRECT"))
        #expect(!SurgeAuthenticationRoute.acceptsPolicy("Proxy\nFINAL"))
    }

    private func fixture(
        _ scenario: String,
        _ check: (SurgeAuthenticationRoute, CLI, URL) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "AccountSwitch-Surge-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = directory.appending(path: "journal.json")
        let cli = CLI(scenario)
        try await check(SurgeAuthenticationRoute(journal: journal) { await cli.run($0) }, cli, journal)
    }

    private actor CLI {
        static let unrelated = "DOMAIN,fixture.example.invalid,DIRECT"
        let scenario: String
        private(set) var rules = [unrelated]
        private(set) var adds = 0
        private(set) var removals = 0
        private var removalBlocked = false

        init(_ scenario: String) { self.scenario = scenario }

        func setRemovalBlocked(_ value: Bool) { removalBlocked = value }

        func run(_ args: [String]) -> SurgeAuthenticationRoute.Response? {
            switch Array(args.prefix(2)) {
            case ["mode", "get"]:
                if scenario == "timeout" { return .init(-1) }
                if scenario == "stopped" { return .init(1) }
                if scenario == "missing" { return nil }
                let mode = scenario == "global" || (scenario == "modeChanged" && adds > 0) ? "proxy" : "rule"
                return json(["mode": mode])
            case ["rule", "match"]:
                if rules.count > 1, scenario != "wrongMatch" {
                    return json(["rule": rules.last!, "policy": policy, "rule-source": ["type": "runtime"]])
                }
                let resolved = scenario == "reject" ? "REJECT" : "DIRECT"
                return json(["rule": "DOMAIN,gsa.apple.com,\(resolved)", "policy": resolved,
                             "rule-source": ["type": scenario == "runtime" ? "runtime" : "profile"]])
            case ["http", "probe"]:
                if args.count == 4 { return scenario == "unknownPolicy" ? .init(1) : good }
                if let rule = rules.last, rules.count > 1, scenario != "unreachableAfterAdd" {
                    return json(["status": 404, "policy": policy, "rule": rule])
                }
                if scenario == "reachable" { return json(["status": 404, "policy": "DIRECT"]) }
                if scenario == "invalidJSON" { return .init(0, Data("unsupported".utf8)) }
                return .init(1)
            case ["rule", "temp"]:
                switch args[2] {
                case "list": return json(["rules": rules])
                case "add":
                    adds += 1
                    rules.append(args[3])
                    return .init(scenario == "lostAddReply" ? 1 : 0)
                case "remove":
                    removals += 1
                    if removalBlocked { return .init(1) }
                    rules.removeAll { $0 == args[3] }
                    return .init(0)
                default: return .init(1)
                }
            default: return .init(1)
            }
        }

        private func json(_ object: [String: Any]) -> SurgeAuthenticationRoute.Response {
            .init(0, try! JSONSerialization.data(withJSONObject: object))
        }
    }
}
