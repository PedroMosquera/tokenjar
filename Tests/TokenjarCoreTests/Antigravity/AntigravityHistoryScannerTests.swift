import Foundation
import Testing
@testable import TokenjarCore

/// Line shapes recorded from Antigravity CLI transcripts, with prompt, thinking and tool text replaced.
final class AntigravityHistoryScannerTests {
    let temp = TemporaryDirectory()
    var home: URL { temp.url }
    let account = AccountConfig(id: "antigravity", provider: .antigravity, label: "Google")
    let conversation = ".gemini/antigravity-cli/brain/00000000-0000-0000-0000-000000000001"

    static let transcript = [
        #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-23T19:01:52Z","content":"PLANNER_RESPONSE placeholder prompt"}"#,
        #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T19:01:55Z","model":"gemini-4-neon-high","input_tokens":9427,"cache_read_tokens":0,"output_tokens":357,"thinking":"placeholder"}"#,
        #"{"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-11-23T19:01:58Z","content":"tool output"}"#,
        #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"RUNNING","created_at":"2026-11-23T19:02:00Z","model":"gemini-4-neon-high","input_tokens":100,"cache_read_tokens":0,"output_tokens":10}"#,
        #"{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T19:02:05Z","model":"gemini-4-neon-high","input_tokens":2575,"cache_read_tokens":7370,"output_tokens":386,"thinking_tokens":120}"#,
    ].joined(separator: "\n") + "\n"

    private func writeTranscript(_ contents: String = AntigravityHistoryScannerTests.transcript, conversation: String? = nil) throws -> URL {
        let dir = conversation ?? self.conversation
        return try temp.write(contents, to: "\(dir)/.system_generated/logs/transcript.jsonl")
    }

    private func scan(_ checkpoints: ScanCheckpoints = [:]) throws -> ScanResult {
        try AntigravityHistoryScanner().scan(account, checkpoints: checkpoints, paths: AppPaths(home: home))
    }

    @Test func eachCompletedPlannerResponseIsOneEvent() throws {
        _ = try writeTranscript()
        let events = try scan().events.sorted { $0.timestamp < $1.timestamp }

        #expect(events.count == 2)
        let first = try #require(events.first)
        #expect(first.harness == .antigravity)
        #expect(first.model == "gemini-4-neon-high")
        #expect(first.project == nil)
        #expect(first.inputTokens == 9427)
        #expect(first.cacheReadTokens == 0)
        #expect(first.outputTokens == 357)
        #expect(first.reasoningTokens == 0)
        #expect(first.timestamp == DateParsing.iso8601("2026-11-23T19:01:55Z"))

        let second = try #require(events.last)
        #expect(second.inputTokens == 2575)
        #expect(second.cacheReadTokens == 7370)
        #expect(second.outputTokens == 386)
        #expect(second.reasoningTokens == 120)
        #expect(first.dedupeKey != second.dedupeKey)
    }

    @Test func aRescanFromTheCheckpointReadsOnlyAppendedLines() throws {
        let file = try writeTranscript()
        let first = try scan()
        #expect(try scan(first.checkpoints).events.isEmpty)

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((#"{"step_index":5,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T19:03:00Z","model":"gemini-4-argon","input_tokens":500,"cache_read_tokens":1000,"output_tokens":90}"# + "\n").utf8))
        try handle.close()

        let next = try scan(first.checkpoints)
        #expect(next.events.map(\.model) == ["gemini-4-argon"])
        #expect(next.events.map(\.inputTokens) == [500])
        #expect(next.events.map(\.cacheReadTokens) == [1000])
    }

    @Test func aLineWithoutATrailingNewlineWaitsForTheNextScan() throws {
        _ = try writeTranscript(#"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T19:01:55Z","model":"gemini-4-neon-high","input_tokens":100,"output_tokens":20}"#)
        #expect(try scan().events.isEmpty)
    }

    /// Same path, new inode: an offset into the old file would skip lines of the new one.
    @Test func aReplacedTranscriptIsReadFromTheStart() throws {
        let file = try writeTranscript()
        let first = try scan()
        try FileManager.default.moveItem(at: file, to: home.appending(path: "old.jsonl"))
        _ = try writeTranscript(Self.transcript + Self.transcript)
        #expect(try scan(first.checkpoints).events.count == 4)
    }

    @Test func aTranscriptCutShortInPlaceIsReadFromTheStart() throws {
        let file = try writeTranscript()
        let first = try scan()
        let lines = Self.transcript.split(separator: "\n")
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data((lines[1] + "\n").utf8))
        try handle.close()
        #expect(try scan(first.checkpoints).events.map(\.inputTokens) == [9427])
    }

    /// agy rewrites a transcript when it compacts the context; if that is the same file, it can end up past the old offset.
    @Test func aTranscriptRewrittenLongerInPlaceIsReadFromTheStart() throws {
        let file = try writeTranscript()
        let first = try scan()
        let rewritten = (1...8).map {
            #"{"step_index":\#($0),"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T20:00:0\#($0)Z","model":"gemini-4-neon-high","input_tokens":\#($0)000,"cache_read_tokens":0,"output_tokens":50}"#
        }.joined(separator: "\n") + "\n"
        #expect(rewritten.utf8.count > Self.transcript.utf8.count)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(rewritten.utf8))
        try handle.close()
        #expect(try scan(first.checkpoints).events.map(\.inputTokens) == (1...8).map { $0 * 1000 })
    }

    /// `/fork` copies the parent's lines into a new conversation folder.
    @Test func aForkDoesNotCountItsParentsResponsesAgain() throws {
        _ = try writeTranscript()
        let added = #"{"step_index":5,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T19:09:00Z","model":"gemini-4-neon-high","input_tokens":10,"cache_read_tokens":0,"output_tokens":1}"# + "\n"
        _ = try writeTranscript(Self.transcript + added, conversation: ".gemini/antigravity-cli/brain/00000000-0000-0000-0000-000000000002")
        let byKey = Dictionary(grouping: try scan().events, by: \.dedupeKey)
        #expect(byKey.count == 3)
        let counted: [Int] = byKey.values.compactMap { $0.first?.inputTokens }
        #expect(counted.sorted() == [10, 2575, 9427])
    }

    /// `/rewind` goes back to an earlier prompt, so a step number can come round again.
    @Test func twoResponsesAtTheSameStepAreBothCounted() throws {
        _ = try writeTranscript([
            #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T19:00:00Z","model":"gemini-4-neon-high","input_tokens":1000,"cache_read_tokens":0,"output_tokens":100}"#,
            #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T19:05:00Z","model":"gemini-4-neon-high","input_tokens":900,"cache_read_tokens":0,"output_tokens":300}"#,
        ].joined(separator: "\n") + "\n")
        #expect(Set(try scan().events.map(\.dedupeKey)).count == 2)
    }

    @Test func checkpointKeysAndSharedSourceKeyHoldNoPath() throws {
        _ = try writeTranscript()
        let keys = try scan().checkpoints.keys
        #expect(keys.count == 1)
        #expect(keys.allSatisfy { !$0.contains("/") && $0.count == 64 })
        let shared = try #require(AntigravityHistoryScanner().sharedSourceKey(for: account, paths: AppPaths(home: home)))
        #expect(!shared.contains("/") && shared.count == 64)
    }
}
