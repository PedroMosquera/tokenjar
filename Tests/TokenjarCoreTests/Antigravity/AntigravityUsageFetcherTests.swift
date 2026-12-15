import Foundation
import Testing
@testable import TokenjarCore

/// `usage-1.5.15.stdout.json` has the shape of a real agy 1.5.15 answer with made-up values. The other fixtures follow
/// the field names of CodexBar's agy test fixture.
final class AntigravityUsageFetcherTests {
    let temp = TemporaryDirectory()
    var home: URL { temp.url }
    let account = AccountConfig(id: "agy-test", provider: .antigravity, label: "Google")
    let now = Date(timeIntervalSince1970: 1_791_660_000)

    init() throws {
        try FileManager.default.createDirectory(at: home.appending(path: "bin"), withIntermediateDirectories: true)
    }

    // MARK: Version gate

    @Test(arguments: [
        ("1.1.11\n", [1, 1, 11]),
        ("agy version 1.2 (abc1234)", [1, 2, 0]),
        ("agy/1.1.10 darwin-arm64", [1, 1, 10]),
        ("Antigravity CLI v1.3.0-beta.2", [1, 3, 0]),
        ("Node.js v22.3.0\nagy 1.0.4\n", [1, 0, 4]),
        ("v22.3.0\nagy 1.0.4\n", [1, 0, 4]),
    ])
    func readsTheAgyVersionNotOtherNumbers(text: String, version: [Int]) {
        #expect(AntigravityUsageFetcher.version(in: text) == version)
    }

    @Test(arguments: [
        "agy (dev build)",
        "agy (dev build) node 22.3.0",
        "error: unknown option '--version' (see docs v2.0)",
        "Node.js v22.3.0",
        "agy 1.1.11abc",
    ])
    func refusesTextWithoutAnAnchoredAgyVersion(text: String) {
        #expect(AntigravityUsageFetcher.version(in: text) == nil)
    }

    @Test(arguments: [
        ([1, 1, 11], true), ([1, 1, 12], true), ([1, 2, 0], true), ([2, 0, 0], true),
        ([1, 1, 10], false), ([1, 0, 99], false), ([0, 9, 0], false),
    ])
    func requiresAtLeast1_1_11(version: [Int], supported: Bool) {
        #expect(AntigravityUsageFetcher.isSupported(version) == supported)
    }

    @Test(arguments: [
        (output("agy 1.1.10"), FetchError.cliTooOld(name: "agy", minimum: "1.1.11")),
        (output("Node.js v22.3.0\nagy 1.0.4\n"), .cliTooOld(name: "agy", minimum: "1.1.11")),
        (output("agy (dev build)"), .unsupported("Could not read the agy version")),
        (output("", stderr: "agy 1.2.0\n"), .unsupported("Could not read the agy version")),
        (output("agy 1.2.0\n", stderr: "error: unknown option '--version' (see docs v2.0)\n", exitCode: 2), .unsupported("Could not read the agy version")),
    ])
    func refusesOldOrUnknownVersionsBeforeAskingForUsage(version: ProcessResult, expected: FetchError) async throws {
        let runner = try agy(version: version, usage: output(fixtureText("Antigravity/usage-snake.json")))
        await #expect(throws: expected) { try await self.fetch(runner) }
        #expect(runner.calls.map(\.arguments) == [["--version"]])
    }

    @Test func cachesSupportedVersionUntilTheBinaryChanges() async throws {
        let cache = AntigravityUsageFetcher.VersionCache()
        let usage = output(try fixtureText("Antigravity/usage-snake.json"))
        let runner = agy(version: output("agy 1.5.15"), usage: usage)
        let context = try context(runner)
        let fetcher = AntigravityUsageFetcher(versionCache: cache)

        _ = try await fetcher.fetch(account, context: context)
        _ = try await fetcher.fetch(account, context: context)
        #expect(runner.calls.map(\.arguments) == [
            ["--version"], ["-p", "/usage", "--output-format", "json"],
            ["-p", "/usage", "--output-format", "json"],
        ])

        // Rewriting the binary changes its size and fingerprint, so the next check re-verifies --version.
        let binary = home.appending(path: "bin/agy")
        try Data("#!/bin/sh\n# 1.6.0\n".utf8).write(to: binary)
        _ = try await fetcher.fetch(account, context: context)
        #expect(runner.calls.map(\.arguments) == [
            ["--version"], ["-p", "/usage", "--output-format", "json"],
            ["-p", "/usage", "--output-format", "json"],
            ["--version"], ["-p", "/usage", "--output-format", "json"],
        ])
    }

    // MARK: Invocation

    @Test func missingBinaryIsCLINotFoundWithoutRunningAnything() async throws {
        let runner = try agy(usage: output(fixtureText("Antigravity/usage-snake.json")))
        let context = try context(runner, agyPath: home.appending(path: "bin/not-installed").path)
        await #expect(throws: FetchError.cliNotFound("agy")) {
            try await AntigravityUsageFetcher().fetch(self.account, context: context)
        }
        #expect(runner.calls.isEmpty)
    }

    @Test func runsReadOnlyUsageCommandFromTheProbeDirectory() async throws {
        let runner = try agy(usage: output(fixtureText("Antigravity/usage-snake.json")))
        let context = try context(runner)
        try makeWorldReadableDirectory(context.paths.supportDirectory)
        _ = try await AntigravityUsageFetcher().fetch(account, context: context)

        #expect(try posixMode(context.paths.supportDirectory) == 0o700)
        #expect(try posixMode(context.paths.probeDirectory) == 0o700)
        #expect(runner.calls.map(\.arguments) == [["--version"], ["-p", "/usage", "--output-format", "json"]])
        let usage = try #require(runner.calls.last)
        #expect(usage.executable.path == home.appending(path: "bin/agy").path)
        #expect(usage.currentDirectory == context.paths.probeDirectory)
        #expect(FileManager.default.fileExists(atPath: context.paths.probeDirectory.path))
        #expect(usage.environment == context.cli.baseEnvironment())
        #expect(usage.timeout == 100)
        #expect(usage.outputLimit == 1 << 20)
    }

    /// A failed run or an error payload is classified without carrying stderr or the payload's detail.
    @Test(arguments: [
        (output("", stderr: "You are not signed in. Run agy and log in.\n", exitCode: 1), FetchError.notSignedIn),
        (output("", stderr: "Post https://example.invalid: dial tcp 10.0.0.1:443: connect: connection refused\n", exitCode: 1), .network("agy could not reach Antigravity")),
        (output("", stderr: "lookup api.example.invalid: no such host\n", exitCode: 1), .network("agy could not reach Antigravity")),
        (output("", stderr: "stream closed: unexpected EOF\n", exitCode: 1), .network("agy could not reach Antigravity")),
        (output("", stderr: "internal error: placeholder detail\n", exitCode: 2), .parse("agy exited with status 2")),
        (output("", exitCode: 15, timedOut: true), .timeout),
        (output(#"{"error":{"code":"UNAUTHENTICATED","message":"Please sign in"}}"#), .notSignedIn),
        (output(#"{"error":{"message":"dial tcp: i/o timeout"}}"#), .network("agy could not reach Antigravity")),
        (output(#"{"command":{"name":"usage","error":{"code":"UNAVAILABLE","message":"placeholder detail"}}}"#), .parse("agy /usage reported an error")),
        (output(#"{"result":{"error":"placeholder detail"}}"#), .parse("agy /usage reported an error")),
        (output("Usage: agy [options] [prompt]\n"), .parse("agy /usage output is not JSON")),
    ])
    func usageFailuresAreClassified(usage: ProcessResult, expected: FetchError) async throws {
        await #expect(throws: expected) { try await self.fetch(agy(usage: usage)) }
    }

    // MARK: Parsing

    @Test func snakeCaseReportBecomesOneWindowPerPoolAndLimit() async throws {
        let snapshot = try await fetch(agy(usage: output(fixtureText("Antigravity/usage-snake.json"))))
        #expect(summary(snapshot.windows) == [
            "gemini:session | Gemini · 5-hour | 38.0 | 300 | 2026-10-10T22:30:00Z",
            "gemini:weekly | Gemini · Week | 10.0 | 10080 | 2026-10-12T00:00:00Z",
            "claude-and-gpt:weekly | Claude and GPT · Week | 75.0 | 10080 | 2026-10-14T08:00:00Z",
        ])
        #expect(snapshot.accountID == "agy-test")
        #expect(snapshot.provider == .antigravity)
        #expect(snapshot.source == "agy CLI")
        #expect(snapshot.plan == nil)
        #expect(snapshot.notes.isEmpty)
        #expect(snapshot.fetchedAt == now)
    }

    @Test func camelCaseReportParsesTheSameFields() async throws {
        let snapshot = try await fetch(agy(usage: output(fixtureText("Antigravity/usage-camel.json"))))
        #expect(summary(snapshot.windows) == [
            "gemini:session | Gemini · 5-hour | 50.0 | 300 | 2026-10-10T22:30:00Z",
            "gemini:weekly | Gemini · Week | 20.0 | 10080 | 2026-10-12T00:00:00Z",
            "claude-and-gpt:session | Claude and GPT · 5-hour | 100.0 | 300 | 2026-10-11T00:00:00Z",
            "claude-and-gpt:weekly | Claude and GPT · Week | 60.0 | 10080 | -",
        ])
    }

    /// An idle pool's reset is now + its window, which moves every check; a pool at 0 % with a fixed reset has started.
    /// Buckets within each pool are sorted shortest-first (5-hour before Week), matching every other provider.
    @Test func agy1_5_15ReportMarksIdlePoolsNotStarted() async throws {
        let snapshot = try await fetch(agy(usage: output(fixtureText("Antigravity/usage-1.5.15.stdout.json"))))
        #expect(summary(snapshot.windows) == [
            "gemini:session | Gemini · 5-hour | 0.0 | 300 | 2026-10-11T00:20:00Z",
            "gemini:weekly | Gemini · Week | 18.0 | 10080 | 2026-10-13T19:20:00Z",
            "claude-and-gpt:session | Claude and GPT · 5-hour | 60.0 | 300 | 2026-10-10T21:20:00Z",
            "claude-and-gpt:weekly | Claude and GPT · Week | 0.0 | 10080 | 2026-10-17T19:20:00Z",
            "gemini-4-argon:weekly | Gemini 4 Argon · Week | 0.0 | 10080 | 2026-10-16T19:20:00Z",
        ])
        #expect(snapshot.windows.map(\.notStarted) == [true, false, false, true, false])
        #expect(snapshot.notes.isEmpty)
    }

    @Test func findsGroupsNestedInsideArraysPastABannerLine() async throws {
        let stdout = """
        Update available: run agy update
        {"meta":{"groups":"n/a"},"payload":{"reports":[{"kind":"quota","detail":{"groups":[{"name":"Gemini models","buckets":[{"window":"weekly","remaining_fraction":0.7,"reset_time":"2026-10-12T00:00:00Z"}]}]}}]}}
        """
        let snapshot = try await fetch(agy(usage: output(stdout)))
        #expect(summary(snapshot.windows) == ["gemini:weekly | Gemini · Week | 30.0 | 10080 | 2026-10-12T00:00:00Z"])
    }

    @Test func skipsDisabledBuckets() async throws {
        let stdout = #"{"groups":[{"name":"Gemini models","buckets":[{"window":"five_hour","remaining_fraction":0.1,"disabled":true},{"window":"weekly","remaining_fraction":0.5,"disabled":false}]}]}"#
        let snapshot = try await fetch(agy(usage: output(stdout)))
        #expect(snapshot.windows.map(\.id) == ["gemini:weekly"])
    }

    @Test func unknownWindowKeepsItsNameWithoutALength() async throws {
        let stdout = #"{"groups":[{"name":"Gemini models","buckets":[{"window":"Daily_Requests","remaining_fraction":0.75}]}]}"#
        let snapshot = try await fetch(agy(usage: output(stdout)))
        #expect(summary(snapshot.windows) == ["gemini:dailyrequests | Gemini · Daily_Requests | 25.0 | - | -"])
    }

    @Test(arguments: [
        ("seven_day", "weekly", 10_080), ("7_day", "weekly", 10_080), ("WEEKLY", "weekly", 10_080), ("7d", "weekly", 10_080),
        ("five_hours", "session", 300), ("5h", "session", 300), ("Session", "session", 300),
        ("Daily_Requests", "dailyrequests", nil),
    ])
    func classifiesWindowSpellings(raw: String, id: String, minutes: Int?) throws {
        let kind = try #require(AntigravityUsageFetcher.windowKind(raw))
        #expect(kind.id == id)
        #expect(kind.minutes == minutes)
    }

    @Test(arguments: [
        #"{"groups":[{"name":"Gemini models","buckets":[{"window":"weekly","remaining":0.4,"reset_time":"2026-10-12T00:00:00Z"}]}]}"#,
        #"{"groups":[{"name":"Gemini models","buckets":[{"limit":"weekly","remaining_fraction":0.4}]}]}"#,
        #"{"groups":[{"name":"Gemini models","buckets":[{"window":"weekly","remaining_fraction":62}]}]}"#,
        #"{"groups":[{"name":"Gemini models","buckets":[{"window":"weekly","remaining_fraction":-0.2}]}]}"#,
        #"{"groups":[{"name":"Gemini models","limits":[{"window":"weekly","remaining_fraction":0.4}]}]}"#,
    ])
    func unrecognizedBucketsAreAParseErrorNotAnEmptyAccount(stdout: String) async throws {
        let runner = agy(usage: output(stdout))
        await #expect(throws: FetchError.parse("agy /usage buckets not recognized")) { try await self.fetch(runner) }
    }

    @Test func oneUnrecognizedBucketBesideAGoodOneIsSkipped() async throws {
        let stdout = #"{"groups":[{"name":"Gemini models","buckets":[{"window":"weekly","remaining_fraction":0.5},{"window":"five_hour","remaining_percent":40}]}]}"#
        let snapshot = try await fetch(agy(usage: output(stdout)))
        #expect(snapshot.windows.map(\.id) == ["gemini:weekly"])
    }

    @Test(arguments: [
        #"{"command":{"data":{"groups":[]}}}"#,
        #"{"command":{"data":{"message":"Usage is not available for this account type"}}}"#,
        #"{"command":{"error":null,"data":{"message":"Usage is not available for this account type"}}}"#,
        #"{"command":{"data":{"groups":[{"name":"Gemini models","buckets":[{"window":"weekly","remaining_fraction":1,"disabled":true}]}]}}}"#,
        #"{"command":{"data":{"groups":[{"name":"Gemini models","buckets":[]}]}}}"#,
        #"{"response":"Usage is not available for this account type","num_turns":0,"usage":{"total_tokens":0},"command":{"name":"usage","data":{"message":"Usage is not available for this account type"}}}"#,
        #"{"response":"Usage is not available for this account type","command":{"data":{"message":"Usage is not available for this account type"}}}"#,
    ])
    func emptyReportShowsANoteInsteadOfWindows(stdout: String) async throws {
        let snapshot = try await fetch(agy(usage: output(stdout)))
        #expect(snapshot.windows.isEmpty)
        #expect(snapshot.notes == ["No usage limits reported for this account"])
        #expect(snapshot.source == "agy CLI")
    }

    /// "No limits" needs positive evidence, so a renamed field shows as a broken source instead of a blank account.
    @Test(arguments: [
        #"{"command":{"data":{"pools":[{"name":"Gemini models","buckets":[{"window":"weekly","remaining_fraction":0.5}]}]}}}"#,
        #"{"command":{"data":{}}}"#,
        #"{}"#,
        #"{"response":"Synthetic quota report","num_turns":0,"usage":{"total_tokens":0},"command":{"name":"usage","data":{}}}"#,
    ])
    func outputWithoutGroupsOrAReasonIsAParseError(stdout: String) async throws {
        let runner = agy(usage: output(stdout))
        await #expect(throws: FetchError.parse("agy /usage has no groups")) { try await self.fetch(runner) }
    }

    @Test(arguments: [
        #"{"type":"result","response":"Sure, here is a summary of your usage.","stats":{"tokens":812}}"#,
        #"{"response":"Here is your usage.","stats":{"models":{"gemini-3-pro":{"tokens":{"total":640}}}}}"#,
        #"{"response":"Here is your usage.","num_turns":1,"command":{"name":"usage"}}"#,
        #"{"response":"Here is your usage.","num_turns":0}"#,
        #"{"response":"Here is your usage.","num_turns":0,"stats":{"tokens":812},"command":{"name":"usage"}}"#,
        #"{"response":"Here is your usage.","num_turns":0,"usage":{"input_tokens":0,"total_tokens":120},"command":{"name":"usage"}}"#,
    ])
    func aModelReplySaysTheProbeSpentQuota(stdout: String) async throws {
        let runner = agy(usage: output(stdout))
        await #expect(throws: FetchError.unsupported(AntigravityUsageFetcher.modelTurnMessage)) { try await self.fetch(runner) }
    }

    /// agy wraps a local slash command's answer in the same envelope as a model reply (`response`, `num_turns`), so
    /// those keys alone must not latch the account and pause its checks.
    @Test func aLocalUsageAnswerWithoutGroupsIsNotAModelTurn() async throws {
        let local = agy(usage: output(try fixtureText("Antigravity/enterprise-no-quota.stdout.json")))
        let noQuota = try? await fetch(local)
        #expect(noQuota?.windows == [])
        #expect(noQuota?.notes == ["No usage limits reported for this account"])

        let renamed = agy(usage: output(try fixtureText("Antigravity/renamed-groups-envelope.stdout.json")))
        await #expect(throws: FetchError.parse("agy /usage has no groups")) { try await self.fetch(renamed) }

        let turn = agy(usage: output(try fixtureText("Antigravity/model-turn.stdout.json")))
        await #expect(throws: FetchError.unsupported(AntigravityUsageFetcher.modelTurnMessage)) { try await self.fetch(turn) }
    }

    // MARK: Helpers

    private func context(_ runner: FakeRunner, agyPath: String? = nil) throws -> FetchContext {
        let agy = home.appending(path: "bin/agy")
        try Data().write(to: agy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path)
        let now = self.now
        return FetchContext(
            process: runner, cli: CLILocator(home: home, overrides: ["agy": agyPath ?? agy.path], searchDirectories: []),
            paths: AppPaths(home: home), now: { now }
        )
    }

    private func fetch(_ runner: FakeRunner) async throws -> UsageSnapshot {
        try await AntigravityUsageFetcher().fetch(account, context: context(runner))
    }

    private func summary(_ windows: [UsageWindow]) -> [String] {
        let iso = ISO8601DateFormatter()
        return windows.map { w in
            let minutes = w.windowMinutes.map(String.init) ?? "-"
            let reset = w.resetsAt.map(iso.string(from:)) ?? "-"
            return "\(w.id) | \(w.label) | \(String(format: "%.1f", w.usedPercent)) | \(minutes) | \(reset)"
        }
    }
}

/// Answers `--version` with `version` and anything else with `usage`.
private func agy(version: ProcessResult = output("agy 1.1.11"), usage: ProcessResult) -> FakeRunner {
    FakeRunner { $0.arguments == ["--version"] ? version : usage }
}
