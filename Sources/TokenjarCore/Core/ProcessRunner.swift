import Foundation

public struct ProcessResult: Sendable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool

    public init(exitCode: Int32, stdout: Data, stderr: Data, timedOut: Bool) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

public protocol ProcessRunning: Sendable {
    /// Runs to completion. stdin is closed after `stdin` is written (or immediately when nil).
    /// Output beyond `outputLimit` bytes per stream is discarded. On timeout the process is terminated.
    /// Output that arrives more than a few seconds after the process exits, from a child it left running, is discarded.
    func run(
        _ executable: URL, arguments: [String], environment: [String: String],
        currentDirectory: URL?, stdin: Data?, timeout: TimeInterval, outputLimit: Int
    ) async throws -> ProcessResult
}

public struct FoundationProcessRunner: ProcessRunning {
    /// How long output may still arrive after the process exits. Exit waits for the pipe to drain to its last 64 KB,
    /// so this only has to cover delivering that.
    static let drainGrace: TimeInterval = 5

    public init() {}

    public func run(
        _ executable: URL, arguments: [String], environment: [String: String],
        currentDirectory: URL?, stdin: Data?, timeout: TimeInterval, outputLimit: Int
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }

        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = inPipe

        // Output is read only on the readability handlers, each until its own EOF or `drainGrace` after exit. A second
        // read from this thread after exit could land before a handler's last chunk and reorder stdout.
        let out = LimitedBuffer(limit: outputLimit), err = LimitedBuffer(limit: outputLimit)
        let drained = DispatchGroup(), exited = DispatchGroup()
        Self.collect(outPipe.fileHandleForReading, into: out, until: drained)
        Self.collect(errPipe.fileHandleForReading, into: err, until: drained)
        // Not waitUntilExit on a GCD thread: it has been seen to miss the exit and never return.
        exited.enter()
        process.terminationHandler = { _ in exited.leave() }

        do {
            try process.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            // Balanced so the groups are never released while entered, which some libdispatch versions trap on.
            if out.finish() { drained.leave() }
            if err.finish() { drained.leave() }
            exited.leave()
            throw error
        }
        // A CLI that exits before reading stdin would otherwise raise SIGPIPE and kill the whole menu bar app.
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        if let stdin { try? inPipe.fileHandleForWriting.write(contentsOf: stdin) }
        try? inPipe.fileHandleForWriting.close()

        let timedOut = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await exited.done()
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return true
            }
            let first = await group.next() ?? false
            if first, process.isRunning {
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
            group.cancelAll()
            return first
        }
        // terminationStatus raises while the process runs; after a timeout the SIGKILL backstop bounds this wait.
        await exited.done()
        // A child the CLI left running keeps the pipes open, maybe for good. It is not killed (it may be an update), and
        // its handlers keep reading and discarding: closing the pipe would kill it with SIGPIPE at its next write.
        if await !drained.done(within: Self.drainGrace) {
            for buffer in [out, err] where buffer.finish() { drained.leave() }
        }

        return ProcessResult(exitCode: process.terminationStatus, stdout: out.data, stderr: err.data, timedOut: timedOut)
    }

    private static func collect(_ handle: FileHandle, into buffer: LimitedBuffer, until drained: DispatchGroup) {
        drained.enter()
        // Captures `handle` on purpose: the handler then keeps it open until EOF, past `run`'s return.
        handle.readabilityHandler = { _ in
            let chunk = handle.availableData
            guard chunk.isEmpty else { return buffer.append(chunk) }
            // At EOF the handler fires again and again until removed, which also releases the handle.
            handle.readabilityHandler = nil
            if buffer.finish() { drained.leave() }
        }
    }
}

private extension DispatchGroup {
    func done() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in notify(queue: .global()) { c.resume() } }
    }

    /// False when the group is still entered after `limit`.
    func done(within limit: TimeInterval) async -> Bool {
        let timeout = DispatchTime.now() + limit
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global().async { c.resume(returning: self.wait(timeout: timeout) == .success) }
        }
    }
}

final class LimitedBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    private var finished = false
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        let room = limit - storage.count
        if room > 0 { storage.append(chunk.prefix(room)) }
    }

    /// True only the first time, so an EOF delivered twice cannot leave a DispatchGroup twice.
    func finish() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }

    var data: Data {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}
