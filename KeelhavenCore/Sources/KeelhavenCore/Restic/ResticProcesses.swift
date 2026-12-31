import Foundation

/// The restic processes that are running, so that quitting can stop them
/// first.
///
/// A restic that outlives Keelhaven writes its next line into a pipe nobody
/// reads any more, dies of that (SIGPIPE) and leaves its lock in the
/// repository. Sent SIGINT instead, as the Stop button sends it, restic
/// removes its lock and exits.
public final class ResticProcesses: @unchecked Sendable {
    /// The one the app uses. A test makes its own: stopping is for good.
    public static let shared = ResticProcesses()

    private let lock = NSLock()
    private var running: [ObjectIdentifier: Process] = [:]
    private var isStopping = false

    public init() {}

    public var isAnyRunning: Bool {
        lock.withLock { !running.isEmpty }
    }

    /// Starts `process`. Throws `CancellationError` instead once
    /// `interruptAll` has been called.
    func run(_ process: Process) throws {
        let refused = lock.withLock { () -> Bool in
            if isStopping { return true }
            running[ObjectIdentifier(process)] = process
            return false
        }
        if refused { throw CancellationError() }
        do {
            try process.run()
        } catch {
            ended(process)
            throw error
        }
        // `interruptAll` may have come by between the two steps above and
        // found this one not started yet.
        if lock.withLock({ isStopping }) { interrupt(process) }
    }

    /// For the process's termination handler.
    func ended(_ process: Process) {
        lock.withLock { running[ObjectIdentifier(process)] = nil }
    }

    /// Sends SIGINT to every restic, and lets none start from now on. True
    /// when there was one to stop.
    @discardableResult
    public func interruptAll() -> Bool {
        let processes = lock.withLock { () -> [Process] in
            isStopping = true
            return Array(running.values)
        }
        processes.forEach(interrupt)
        return !processes.isEmpty
    }

    /// Returns once no restic is running, or after `limit`. restic finishes
    /// the uploads it has under way before it exits, which usually takes two
    /// seconds and on a slow connection can take longer than quitting should.
    public func waitUntilNoneRunning(atMost limit: Duration = .seconds(10)) async {
        let deadline = ContinuousClock.now + limit
        while isAnyRunning, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func interrupt(_ process: Process) {
        if process.isRunning { process.interrupt() }
    }
}
