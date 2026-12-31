import Foundation
import os

/// Executes restic as a child process.
///
/// One-shot commands (`init`, `snapshots`, `stats`) collect stdout and decode
/// it in one go via `run(_:destination:credentials:decoding:)`. Backups stream
/// their JSON-lines progress through `backupStream(...)`.
public actor ResticRunner {
    public let binaryURL: URL
    /// Where every process this runner starts is listed while it runs.
    private let processes: ResticProcesses

    public init(binaryURL: URL, processes: ResticProcesses = .shared) {
        self.binaryURL = binaryURL
        self.processes = processes
    }

    // MARK: - One-shot commands

    public func run<Output: Decodable>(
        _ command: ResticCommand,
        destination: Destination,
        credentials: RepoCredentials,
        decoding type: Output.Type
    ) async throws -> Output {
        let result = try await execute(command, destination: destination, credentials: credentials)
        guard result.exitCode == 0 else {
            throw ResticError.classify(exitCode: result.exitCode, stderr: result.stderrText)
        }
        do {
            return try ResticJSON.decoder.decode(type, from: result.stdout)
        } catch {
            throw ResticError.outputDecodingFailed(message: String(describing: error))
        }
    }

    /// Like `run`, for commands whose output we don't need (e.g. `check`).
    public func runIgnoringOutput(
        _ command: ResticCommand,
        destination: Destination,
        credentials: RepoCredentials
    ) async throws {
        let result = try await execute(command, destination: destination, credentials: credentials)
        guard result.exitCode == 0 else {
            throw ResticError.classify(exitCode: result.exitCode, stderr: result.stderrText)
        }
    }

    /// Checks the repository and reads back a sample of its data, or the
    /// packs an earlier check found damaged, until one of them still is.
    public func check(
        damagedPacks: Set<UInt8>,
        destination: Destination,
        credentials: RepoCredentials
    ) async throws {
        let parts = damagedPacks.isEmpty
            ? [destination.checkSample]
            : damagedPacks.sorted().map(CheckData.packs(firstByte:))
        try await pastStaleLocks(destination: destination, credentials: credentials) {
            for part in parts {
                try await runIgnoringOutput(.check(data: part), destination: destination, credentials: credentials)
            }
        }
    }

    /// Runs `work`, and once more if a repository lock stopped it and every
    /// lock there has been abandoned.
    ///
    /// A check and a retention pass need the repository to themselves, so
    /// one lock left behind stops them every time, while backups go on
    /// working around it. A restic that was killed leaves one: Keelhaven
    /// crashed or was force quit, or the power went. In between the two
    /// attempts `restic unlock` removes it.
    ///
    /// Not any lock, though. `unlock` removes the locks restic calls stale,
    /// and it has two rules for that. One holds on every machine: nobody
    /// renewed the lock for thirty minutes. The other is a guess: the lock
    /// names this machine's hostname and no process here has its id. Two
    /// Macs can share a hostname, and then that describes a backup under way
    /// on the other one, whose lock `unlock` would remove just before a
    /// prune. Checked with restic 0.19.1. So `unlock` runs only when the
    /// first rule covers every lock in the repository, and a lock younger
    /// than that waits for its thirty minutes, also when it is our own.
    ///
    /// A lock that turns up between reading the locks and `unlock` is not
    /// protected by this: restic offers no way to remove one lock by its id.
    private func pastStaleLocks(
        destination: Destination,
        credentials: RepoCredentials,
        _ work: () async throws -> Void
    ) async throws {
        do {
            try await work()
        } catch let locked as ResticError where locked.isRepositoryLocked {
            // Whatever goes wrong from here on, the lock is what stopped this.
            guard let found = try? await locks(destination: destination, credentials: credentials),
                  !found.isEmpty,
                  found.allSatisfy({ $0.isAbandoned(at: Date()) }),
                  (try? await runIgnoringOutput(.unlock, destination: destination, credentials: credentials)) != nil
            else { throw locked }
            try await work()
        }
    }

    /// The locks now in the repository.
    func locks(destination: Destination, credentials: RepoCredentials) async throws -> [ResticLock] {
        let listing = try await execute(.listLocks, destination: destination, credentials: credentials)
        guard listing.exitCode == 0 else {
            throw ResticError.classify(exitCode: listing.exitCode, stderr: listing.stderrText)
        }
        var locks: [ResticLock] = []
        for id in ResticLock.ids(inListing: listing.stdout) {
            let lock = try await run(.catLock(id: id), destination: destination, credentials: credentials, decoding: ResticLock.self)
            locks.append(lock)
        }
        return locks
    }

    /// One retention pass over the snapshots plan `planID` made, sparing
    /// `mustKeep` whatever the policy says about it.
    public func applyRetention(
        planID: UUID,
        retention: RetentionPolicy,
        performance: PerformanceOptions,
        mustKeep: String?,
        destination: Destination,
        credentials: RepoCredentials
    ) async throws {
        try await pastStaleLocks(destination: destination, credentials: credentials) {
            guard let mustKeep else {
                try await runIgnoringOutput(
                    .forget(planID: planID, retention: retention, performance: performance),
                    destination: destination,
                    credentials: credentials
                )
                return
            }
            let groups = try await run(
                .forgetPreview(planID: planID, retention: retention),
                destination: destination,
                credentials: credentials,
                decoding: [ResticForgetGroup].self
            )
            let ids = groups.flatMap { $0.remove ?? [] }.map(\.id).filter { $0 != mustKeep }
            guard !ids.isEmpty else { return }
            try await runIgnoringOutput(
                .forgetSnapshots(ids: ids, performance: performance),
                destination: destination,
                credentials: credentials
            )
        }
    }

    // MARK: - Streaming commands

    /// Runs `restic backup` and yields decoded progress events as they arrive.
    /// The stream finishes after the summary event on success, or throws a
    /// `ResticError` on failure. Cancelling the consuming task sends SIGINT to
    /// restic, which exits and unlocks the repository cleanly.
    ///
    /// A cancelled stream ends the way consumer cancellation always ends an
    /// `AsyncThrowingStream`: iteration simply stops — no summary, nothing
    /// thrown. A consumer that must not mistake a stop for a finished run
    /// checks `Task.isCancelled` after its loop.
    public nonisolated func backupStream(
        _ command: ResticCommand,
        destination: Destination,
        credentials: RepoCredentials
    ) -> AsyncThrowingStream<BackupProgressEvent, Error> {
        eventStream(
            command,
            destination: destination,
            credentials: credentials,
            decodeLine: ResticJSON.decodeProgressEvent(fromLine:)
        )
    }

    /// Runs `restic restore` with the same lifecycle as `backupStream`.
    public nonisolated func restoreStream(
        _ command: ResticCommand,
        destination: Destination,
        credentials: RepoCredentials
    ) -> AsyncThrowingStream<RestoreProgressEvent, Error> {
        restoreStream(command, destination: destination, credentials: credentials, exit: nil)
    }

    /// The same, with `exit` signalled once restic is gone.
    nonisolated func restoreStream(
        _ command: ResticCommand,
        destination: Destination,
        credentials: RepoCredentials,
        exit: ProcessExit?
    ) -> AsyncThrowingStream<RestoreProgressEvent, Error> {
        eventStream(
            command,
            destination: destination,
            credentials: credentials,
            exit: exit,
            decodeLine: ResticJSON.decodeRestoreEvent(fromLine:)
        )
    }

    /// Runs `restic ls`, yielding the snapshot header and then one node per
    /// entry, with the same lifecycle as the other streams.
    ///
    /// A stream rather than a collected array because this is the slowest thing
    /// the app asks restic to do on a remote repository — measured at ~5.6 s
    /// for 60 000 files over SFTP at 60 ms RTT (`Scripts/bench-remote-ls.sh`) —
    /// so the window needs to show that it is working and let the user out.
    /// Cancelling sends SIGINT through the same path a cancelled backup uses.
    public nonisolated func listStream(
        _ command: ResticCommand,
        destination: Destination,
        credentials: RepoCredentials
    ) -> AsyncThrowingStream<ResticLsEvent, Error> {
        eventStream(
            command,
            destination: destination,
            credentials: credentials,
            decodeLine: ResticJSON.decodeLsEvent(fromLine:)
        )
    }

    /// Runs `restic diff`, yielding one change per differing path, with the
    /// same lifecycle as the other streams. Streamed because between two
    /// snapshots far apart that can be hundreds of thousands of lines.
    public nonisolated func diffStream(
        _ command: ResticCommand,
        destination: Destination,
        credentials: RepoCredentials
    ) -> AsyncThrowingStream<ResticDiffChange, Error> {
        eventStream(
            command,
            destination: destination,
            credentials: credentials,
            decodeLine: ResticJSON.decodeDiffChange(fromLine:)
        )
    }

    /// Shared subprocess JSON-lines pipeline behind both streams.
    private nonisolated func eventStream<Event: Sendable>(
        _ command: ResticCommand,
        destination: Destination,
        credentials: RepoCredentials,
        exit: ProcessExit? = nil,
        decodeLine: @escaping @Sendable (String) -> Event?
    ) -> AsyncThrowingStream<Event, Error> {
        let binaryURL = self.binaryURL
        let processes = self.processes
        return AsyncThrowingStream { continuation in
            let process = Process()
            process.executableURL = binaryURL
            process.arguments = destination.resticOptions + command.arguments
            process.environment = credentials.environment(for: destination)
            process.standardInput = FileHandle.nullDevice

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            // Install the termination bridge before launching so an early exit
            // can never be missed.
            let exitCodes = Self.exitCodeStream(for: process, in: processes, exit: exit)

            let worker = Task {
                do {
                    try processes.run(process)
                } catch {
                    exit?.signal()
                    // Not started because Keelhaven is quitting, or not there.
                    continuation.finish(throwing: error is CancellationError ? error : ResticError.binaryNotFound as Error)
                    return
                }

                // Both pipes are drained while the process runs, each on its
                // own thread — see `PipeReader` for what happens otherwise.
                async let stderrData = PipeReader.collect(stderrPipe.fileHandleForReading)

                for await line in PipeReader.lines(of: stdoutPipe.fileHandleForReading) {
                    if let event = decodeLine(line) {
                        continuation.yield(event)
                    }
                }

                var exitCode: Int32 = -1
                for await code in exitCodes {
                    exitCode = code
                }

                if exitCode == 0 {
                    continuation.finish()
                } else {
                    let stderrText = String(decoding: await stderrData, as: UTF8.self)
                    continuation.finish(throwing: ResticError.classify(exitCode: exitCode, stderr: stderrText))
                }
            }

            continuation.onTermination = { termination in
                guard case .cancelled = termination else { return }
                if process.isRunning {
                    process.interrupt() // SIGINT: restic unlocks and exits
                }
                worker.cancel()
            }
        }
    }

    // MARK: - Process plumbing

    private struct ExecutionResult {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data

        var stderrText: String {
            String(decoding: stderr, as: UTF8.self)
        }
    }

    private func execute(
        _ command: ResticCommand,
        destination: Destination,
        credentials: RepoCredentials
    ) async throws -> ExecutionResult {
        let process = Process()
        process.executableURL = binaryURL
        process.arguments = destination.resticOptions + command.arguments
        process.environment = credentials.environment(for: destination)
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let exitCodes = Self.exitCodeStream(for: process, in: processes)

        do {
            try processes.run(process)
        } catch let quitting as CancellationError {
            throw quitting
        } catch {
            throw ResticError.binaryNotFound
        }

        // Read both pipes concurrently with the running process so a large
        // output can never fill the pipe buffer and deadlock the child. That
        // only holds if the two reads do not queue behind one another, which
        // is what `PipeReader` is for.
        async let stdoutData = PipeReader.collect(stdoutPipe.fileHandleForReading)
        async let stderrData = PipeReader.collect(stderrPipe.fileHandleForReading)

        var exitCode: Int32 = -1
        for await code in exitCodes {
            exitCode = code
        }

        return ExecutionResult(exitCode: exitCode, stdout: await stdoutData, stderr: await stderrData)
    }

    /// Bridges `Process`'s termination handler into an `AsyncStream` so the
    /// exit status can be awaited alongside output collection. Must be
    /// installed before `run()` so an early exit is never missed.
    private static func exitCodeStream(
        for process: Process,
        in processes: ResticProcesses,
        exit: ProcessExit? = nil
    ) -> AsyncStream<Int32> {
        AsyncStream { continuation in
            process.terminationHandler = { finished in
                processes.ended(finished)
                exit?.signal()
                continuation.yield(finished.terminationStatus)
                continuation.finish()
            }
        }
    }
}

/// Says when a restic process is gone.
///
/// A cancelled stream ends at once, but restic, sent SIGINT, goes on to finish
/// the file it is writing. Anyone about to move what restic writes into waits
/// for this first: restic opens its files by path, so a folder renamed under
/// it would come back at the old name.
final class ProcessExit: Sendable {
    private struct State {
        var exited = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func signal() {
        let waiting = state.withLock { state in
            state.exited = true
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting {
            continuation.resume()
        }
    }

    /// Returns once the process is gone, or after `limit` whatever happens.
    /// Works in a cancelled task too, which is where it is needed: a stop
    /// is what leaves restic running after its stream has ended.
    func wait(atMost limit: Duration = .seconds(10)) async {
        // Not `Task.sleep` in this task: a cancelled task does not sleep.
        let timer = Task.detached { [self] in
            try? await Task.sleep(for: limit)
            signal()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { state in
                if state.exited { return true }
                state.waiting.append(continuation)
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
        timer.cancel()
    }
}
