import Foundation

enum AntigravityLocalData {
    static func brainDirectory(paths: AppPaths) -> URL {
        paths.home.appending(path: ".gemini/antigravity-cli/brain")
    }
}

/// Reads token counts from Antigravity CLI transcripts. Each `PLANNER_RESPONSE` line is one model response with uncached
/// input, cache read and output counts.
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
            autoreleasepool {
                do {
                    let (fileEvents, checkpoint) = try Self.scanFile(
                        file, from: checkpoints[key].flatMap(Checkpoint.init), accountID: account.id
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

    /// The byte offset after the last complete line, and a digest of the bytes just before it. agy rewrites a transcript
    /// when it compacts the context, perhaps in the same file, so a digest that no longer matches starts over.
    struct Checkpoint: Codable, Equatable {
        var inode: UInt64
        var offset: Int
        var tail: String
    }

    /// Only type, status, timestamp, model and token counts. Content, thinking and tool calls are never decoded.
    private struct TranscriptLine: Decodable {
        var type: String?
        var status: String?
        var createdAt: String?
        var model: String?
        var inputTokens: Int?
        var cacheReadTokens: Int?
        var outputTokens: Int?
        var thinkingTokens: Int?

        enum CodingKeys: String, CodingKey {
            case type, status, model
            case createdAt = "created_at"
            case inputTokens = "input_tokens"
            case cacheReadTokens = "cache_read_tokens"
            case outputTokens = "output_tokens"
            case thinkingTokens = "thinking_tokens"
        }
    }

    private static let marker = Data(#""PLANNER_RESPONSE""#.utf8)

    private static func tailDigest(_ handle: FileHandle, before offset: Int) throws -> String {
        let length = min(offset, 256)
        try handle.seek(toOffset: UInt64(offset - length))
        return sha256Hex(String(decoding: try handle.read(upToCount: length) ?? Data(), as: UTF8.self))
    }

    /// `/fork` copies a conversation's lines into a new folder and `/rewind` goes back to an earlier step, so the dedupe
    /// key is the response's time and counts, never its folder or step number.
    static func scanFile(_ url: URL, from checkpoint: Checkpoint?, accountID: String) throws -> ([UsageEvent], Checkpoint) {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0

        let resumable = checkpoint.flatMap { $0.inode == inode && $0.offset <= size ? $0 : nil }
        if let resumable, resumable.offset == size { return ([], resumable) }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var start = 0
        if let resumable, try tailDigest(handle, before: resumable.offset) == resumable.tail { start = resumable.offset }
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
                  let model = decoded.model, !model.isEmpty,
                  let timestamp = decoded.createdAt.flatMap(ClaudeHistoryScanner.timestamp) else { continue }
            let input = max(0, decoded.inputTokens ?? 0)
            let cacheRead = max(0, decoded.cacheReadTokens ?? 0)
            let output = max(0, decoded.outputTokens ?? 0)
            let reasoning = max(0, decoded.thinkingTokens ?? 0)
            guard input + cacheRead + output > 0 else { continue }
            events.append(UsageEvent(
                dedupeKey: "antigravity:\(Int64(timestamp.timeIntervalSince1970 * 1000)):\(model):\(input):\(cacheRead):\(output)",
                timestamp: timestamp, accountID: accountID,
                harness: .antigravity, model: model, project: nil,
                inputTokens: input, outputTokens: output, cacheReadTokens: cacheRead, reasoningTokens: reasoning
            ))
        }
        return (events, Checkpoint(inode: inode, offset: end, tail: try tailDigest(handle, before: end)))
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
