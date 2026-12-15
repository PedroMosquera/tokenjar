import Foundation

enum AntigravityLocalData {
    static func brainDirectory(paths: AppPaths) -> URL {
        paths.home.appending(path: ".gemini/antigravity-cli/brain")
    }
}

/// Reads token counts from Antigravity CLI transcripts (`~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl`).
/// Each `PLANNER_RESPONSE` line is one model response with uncached input, cache read and output counts. Prompt, reply,
/// thinking and tool-call fields are never decoded.
public struct AntigravityHistoryScanner: HistoryScanner {
    public let name = "antigravity-transcripts"

    public init() {}

    public func scan(_ account: AccountConfig, checkpoints: ScanCheckpoints, paths: AppPaths) throws -> ScanResult {
        var events: [UsageEvent] = []
        var next: ScanCheckpoints = [:]
        for conversation in Self.conversationDirectories(in: AntigravityLocalData.brainDirectory(paths: paths)) {
            let file = conversation.appending(path: ".system_generated/logs/transcript.jsonl")
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            let key = sha256Hex(file.path)
            let conversationID = conversation.lastPathComponent
            autoreleasepool {
                do {
                    let (fileEvents, checkpoint) = try Self.scanFile(
                        file, from: checkpoints[key].flatMap(Checkpoint.init), accountID: account.id, conversationID: conversationID
                    )
                    events += fileEvents
                    next[key] = checkpoint.encoded
                } catch {
                    if let previous = checkpoints[key] { next[key] = previous }
                }
            }
        }
        return ScanResult(events: events, checkpoints: next)
    }

    public func sharedSourceKey(for account: AccountConfig, paths: AppPaths) -> String? {
        sha256Hex(AntigravityLocalData.brainDirectory(paths: paths).standardizedFileURL.path)
    }

    static func conversationDirectories(in brain: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: brain, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return entries.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.path < $1.path }
    }

    /// The byte offset after the last complete line. A changed inode or a file shorter than `offset` starts over.
    struct Checkpoint: Codable, Equatable {
        var inode: UInt64
        var offset: Int
    }

    /// Only step index, type, status, timestamp, model and token counts. Content, thinking and tool calls are never decoded.
    private struct TranscriptLine: Decodable {
        var stepIndex: Int?
        var type: String?
        var status: String?
        var createdAt: String?
        var model: String?
        var inputTokens: Int?
        var cacheReadTokens: Int?
        var outputTokens: Int?
        var thinkingTokens: Int?

        enum CodingKeys: String, CodingKey {
            case stepIndex = "step_index"
            case type, status, model
            case createdAt = "created_at"
            case inputTokens = "input_tokens"
            case cacheReadTokens = "cache_read_tokens"
            case outputTokens = "output_tokens"
            case thinkingTokens = "thinking_tokens"
        }
    }

    private static let marker = Data(#""PLANNER_RESPONSE""#.utf8)

    static func scanFile(
        _ url: URL, from checkpoint: Checkpoint?, accountID: String, conversationID: String
    ) throws -> ([UsageEvent], Checkpoint) {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0

        var start = 0
        if let checkpoint, checkpoint.inode == inode, checkpoint.offset <= size {
            if checkpoint.offset == size { return ([], checkpoint) }
            start = checkpoint.offset
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(start))
        let tail = try handle.readToEnd() ?? Data()

        let decoder = JSONDecoder()
        var events: [UsageEvent] = []
        var end = start
        for range in CodexRollouts.lineRanges(in: tail) {
            end = start + range.upperBound + 1
            let line = tail[range]
            guard CodexRollouts.contains(line, marker),
                  let decoded = try? decoder.decode(TranscriptLine.self, from: line),
                  decoded.type == "PLANNER_RESPONSE",
                  decoded.status == nil || decoded.status == "DONE",
                  let stepIndex = decoded.stepIndex,
                  let model = decoded.model, !model.isEmpty,
                  let timestamp = decoded.createdAt.flatMap(ClaudeHistoryScanner.timestamp) else { continue }
            let input = max(0, decoded.inputTokens ?? 0)
            let cacheRead = max(0, decoded.cacheReadTokens ?? 0)
            let output = max(0, decoded.outputTokens ?? 0)
            let reasoning = max(0, decoded.thinkingTokens ?? 0)
            guard input + cacheRead + output > 0 else { continue }
            events.append(UsageEvent(
                dedupeKey: "antigravity:\(conversationID):\(stepIndex)", timestamp: timestamp, accountID: accountID,
                harness: .antigravity, model: model, project: nil,
                inputTokens: input, outputTokens: output, cacheReadTokens: cacheRead, reasoningTokens: reasoning
            ))
        }
        return (events, Checkpoint(inode: inode, offset: end))
    }
}

extension AntigravityHistoryScanner.Checkpoint {
    init?(_ encoded: String) {
        guard let decoded = try? JSONDecoder().decode(Self.self, from: Data(encoded.utf8)), decoded.offset >= 0 else { return nil }
        self = decoded
    }

    var encoded: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
