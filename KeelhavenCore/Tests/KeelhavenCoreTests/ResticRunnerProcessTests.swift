import XCTest
@testable import KeelhavenCore

/// Exercises `ResticRunner`'s process plumbing and failure paths with small
/// fake executables instead of restic, so they run everywhere deterministically
/// (the happy paths against the real binary live in
/// `ResticRunnerIntegrationTests`).
final class ResticRunnerProcessTests: FakeResticTestCase {
    private let destination = Destination.local(path: "/tmp/unused-repo")
    private let credentials = RepoCredentials(repositoryPassword: "pw", s3SecretAccessKey: nil)

    // MARK: - One-shot commands

    func testRunThrowsOutputDecodingFailedOnGarbageStdout() async throws {
        let binary = try fakeBinary(script: "echo 'not json'; exit 0")
        let runner = ResticRunner(binaryURL: binary)
        do {
            _ = try await runner.run(
                .snapshots, destination: destination, credentials: credentials,
                decoding: [ResticSnapshot].self
            )
            XCTFail("Expected outputDecodingFailed")
        } catch let error as ResticError {
            guard case .outputDecodingFailed = error else {
                return XCTFail("Expected outputDecodingFailed, got \(error)")
            }
        }
    }

    func testRunIgnoringOutputSucceedsOnExitZero() async throws {
        let binary = try fakeBinary(script: "exit 0")
        let runner = ResticRunner(binaryURL: binary)
        try await runner.runIgnoringOutput(
            .check(data: destination.checkSample), destination: destination, credentials: credentials
        )
    }

    func testRunIgnoringOutputClassifiesNonZeroExit() async throws {
        let binary = try fakeBinary(script: "echo 'Fatal: boom' >&2; exit 1")
        let runner = ResticRunner(binaryURL: binary)
        do {
            try await runner.runIgnoringOutput(
                .check(data: destination.checkSample), destination: destination, credentials: credentials
            )
            XCTFail("Expected commandFailed")
        } catch let error as ResticError {
            XCTAssertEqual(error, .commandFailed(exitCode: 1, message: "boom"))
        }
    }

    func testRunThrowsBinaryNotFoundForMissingExecutable() async {
        let runner = ResticRunner(
            binaryURL: workDirectory.appendingPathComponent("does-not-exist")
        )
        do {
            _ = try await runner.run(
                .snapshots, destination: destination, credentials: credentials,
                decoding: [ResticSnapshot].self
            )
            XCTFail("Expected binaryNotFound")
        } catch let error as ResticError {
            XCTAssertEqual(error, .binaryNotFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - A lock in the repository

    private var commandLog: URL { workDirectory.appendingPathComponent("commands") }
    private var lockCleared: URL { workDirectory.appendingPathComponent("lock-cleared") }
    private var lockListing: URL { workDirectory.appendingPathComponent("locks") }

    private var commandsRun: [String] {
        ((try? String(contentsOf: commandLog, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// Stands in for restic at a repository with a lock in it: `check` and
    /// `forget` exit with code 11 until `unlock` has cleared the lock. `list`
    /// and `cat` answer with what `leaveLocks` put there. What `unlock` does
    /// is up to the test.
    private func binaryAtALockedRepository(unlock: String) throws -> URL {
        try fakeBinary(script: """
        echo "$1" >> "\(commandLog.path)"
        case "$1" in
        list)
            exec /bin/cat "\(lockListing.path)"
            ;;
        cat)
            exec /bin/cat "\(workDirectory.path)/$3.json"
            ;;
        unlock)
            \(unlock)
            ;;
        *)
            [ -f "\(lockCleared.path)" ] && exit 0
            echo '{"message_type":"exit_error","code":11,"message":"Fatal: unable to create lock in backend: repository is already locked"}' >&2
            exit 11
            ;;
        esac
        """)
    }

    /// Puts one lock in the stand-in repository for each age, last renewed
    /// that many seconds ago.
    private func leaveLocks(renewedSecondsAgo ages: [TimeInterval]) throws {
        let ids = ages.indices.map { "lock\($0)" }
        try (ids.joined(separator: "\n") + "\n").write(to: lockListing, atomically: true, encoding: .utf8)
        for (id, age) in zip(ids, ages) {
            let time = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-age))
            try #"{"time":"\#(time)","exclusive":false,"hostname":"this-mac","username":"me","pid":4242}"#
                .write(to: workDirectory.appendingPathComponent("\(id).json"), atomically: true, encoding: .utf8)
        }
    }

    /// What restic's `unlock` does with a lock it calls stale: removes it.
    private var unlockClearsTheLock: String { ": > \"\(lockCleared.path)\"" }
    /// A lock `unlock` does not call stale: it stays.
    private let unlockLeavesTheLock = ":"

    private let anHour: TimeInterval = 3600
    private let aMinute: TimeInterval = 60

    private func assertCheckIsStoppedByTheLock(
        _ runner: ResticRunner, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await runner.check(damagedPacks: [], destination: destination, credentials: credentials)
            XCTFail("Expected repositoryLocked", file: file, line: line)
        } catch let error as ResticError {
            XCTAssertTrue(error.isRepositoryLocked, "\(error)", file: file, line: line)
        } catch {
            XCTFail("Unexpected error: \(error)", file: file, line: line)
        }
    }

    func testCheckClearsALockNobodyRenewsAndTriesAgain() async throws {
        try leaveLocks(renewedSecondsAgo: [anHour])
        let runner = ResticRunner(binaryURL: try binaryAtALockedRepository(unlock: unlockClearsTheLock))
        try await runner.check(damagedPacks: [], destination: destination, credentials: credentials)
        XCTAssertEqual(commandsRun, ["check", "list", "cat", "unlock", "check"])
    }

    func testRetentionClearsALockNobodyRenewsAndTriesAgain() async throws {
        try leaveLocks(renewedSecondsAgo: [anHour])
        let runner = ResticRunner(binaryURL: try binaryAtALockedRepository(unlock: unlockClearsTheLock))
        try await runner.applyRetention(
            planID: UUID(), retention: .year, performance: .off, mustKeep: nil,
            destination: destination, credentials: credentials
        )
        XCTAssertEqual(commandsRun, ["forget", "list", "cat", "unlock", "forget"])
    }

    /// The lock of a backup under way on a Mac with this Mac's hostname.
    /// restic's `unlock` would remove it: the hostname is ours and no process
    /// here has that id. So `unlock` must not be run at all.
    func testCheckLeavesALockThatIsStillBeingRenewed() async throws {
        try leaveLocks(renewedSecondsAgo: [aMinute])
        let runner = ResticRunner(binaryURL: try binaryAtALockedRepository(unlock: unlockClearsTheLock))
        await assertCheckIsStoppedByTheLock(runner)
        XCTAssertEqual(commandsRun, ["check", "list", "cat"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: lockCleared.path))
    }

    /// `unlock` takes every lock it calls stale, so one that is still being
    /// renewed keeps the abandoned ones beside it in place too.
    func testOneLockStillBeingRenewedKeepsTheAbandonedOnesToo() async throws {
        try leaveLocks(renewedSecondsAgo: [anHour, aMinute])
        let runner = ResticRunner(binaryURL: try binaryAtALockedRepository(unlock: unlockClearsTheLock))
        await assertCheckIsStoppedByTheLock(runner)
        XCTAssertEqual(commandsRun, ["check", "list", "cat", "cat"])
    }

    func testCheckLeavesTheLocksWhenTheyCannotBeListed() async throws {
        let runner = ResticRunner(binaryURL: try binaryAtALockedRepository(unlock: unlockClearsTheLock))
        await assertCheckIsStoppedByTheLock(runner)
        XCTAssertEqual(commandsRun, ["check", "list"])
    }

    func testCheckLeavesTheLocksWhenOneCannotBeRead() async throws {
        try leaveLocks(renewedSecondsAgo: [anHour])
        try FileManager.default.removeItem(at: workDirectory.appendingPathComponent("lock0.json"))
        let runner = ResticRunner(binaryURL: try binaryAtALockedRepository(unlock: unlockClearsTheLock))
        await assertCheckIsStoppedByTheLock(runner)
        XCTAssertEqual(commandsRun, ["check", "list", "cat"])
    }

    /// The lock was given back in the meantime. Nothing to clear, and the
    /// next run finds the repository free.
    func testCheckDoesNotUnlockARepositoryWithNoLocksLeft() async throws {
        try leaveLocks(renewedSecondsAgo: [])
        let runner = ResticRunner(binaryURL: try binaryAtALockedRepository(unlock: unlockClearsTheLock))
        await assertCheckIsStoppedByTheLock(runner)
        XCTAssertEqual(commandsRun, ["check", "list"])
    }

    func testCheckIsStillStoppedByALockThatUnlockLeft() async throws {
        try leaveLocks(renewedSecondsAgo: [anHour])
        let runner = ResticRunner(binaryURL: try binaryAtALockedRepository(unlock: unlockLeavesTheLock))
        await assertCheckIsStoppedByTheLock(runner)
        // Once more and no further.
        XCTAssertEqual(commandsRun, ["check", "list", "cat", "unlock", "check"])
    }

    func testCheckReportsTheLockWhenUnlockingFails() async throws {
        try leaveLocks(renewedSecondsAgo: [anHour])
        let runner = ResticRunner(binaryURL: try binaryAtALockedRepository(unlock: "echo 'Fatal: no access' >&2; exit 1"))
        await assertCheckIsStoppedByTheLock(runner)
        XCTAssertEqual(commandsRun, ["check", "list", "cat", "unlock"])
    }

    // MARK: - Streaming backup

    func testBackupStreamThrowsBinaryNotFoundForMissingExecutable() async {
        let runner = ResticRunner(
            binaryURL: workDirectory.appendingPathComponent("does-not-exist")
        )
        let stream = runner.backupStream(
            .backup(sources: ["/tmp"], excludes: [], tag: nil, performance: .off, options: .off),
            destination: destination, credentials: credentials
        )
        do {
            for try await _ in stream {}
            XCTFail("Expected binaryNotFound")
        } catch let error as ResticError {
            XCTAssertEqual(error, .binaryNotFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testBackupStreamYieldsEventsThenClassifiesFailure() async throws {
        let statusLine = #"{"message_type":"status","percent_done":0.5}"#
        let binary = try fakeBinary(script: """
        echo '\(statusLine)'
        echo 'Fatal: disk gone' >&2
        exit 3
        """)
        let runner = ResticRunner(binaryURL: binary)
        let stream = runner.backupStream(
            .backup(sources: ["/tmp"], excludes: [], tag: nil, performance: .off, options: .off),
            destination: destination, credentials: credentials
        )

        var events: [BackupProgressEvent] = []
        do {
            for try await event in stream {
                events.append(event)
            }
            XCTFail("Expected someSourcesUnreadable")
        } catch let error as ResticError {
            // Exit code 3 with nothing parseable on stderr is still reported as
            // an unreadable-source failure, just with no names to show.
            XCTAssertEqual(
                error,
                .someSourcesUnreadable(paths: [], totalUnreadable: 0, message: "disk gone")
            )
        }
        XCTAssertEqual(events.count, 1)
    }

    /// The same exit code through the real streaming path, this time with the
    /// per-file `message_type: "error"` lines restic actually writes — the
    /// ones the UI turns into "these files could not be read".
    func testBackupStreamCarriesUnreadableItemsThroughFromStderr() async throws {
        let binary = try fakeBinary(script: """
        echo '{"message_type":"summary","files_new":0,"files_changed":0,"files_unmodified":0,"snapshot_id":"abc"}'
        echo '{"message_type":"error","error":{"message":"open /tmp/b.txt: permission denied"},"item":"/tmp/b.txt"}' >&2
        echo '{"message_type":"exit_error","code":3,"message":"Warning: at least one source file could not be read"}' >&2
        exit 3
        """)
        let runner = ResticRunner(binaryURL: binary)
        let stream = runner.backupStream(
            .backup(sources: ["/tmp"], excludes: [], tag: nil, performance: .off, options: .off),
            destination: destination, credentials: credentials
        )

        var events: [BackupProgressEvent] = []
        do {
            for try await event in stream {
                events.append(event)
            }
            XCTFail("Expected someSourcesUnreadable")
        } catch let error as ResticError {
            guard case .someSourcesUnreadable(let paths, let total, let message) = error else {
                return XCTFail("Expected someSourcesUnreadable, got \(error)")
            }
            XCTAssertEqual(paths, ["/tmp/b.txt"])
            XCTAssertEqual(total, 1)
            XCTAssertEqual(message, "Warning: at least one source file could not be read")
        }
        // The summary reaches the consumer before the process fails, which is
        // what lets a failed run record the incomplete snapshot it left behind.
        XCTAssertEqual(events.count, 1)
    }

    func testBackupStreamCancellationInterruptsProcess() async throws {
        let statusLine = #"{"message_type":"status","percent_done":0.1}"#
        // Streams one event, then blocks — only cancellation can end this run.
        // `exec` so SIGINT hits the sleeping process itself, closing the pipes.
        let binary = try fakeBinary(script: """
        echo '\(statusLine)'
        exec /bin/sleep 30
        """)
        let runner = ResticRunner(binaryURL: binary)

        let consumer = Task {
            let stream = runner.backupStream(
                .backup(sources: ["/tmp"], excludes: [], tag: nil, performance: .off, options: .off),
                destination: destination, credentials: credentials
            )
            var count = 0
            do {
                for try await _ in stream {
                    count += 1
                    // Got the first event; cancel from within.
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            } catch {}
            return count
        }

        let started = Date()
        let received = await consumer.value
        XCTAssertGreaterThanOrEqual(received, 1)
        // SIGINT must end the run promptly — nowhere near the 30s sleep.
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// Pins the shape of a cancelled stream the app depends on: iteration
    /// stops without a summary and without throwing. `AppState` therefore
    /// checks `Task.isCancelled` after its loop — otherwise a stopped run
    /// would fall through to the success bookkeeping and be recorded as a
    /// finished backup (issue #78).
    func testBackupStreamCancellationEndsWithoutThrowingOrSummary() async throws {
        let statusLine = #"{"message_type":"status","percent_done":0.1}"#
        let binary = try fakeBinary(script: """
        echo '\(statusLine)'
        exec /bin/sleep 30
        """)
        let runner = ResticRunner(binaryURL: binary)

        let source = workDirectory.path
        let consumer = Task { () -> (threw: Bool, sawSummary: Bool, cancelled: Bool) in
            let stream = runner.backupStream(
                .backup(sources: [source], excludes: [], tag: nil, performance: .off, options: .off),
                destination: destination, credentials: credentials
            )
            var sawSummary = false
            do {
                for try await event in stream {
                    if case .summary = event { sawSummary = true }
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            } catch {
                return (true, sawSummary, Task.isCancelled)
            }
            return (false, sawSummary, Task.isCancelled)
        }

        let outcome = await consumer.value
        XCTAssertFalse(outcome.threw)
        XCTAssertFalse(outcome.sawSummary)
        XCTAssertTrue(outcome.cancelled)
    }

    func testBackupStreamCancellationEndsEvenIfChildIgnoresSigint() async throws {
        let statusLine = #"{"message_type":"status","percent_done":0.1}"#
        // A child that shrugs off SIGINT but keeps streaming: the readers must
        // unwind via task cancellation, observed at the next data boundary
        // (partial output is kept for error reporting). Continuous output —
        // a reader blocked in a pipe read cannot see cancellation until data
        // arrives, and a silent child would wedge the shared reader queue.
        let binary = try fakeBinary(script: """
        trap '' INT
        while :; do
          echo '\(statusLine)'
          echo noise >&2
          sleep 0.1
        done
        """)
        let runner = ResticRunner(binaryURL: binary)

        let consumer = Task {
            let stream = runner.backupStream(
                .backup(sources: ["/tmp"], excludes: [], tag: nil, performance: .off, options: .off),
                destination: destination, credentials: credentials
            )
            var count = 0
            do {
                for try await _ in stream {
                    count += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            } catch {}
            return count
        }

        let started = Date()
        let received = await consumer.value
        XCTAssertGreaterThanOrEqual(received, 1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)

        // Reap the deliberately SIGINT-immune child so nothing outlives the test.
        let reaper = try Process.run(
            URL(fileURLWithPath: "/usr/bin/pkill"),
            arguments: ["-9", "-f", workDirectory.path]
        )
        reaper.waitUntilExit()
    }
}
