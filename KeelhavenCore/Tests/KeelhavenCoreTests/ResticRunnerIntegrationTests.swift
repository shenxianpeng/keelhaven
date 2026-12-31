import XCTest
@testable import KeelhavenCore

/// End-to-end tests against a real restic binary. Skipped when restic is not
/// installed, so `swift test` stays green on bare CI machines.
final class ResticRunnerIntegrationTests: XCTestCase {
    private let planID = UUID()
    private var workDirectory: URL!

    override func setUpWithError() throws {
        workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeelhavenIntegration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let workDirectory {
            try? FileManager.default.removeItem(at: workDirectory)
        }
    }

    func testInitBackupSnapshotsAndErrorClassification() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let repoURL = workDirectory.appendingPathComponent("repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        for index in 0..<20 {
            let file = sourceURL.appendingPathComponent("file\(index).txt")
            try Data("hello keelhaven \(index)\n".utf8).write(to: file)
        }

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)

        // init
        let initResult = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )
        XCTAssertEqual(initResult.messageType, "initialized")
        XCTAssertEqual(initResult.repository, repoURL.path)

        // streaming backup: must yield exactly one summary carrying a snapshot id
        var summary: BackupSummary?
        let stream = runner.backupStream(
            .backup(sources: [sourceURL.path], excludes: [".DS_Store"], tag: ResticCommand.snapshotTags(planID: planID), performance: .off, options: .off),
            destination: destination,
            credentials: credentials
        )
        for try await event in stream {
            if case .summary(let value) = event {
                XCTAssertNil(summary, "More than one summary event")
                summary = value
            }
        }
        let snapshotID = try XCTUnwrap(summary?.snapshotID)
        XCTAssertEqual(summary?.filesNew, 20)

        // snapshots: sees exactly the snapshot the backup reported
        let snapshots = try await runner.run(
            .snapshots,
            destination: destination,
            credentials: credentials,
            decoding: [ResticSnapshot].self
        )
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots[0].id, snapshotID)

        // cat config with the right password: how adoption verifies a repo
        let config = try await runner.run(
            .catConfig,
            destination: destination,
            credentials: credentials,
            decoding: ResticRepoConfig.self
        )
        XCTAssertEqual(config.version, 2)
        XCTAssertEqual(config.id.count, 64)

        // check: a healthy repository passes the integrity check the
        // scheduled-verification feature runs
        try await runner.runIgnoringOutput(
            .check(data: destination.checkSample),
            destination: destination,
            credentials: credentials
        )

        // forget --prune with a real keep policy: exits clean and keeps the
        // only snapshot (every preset keeps the three most recent)
        try await runner.runIgnoringOutput(
            .forget(planID: planID, retention: .month, performance: .off),
            destination: destination,
            credentials: credentials
        )
        let afterPrune = try await runner.run(
            .snapshots,
            destination: destination,
            credentials: credentials,
            decoding: [ResticSnapshot].self
        )
        XCTAssertEqual(afterPrune.count, 1)
        XCTAssertEqual(afterPrune[0].id, snapshotID)

        // restore the snapshot into a fresh target and verify the files
        let restoreTarget = workDirectory.appendingPathComponent("restored", isDirectory: true)
        var restoreSummary: RestoreSummary?
        let restoreEvents = runner.restoreStream(
            .restore(snapshotID: snapshotID, target: restoreTarget.path, includes: []),
            destination: destination,
            credentials: credentials
        )
        for try await event in restoreEvents {
            if case .summary(let value) = event {
                restoreSummary = value
            }
        }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(restoreSummary).filesRestored, 20)
        // restic recreates the absolute source path inside the target
        let restoredFile = restoreTarget.appendingPathComponent(sourceURL.path)
            .appendingPathComponent("file0.txt")
        XCTAssertEqual(
            try String(contentsOf: restoredFile, encoding: .utf8),
            "hello keelhaven 0\n"
        )

        // wrong password → typed error from the real exit code
        do {
            _ = try await runner.run(
                .snapshots,
                destination: destination,
                credentials: RepoCredentials(repositoryPassword: "wrong"),
                decoding: [ResticSnapshot].self
            )
            XCTFail("Expected wrongPassword error")
        } catch let error as ResticError {
            guard case .wrongPassword = error else {
                return XCTFail("Expected wrongPassword, got \(error)")
            }
        }

        // missing repository → typed error
        let missing = Destination.local(path: workDirectory.appendingPathComponent("nope").path)
        do {
            _ = try await runner.run(
                .snapshots,
                destination: missing,
                credentials: credentials,
                decoding: [ResticSnapshot].self
            )
            XCTFail("Expected repositoryDoesNotExist error")
        } catch let error as ResticError {
            guard case .repositoryDoesNotExist = error else {
                return XCTFail("Expected repositoryDoesNotExist, got \(error)")
            }
        }
    }

    /// Retention that must spare one snapshot, against the real restic.
    func testRetentionSparesTheSnapshotItMustKeep() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }
        let source = workDirectory.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let destination = Destination.local(path: workDirectory.appendingPathComponent("repo").path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)
        _ = try await runner.run(
            .initRepository, destination: destination, credentials: credentials, decoding: ResticInitResult.self
        )

        var ids: [String] = []
        for round in 1...4 {
            try Data("round \(round)".utf8).write(to: source.appendingPathComponent("file.txt"))
            let events = runner.backupStream(
                .backup(sources: [source.path], excludes: [], tag: ResticCommand.snapshotTags(planID: planID), performance: .off, options: .off),
                destination: destination, credentials: credentials
            )
            for try await event in events {
                if case .summary(let summary) = event { ids.append(try XCTUnwrap(summary.snapshotID)) }
            }
        }

        func keepLast(sparing id: String?) async throws -> Set<String> {
            try await runner.applyRetention(
                planID: planID, retention: .lastN(1), performance: .off, mustKeep: id,
                destination: destination, credentials: credentials
            )
            let left = try await runner.run(
                .snapshots, destination: destination, credentials: credentials, decoding: [ResticSnapshot].self
            )
            return Set(left.map(\.id))
        }
        let spared = try await keepLast(sparing: ids[1])
        XCTAssertEqual(spared, [ids[1], ids[3]])
        // Nothing else to remove: the pass must not fail on an empty list.
        let again = try await keepLast(sparing: ids[1])
        XCTAssertEqual(again, [ids[1], ids[3]])
        let plain = try await keepLast(sparing: nil)
        XCTAssertEqual(plain, [ids[3]])
        // One snapshot left: restic lists nothing to remove.
        let single = try await keepLast(sparing: ids[1])
        XCTAssertEqual(single, [ids[3]])
    }

    /// The lock path, end to end against a real restic — the exact failure
    /// the menu bar's unlock button exists for.
    ///
    /// A backup killed outright (power cut, force quit) leaves its
    /// non-exclusive lock behind. Plain backups step around it, so the plan
    /// keeps looking healthy; `forget --prune` cannot, because it needs an
    /// exclusive lock, so retention fails with exit code 11 every week from
    /// then on and never reclaims a byte. `unlock` is what clears it.
    ///
    /// The lock is held by `backup --stdin` reading a pipe nothing writes to:
    /// it takes the lock immediately and holds it until EOF, so SIGKILL lands
    /// while the lock is definitely there. Backing up real files would race —
    /// it finishes, and releases the lock, before the kill.
    func testStaleLockBlocksPruneUntilUnlockClearsIt() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        // With a snapshot, so the retention pass below has something real to do.
        let (runner, destination, credentials, repoURL, sourceURL) = try await repositoryWithOneSnapshot(binary: binary)

        try await leaveLockOfAKilledBackup(binary: binary, repoURL: repoURL, password: credentials.repositoryPassword)
        XCTAssertEqual(lockCount(in: repoURL), 1, "SIGKILL should have left the lock behind")

        // Backups are unaffected — the reason this failure hides so well.
        for try await _ in runner.backupStream(
            .backup(sources: [sourceURL.path], excludes: [], tag: ResticCommand.snapshotTags(planID: planID), performance: .off, options: .off),
            destination: destination,
            credentials: credentials
        ) {}

        // Retention is not: exclusive lock, so exit code 11.
        do {
            try await runner.runIgnoringOutput(
                .forget(planID: planID, retention: .year, performance: .off),
                destination: destination,
                credentials: credentials
            )
            XCTFail("Expected the stale lock to block forget --prune")
        } catch let error as ResticError {
            guard case .repositoryLocked = error else {
                return XCTFail("Expected repositoryLocked, got \(error)")
            }
            XCTAssertTrue(error.isRepositoryLocked)
        }

        // The way out the unlock button takes.
        try await runner.runIgnoringOutput(
            .unlock,
            destination: destination,
            credentials: credentials
        )
        XCTAssertEqual(lockCount(in: repoURL), 0, "unlock left the stale lock behind")

        // Same command, now unblocked — the recovery actually recovers.
        try await runner.runIgnoringOutput(
            .forget(planID: planID, retention: .year, performance: .off),
            destination: destination,
            credentials: credentials
        )
    }

    /// A new repository with one snapshot of a small folder in it: where the
    /// lock tests start.
    private func repositoryWithOneSnapshot(
        binary: URL
    ) async throws -> (runner: ResticRunner, destination: Destination, credentials: RepoCredentials, repoURL: URL, sourceURL: URL) {
        let repoURL = workDirectory.appendingPathComponent("repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try Data("lock test\n".utf8).write(to: sourceURL.appendingPathComponent("a.txt"))

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "lock-test-password")
        let runner = ResticRunner(binaryURL: binary)

        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )
        for try await _ in runner.backupStream(
            .backup(sources: [sourceURL.path], excludes: [], tag: ResticCommand.snapshotTags(planID: planID), performance: .off, options: .off),
            destination: destination,
            credentials: credentials
        ) {}
        return (runner, destination, credentials, repoURL, sourceURL)
    }

    private func lockCount(in repoURL: URL) -> Int {
        let locks = repoURL.appendingPathComponent("locks", isDirectory: true).path
        return ((try? FileManager.default.contentsOfDirectory(atPath: locks)) ?? []).count
    }

    /// Starts a backup, lets it take its lock and kills it outright, which
    /// leaves the lock in the repository with nobody behind it.
    private func leaveLockOfAKilledBackup(binary: URL, repoURL: URL, password: String) async throws {
        let locksBefore = lockCount(in: repoURL)
        let holder = Process()
        holder.executableURL = binary
        holder.arguments = ["backup", "--stdin", "--stdin-filename", "held.txt"]
        holder.environment = [
            "RESTIC_REPOSITORY": repoURL.path,
            "RESTIC_PASSWORD": password,
            "PATH": "/usr/bin:/bin",
            "HOME": NSHomeDirectory(),
            "TMPDIR": NSTemporaryDirectory(),
        ]
        let holderInput = Pipe()
        holder.standardInput = holderInput
        holder.standardOutput = FileHandle.nullDevice
        holder.standardError = FileHandle.nullDevice
        try holder.run()
        defer {
            try? holderInput.fileHandleForWriting.close()
            // No waitUntilExit here either — a wedged defer would hang
            // teardown (see the SIGKILL wait below).
            if holder.isRunning {
                holder.terminate()
            }
        }

        for _ in 0..<100 where lockCount(in: repoURL) == locksBefore {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard lockCount(in: repoURL) > locksBefore else {
            return XCTFail("The holder process never took a lock — test setup is broken")
        }

        // SIGKILL, not terminate: restic handles SIGTERM by releasing the
        // lock, which is precisely the case that needs no recovery.
        kill(holder.processIdentifier, SIGKILL)
        // Not waitUntilExit: Process can miss a SIGKILL'd child's death and
        // block forever (rare macOS race — it wedged both CI and local runs).
        // kill(pid, 0) asks the kernel directly: 0 while the pid exists,
        // ESRCH once it's gone. The lock file outlives the process either
        // way, so a bounded wait is all the callers need.
        for _ in 0..<100 where kill(holder.processIdentifier, 0) == 0 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// What the test above leads to: nobody should have to find that button
    /// for a lock that restic gives up on everywhere, one not renewed for
    /// thirty minutes. A check and a retention pass clear that themselves and
    /// carry on, since they are what it blocks.
    ///
    /// The repository is a real one, kept among the fixtures with the lock of
    /// a backup that was killed on 2026-12-31, on another machine. Nothing
    /// but its age can make it stale here.
    func testCheckAndRetentionClearALockNobodyRenews() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }
        let credentials = RepoCredentials(repositoryPassword: "fixture-password")
        let runner = ResticRunner(binaryURL: binary)

        let checked = try copyOfTheRepositoryWithAnAbandonedLock(named: "checked")
        let locks = try await runner.locks(destination: .local(path: checked.path), credentials: credentials)
        XCTAssertEqual(locks.count, 1)
        XCTAssertEqual(locks.first?.isAbandoned(at: Date()), true)
        try await runner.check(damagedPacks: [], destination: .local(path: checked.path), credentials: credentials)
        XCTAssertEqual(lockCount(in: checked), 0, "the check left the abandoned lock behind")

        let cleaned = try copyOfTheRepositoryWithAnAbandonedLock(named: "cleaned")
        try await runner.applyRetention(
            planID: planID, retention: .year, performance: .off, mustKeep: nil,
            destination: .local(path: cleaned.path), credentials: credentials
        )
        XCTAssertEqual(lockCount(in: cleaned), 0, "the retention pass left the abandoned lock behind")
    }

    private func copyOfTheRepositoryWithAnAbandonedLock(named name: String) throws -> URL {
        let fixture = try XCTUnwrap(
            Bundle.module.url(forResource: "Fixtures/repository-with-an-abandoned-lock", withExtension: nil)
        )
        let copy = workDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.copyItem(at: fixture, to: copy)
        XCTAssertEqual(lockCount(in: copy), 1)
        return copy
    }

    /// A lock taken a moment ago is another matter, even with nobody behind
    /// it. restic's `unlock` would remove this one: the process is gone, and
    /// it ran on a host of this name. A backup under way on another Mac of
    /// the same name looks exactly like that from here, so the check and the
    /// retention pass leave it, and say that a lock stopped them.
    func testCheckAndRetentionLeaveALockTakenAMomentAgo() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let (runner, destination, credentials, repoURL, _) = try await repositoryWithOneSnapshot(binary: binary)
        try await leaveLockOfAKilledBackup(binary: binary, repoURL: repoURL, password: credentials.repositoryPassword)

        let locks = try await runner.locks(destination: destination, credentials: credentials)
        XCTAssertEqual(locks.count, 1)
        let lock = try XCTUnwrap(locks.first)
        XCTAssertEqual(lock.time.timeIntervalSinceNow, 0, accuracy: 60)
        XCTAssertFalse(lock.isAbandoned(at: Date()))

        do {
            try await runner.check(damagedPacks: [], destination: destination, credentials: credentials)
            XCTFail("Expected the lock to stop the check")
        } catch let error as ResticError {
            XCTAssertTrue(error.isRepositoryLocked, "\(error)")
        }
        XCTAssertEqual(lockCount(in: repoURL), 1, "the check removed a lock that may be in use")

        do {
            try await runner.applyRetention(
                planID: planID, retention: .year, performance: .off, mustKeep: nil,
                destination: destination, credentials: credentials
            )
            XCTFail("Expected the lock to stop the retention pass")
        } catch let error as ResticError {
            XCTAssertTrue(error.isRepositoryLocked, "\(error)")
        }
        XCTAssertEqual(lockCount(in: repoURL), 1, "the retention pass removed a lock that may be in use")
    }

    /// Quitting, with a real restic in the middle of a backup: sent SIGINT,
    /// it takes its lock out of the repository before it goes.
    func testABackupStoppedForQuittingLeavesNoLock() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let repoURL = workDirectory.appendingPathComponent("repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        // More than restic gets through before it is stopped: 20 GB that
        // take up no room on the disk.
        let big = sourceURL.appendingPathComponent("big")
        XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 20 << 30)
        try handle.close()

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "quit-test-password")
        let processes = ResticProcesses()
        let runner = ResticRunner(binaryURL: binary, processes: processes)

        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )
        let command = ResticCommand.backup(
            sources: [sourceURL.path], excludes: [], tag: ResticCommand.snapshotTags(planID: planID),
            performance: .off, options: .off
        )
        let backup = Task { () -> Error? in
            do {
                for try await _ in runner.backupStream(command, destination: destination, credentials: credentials) {}
                return nil
            } catch {
                return error
            }
        }
        for _ in 0..<200 where lockCount(in: repoURL) == 0 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(lockCount(in: repoURL), 1, "the backup never took its lock")

        XCTAssertTrue(processes.interruptAll(), "there was a restic to stop")
        await processes.waitUntilNoneRunning(atMost: .seconds(30))

        XCTAssertFalse(processes.isAnyRunning)
        XCTAssertEqual(lockCount(in: repoURL), 0, "restic left its lock behind")
        let error = await backup.value
        guard case .commandFailed(let exitCode, _)? = error as? ResticError else {
            return XCTFail("Expected restic's exit code for an interrupt, got \(String(describing: error))")
        }
        XCTAssertEqual(exitCode, 130)

        // Nothing is in the way of the next launch's check.
        try await ResticRunner(binaryURL: binary, processes: ResticProcesses()).check(
            damagedPacks: [], destination: destination, credentials: credentials
        )
    }

    func testMissingBinaryThrowsBinaryNotFound() async {
        let runner = ResticRunner(binaryURL: URL(fileURLWithPath: "/nonexistent/restic"))
        do {
            _ = try await runner.run(
                .snapshots,
                destination: .local(path: "/tmp"),
                credentials: RepoCredentials(repositoryPassword: "x"),
                decoding: [ResticSnapshot].self
            )
            XCTFail("Expected binaryNotFound")
        } catch let error as ResticError {
            XCTAssertEqual(error, .binaryNotFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    /// The performance flags are only useful if restic actually accepts them
    /// in the position we put them, and neither restic's docs nor a unit test
    /// can prove that — so a real run does. `--pack-size 8` and
    /// `--read-concurrency 1` are the smallest values restic allows, which
    /// keeps this as cheap as the other backups here.
    func testBackupAcceptsPerformanceFlags() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let repoURL = workDirectory.appendingPathComponent("perf-repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("perf-src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try Data("hello keelhaven\n".utf8).write(to: sourceURL.appendingPathComponent("file.txt"))

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)
        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )

        let performance = PerformanceOptions(
            uploadLimitKiBPerSecond: 4096,
            readConcurrency: 1,
            packSizeMiB: 4
        )
        var summary: BackupSummary?
        let stream = runner.backupStream(
            .backup(sources: [sourceURL.path], excludes: [], tag: ResticCommand.snapshotTags(planID: planID), performance: performance, options: .off),
            destination: destination,
            credentials: credentials
        )
        for try await event in stream {
            if case .summary(let value) = event {
                summary = value
            }
        }
        XCTAssertNotNil(summary?.snapshotID, "restic rejected the performance flags")

        // The same options on forget must be accepted too — this is where a
        // stray --read-concurrency would surface as a usage error.
        try await runner.runIgnoringOutput(
            .forget(planID: planID, retention: .year, performance: performance),
            destination: destination,
            credentials: credentials
        )
    }

    /// `--exclude-caches` against the real binary: a directory carrying a
    /// `CACHEDIR.TAG` must not reach the snapshot. Asserted by restoring the
    /// snapshot and looking, not by trusting the summary counts — the counts
    /// would also look right if restic silently ignored the flag.
    func testExcludeCachesSkipsTaggedDirectories() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let repoURL = workDirectory.appendingPathComponent("repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("src", isDirectory: true)
        let cacheURL = sourceURL.appendingPathComponent("Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheURL, withIntermediateDirectories: true)
        try Data("keep me\n".utf8).write(to: sourceURL.appendingPathComponent("keep.txt"))
        try Data("junk\n".utf8).write(to: cacheURL.appendingPathComponent("junk.bin"))
        // The exact marker the Cache Directory Tagging Standard defines.
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8)
            .write(to: cacheURL.appendingPathComponent("CACHEDIR.TAG"))

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)
        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )

        var summary: BackupSummary?
        let stream = runner.backupStream(
            .backup(
                sources: [sourceURL.path],
                excludes: [],
                tag: "keelhaven-test",
                performance: .off,
                options: BackupOptions(excludeCaches: true)
            ),
            destination: destination,
            credentials: credentials
        )
        for try await event in stream {
            if case .summary(let value) = event { summary = value }
        }
        let snapshotID = try XCTUnwrap(summary?.snapshotID)

        let targetURL = workDirectory.appendingPathComponent("restored", isDirectory: true)
        try await runner.runIgnoringOutput(
            .restore(snapshotID: snapshotID, target: targetURL.path, includes: []),
            destination: destination,
            credentials: credentials
        )

        let restoredRoot = targetURL.appendingPathComponent(sourceURL.path)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: restoredRoot.appendingPathComponent("keep.txt").path),
            "The untagged file should have been backed up"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: restoredRoot.appendingPathComponent("Cache/junk.bin").path),
            "A CACHEDIR.TAG directory should have been excluded"
        )
    }

    /// `--skip-if-unchanged` against the real binary, twice over an untouched
    /// source. Pins the two things the app depends on: the second run creates
    /// no snapshot, and its summary omits `snapshot_id` — which is the only
    /// signal `AppState` has for reporting "nothing was stored" (issue #46).
    ///
    /// Not run from `workDirectory`. That lives under `$TMPDIR`, which macOS
    /// writes to constantly, and restic stores the **whole ancestor chain** in
    /// the snapshot tree — so one unrelated process creating a temp file makes
    /// the second snapshot differ even though no backed-up file did.
    /// Confirmed with `restic diff`: 0 files and 0 dirs changed, 5 tree blobs
    /// replaced, and `restic ls --long` showing only `$TMPDIR`'s own mtime
    /// moving. `/private/tmp` is quiet enough that this does not happen; if it
    /// does anyway, the test skips rather than failing on someone else's write.
    func testSkipIfUnchangedOmitsSnapshotIDOnTheSecondRun() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let root = URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath()
            .appendingPathComponent("KeelhavenSkipIfUnchanged-\(UUID().uuidString)", isDirectory: true)
        let sourceURL = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("unchanging\n".utf8).write(to: sourceURL.appendingPathComponent("a.txt"))

        let destination = Destination.local(path: root.appendingPathComponent("repo").path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)
        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )

        func backup() async throws -> BackupSummary? {
            var summary: BackupSummary?
            let stream = runner.backupStream(
                .backup(
                    sources: [sourceURL.path],
                    excludes: [],
                    tag: "keelhaven-test",
                    performance: .off,
                    options: BackupOptions(skipIfUnchanged: true)
                ),
                destination: destination,
                credentials: credentials
            )
            for try await event in stream {
                if case .summary(let value) = event { summary = value }
            }
            return summary
        }

        let firstSummary = try await backup()
        let first = try XCTUnwrap(firstSummary)
        XCTAssertNotNil(first.snapshotID, "The first run must create a snapshot")

        let secondSummary = try await backup()
        let second = try XCTUnwrap(secondSummary)

        // True whether or not a snapshot was written: nothing in the source
        // moved. A regression that stopped passing the flag, or broke exclude
        // handling, would fail here rather than reaching the skip below.
        XCTAssertEqual(second.filesNew, 0)
        XCTAssertEqual(second.filesChanged, 0)
        XCTAssertEqual(second.filesUnmodified, 1)

        if second.snapshotID != nil {
            throw XCTSkip(
                "A directory above the source changed while the test ran, so the "
                + "snapshot legitimately differed. Nothing in the source did."
            )
        }

        let snapshots = try await runner.run(
            .snapshots,
            destination: destination,
            credentials: credentials,
            decoding: [ResticSnapshot].self
        )
        XCTAssertEqual(snapshots.count, 1)
    }

    /// `--one-file-system` against the real binary, with a real second
    /// volume mounted inside the source — the only arrangement where the
    /// flag does anything at all.
    ///
    /// A disk image is created and attached under the source folder, so the
    /// backup has a genuine filesystem boundary to stop at. Asserted by
    /// listing the snapshot rather than by trusting the summary counts: a
    /// restic that silently ignored the flag would report plausible numbers.
    /// Skips, rather than fails, when `hdiutil` cannot create or attach the
    /// image — the same self-skipping rule the rest of this suite follows.
    func testOneFileSystemStopsAtAMountedVolume() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let repoURL = workDirectory.appendingPathComponent("repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("src", isDirectory: true)
        let mountURL = sourceURL.appendingPathComponent("mounted", isDirectory: true)
        try FileManager.default.createDirectory(at: mountURL, withIntermediateDirectories: true)
        try Data("on the main disk\n".utf8).write(to: sourceURL.appendingPathComponent("keep.txt"))

        let imageURL = workDirectory.appendingPathComponent("volume.dmg")
        guard Self.run("/usr/bin/hdiutil", [
            "create", "-size", "10m", "-fs", "HFS+", "-volname", "KeelhavenTest",
            "-quiet", imageURL.path,
        ]) else {
            throw XCTSkip("hdiutil could not create a disk image here")
        }
        guard Self.run("/usr/bin/hdiutil", [
            "attach", imageURL.path, "-mountpoint", mountURL.path, "-nobrowse", "-quiet",
        ]) else {
            throw XCTSkip("hdiutil could not attach a disk image here")
        }
        defer { _ = Self.run("/usr/bin/hdiutil", ["detach", mountURL.path, "-quiet"]) }

        try Data("on the other volume\n".utf8)
            .write(to: mountURL.appendingPathComponent("other.txt"))

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)
        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )

        func backup(oneFileSystem: Bool) async throws -> BackupSummary? {
            var summary: BackupSummary?
            let stream = runner.backupStream(
                .backup(
                    sources: [sourceURL.path],
                    excludes: [],
                    tag: "keelhaven-test",
                    performance: .off,
                    options: BackupOptions(oneFileSystem: oneFileSystem)
                ),
                destination: destination,
                credentials: credentials
            )
            for try await event in stream {
                if case .summary(let value) = event { summary = value }
            }
            return summary
        }

        // Without the flag, the mounted volume is followed into.
        let withoutSummary = try await backup(oneFileSystem: false)
        let withoutID = try XCTUnwrap(try XCTUnwrap(withoutSummary).snapshotID)
        let withoutFiles = try await Self.restoredFileNames(
            runner: runner,
            snapshotID: withoutID,
            destination: destination,
            credentials: credentials,
            sourcePath: sourceURL.path,
            target: workDirectory.appendingPathComponent("restored-without", isDirectory: true)
        )
        XCTAssertTrue(withoutFiles.contains("keep.txt"))
        XCTAssertTrue(
            withoutFiles.contains("mounted/other.txt"),
            "Without the flag restic should cross into the mounted volume"
        )

        // With it, the boundary is respected.
        let withSummary = try await backup(oneFileSystem: true)
        let withID = try XCTUnwrap(try XCTUnwrap(withSummary).snapshotID)
        let withFiles = try await Self.restoredFileNames(
            runner: runner,
            snapshotID: withID,
            destination: destination,
            credentials: credentials,
            sourcePath: sourceURL.path,
            target: workDirectory.appendingPathComponent("restored-with", isDirectory: true)
        )
        XCTAssertTrue(withFiles.contains("keep.txt"), "The folder's own files must still be backed up")
        XCTAssertFalse(
            withFiles.contains("mounted/other.txt"),
            "A file on a volume mounted inside the source should have been skipped"
        )
    }

    /// Restores a snapshot and returns the paths inside it, relative to the
    /// backed-up folder — the only way to see what restic actually stored.
    private static func restoredFileNames(
        runner: ResticRunner,
        snapshotID: String,
        destination: Destination,
        credentials: RepoCredentials,
        sourcePath: String,
        target: URL
    ) async throws -> Set<String> {
        try await runner.runIgnoringOutput(
            .restore(snapshotID: snapshotID, target: target.path, includes: []),
            destination: destination,
            credentials: credentials
        )
        let root = target.appendingPathComponent(sourcePath)
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return [] }
        var found: Set<String> = []
        for case let path as String in walker {
            var isDirectory: ObjCBool = false
            let full = root.appendingPathComponent(path).path
            if FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory),
               !isDirectory.boolValue {
                found.insert(path)
            }
        }
        return found
    }

    /// Runs a command and reports whether it succeeded, so the caller can
    /// skip instead of failing when the environment will not cooperate.
    private static func run(_ launchPath: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// The guarantee the whole feature rests on: a preview reports what a
    /// backup would store and leaves the repository exactly as it found it
    /// (issue #43). Asserted against the real binary by counting snapshots
    /// before and after, not by trusting the summary.
    func testPreviewBackupReportsWorkWithoutWritingASnapshot() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let repoURL = workDirectory.appendingPathComponent("repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        for index in 0..<5 {
            try Data("hello \(index)\n".utf8)
                .write(to: sourceURL.appendingPathComponent("file\(index).txt"))
        }

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)
        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )

        func snapshotCount() async throws -> Int {
            try await runner.run(
                .snapshots,
                destination: destination,
                credentials: credentials,
                decoding: [ResticSnapshot].self
            ).count
        }

        func preview() async throws -> BackupSummary? {
            var summary: BackupSummary?
            let stream = runner.backupStream(
                .previewBackup(
                    sources: [sourceURL.path],
                    excludes: [],
                    tag: "keelhaven-test",
                    performance: .off,
                    options: .off
                ),
                destination: destination,
                credentials: credentials
            )
            for try await event in stream {
                if case .summary(let value) = event { summary = value }
            }
            return summary
        }

        // Previewing an empty repository: everything is new, nothing is stored.
        let countBefore = try await snapshotCount()
        XCTAssertEqual(countBefore, 0)
        let firstSummary = try await preview()
        let first = try XCTUnwrap(firstSummary)
        XCTAssertEqual(first.filesNew, 5)
        XCTAssertEqual(first.dryRun, true)
        let countAfterPreview = try await snapshotCount()
        XCTAssertEqual(countAfterPreview, 0, "A preview must not create a snapshot")

        // And again after a real backup: now nothing is new, and the
        // repository still holds exactly the one snapshot the backup wrote.
        var backupSummary: BackupSummary?
        let backupStream = runner.backupStream(
            .backup(
                sources: [sourceURL.path], excludes: [], tag: "keelhaven-test",
                performance: .off, options: .off
            ),
            destination: destination,
            credentials: credentials
        )
        for try await event in backupStream {
            if case .summary(let value) = event { backupSummary = value }
        }
        XCTAssertNil(try XCTUnwrap(backupSummary).dryRun, "A real backup is not marked as a dry run")
        let countAfterBackup = try await snapshotCount()
        XCTAssertEqual(countAfterBackup, 1)

        let secondSummary = try await preview()
        let second = try XCTUnwrap(secondSummary)
        XCTAssertEqual(second.filesNew, 0)
        XCTAssertEqual(second.filesChanged, 0)
        let countAfterSecondPreview = try await snapshotCount()
        XCTAssertEqual(
            countAfterSecondPreview, 1,
            "A preview after a backup must still leave the snapshot count alone"
        )
    }

    /// `--no-scan` against the real binary. Two things must both hold, and
    /// they pull in opposite directions (issue #51): the progress fields the
    /// row needs really do go missing, and the backup itself is otherwise
    /// completely normal — the option must cost the estimate, not the data.
    func testNoScanDropsTheEstimateButNotTheBackup() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let repoURL = workDirectory.appendingPathComponent("repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        // Enough bytes that restic emits status lines at all; a handful of
        // small files finishes before the first one is due.
        for index in 0..<40 {
            try Data(repeating: UInt8(index % 251), count: 2_000_000)
                .write(to: sourceURL.appendingPathComponent("file\(index).bin"))
        }

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)
        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )

        var statuses: [BackupStatusMessage] = []
        var summary: BackupSummary?
        let stream = runner.backupStream(
            .backup(
                sources: [sourceURL.path],
                excludes: [],
                tag: "keelhaven-test",
                performance: .off,
                options: BackupOptions(noScan: true)
            ),
            destination: destination,
            credentials: credentials
        )
        for try await event in stream {
            switch event {
            case .status(let status): statuses.append(status)
            case .summary(let value): summary = value
            }
        }

        // The backup is real: a snapshot exists and the summary is complete.
        let final = try XCTUnwrap(summary)
        XCTAssertEqual(final.filesNew, 40)
        XCTAssertNotNil(final.snapshotID)
        XCTAssertNotNil(final.dataAdded)
        let snapshots = try await runner.run(
            .snapshots,
            destination: destination,
            credentials: credentials,
            decoding: [ResticSnapshot].self
        )
        XCTAssertEqual(snapshots.count, 1)

        // And the estimate is gone, which is what the row has to handle.
        // Status lines are timing-dependent, so assert on them only if restic
        // emitted any — the summary assertions above carry the test otherwise.
        for status in statuses {
            XCTAssertNil(status.totalBytes, "--no-scan must not report a total")
            XCTAssertEqual(status.percentDone, 0, "--no-scan must not report progress")
        }
    }

    /// Where the retention tests start: an empty source folder and a freshly
    /// initialised repository beside it — or a skip, when restic is not
    /// installed.
    private func makeEmptyRepository() async throws -> (
        runner: ResticRunner, destination: Destination, credentials: RepoCredentials, sourceURL: URL
    ) {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let repoURL = workDirectory.appendingPathComponent("repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)
        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )
        return (runner, destination, credentials, sourceURL)
    }

    /// Backs `sourceURL` up the way the app does, and returns the id of the
    /// snapshot that made.
    private func backUp(
        _ sourceURL: URL,
        with runner: ResticRunner,
        to destination: Destination,
        credentials: RepoCredentials
    ) async throws -> String {
        var snapshotID: String?
        let backup = runner.backupStream(
            .backup(
                sources: [sourceURL.path], excludes: [], tag: ResticCommand.snapshotTags(planID: planID),
                performance: .off, options: .off
            ),
            destination: destination,
            credentials: credentials
        )
        for try await event in backup {
            if case .summary(let summary) = event { snapshotID = summary.snapshotID }
        }
        return try XCTUnwrap(snapshotID)
    }

    /// Everything `restic ls` says about a snapshot: the roots from its
    /// header, and every entry after it.
    private func contents(
        of snapshotID: String,
        with runner: ResticRunner,
        in destination: Destination,
        credentials: RepoCredentials
    ) async throws -> (rootPaths: [String], nodes: [ResticLsNode]) {
        var rootPaths: [String] = []
        var nodes: [ResticLsNode] = []
        let listing = runner.listStream(.ls(snapshotID: snapshotID), destination: destination, credentials: credentials)
        for try await event in listing {
            switch event {
            case .snapshot(let snapshot): rootPaths = snapshot.paths
            case .node(let node): nodes.append(node)
            }
        }
        return (rootPaths, nodes)
    }

    /// `keep the last N` against the real binary. A retention setting is the
    /// only thing in the app that deletes, so "it renders the right flag" is
    /// not enough — this makes five snapshots, keeps two, and counts what is
    /// left (issue #52).
    func testKeepLastActuallyLeavesOnlyThatManySnapshots() async throws {
        let (runner, destination, credentials, sourceURL) = try await makeEmptyRepository()

        // Five distinct snapshots: each run changes a file, so none is skipped.
        for index in 0..<5 {
            try Data("revision \(index)\n".utf8)
                .write(to: sourceURL.appendingPathComponent("a.txt"))
            let stream = runner.backupStream(
                .backup(
                    sources: [sourceURL.path], excludes: [], tag: ResticCommand.snapshotTags(planID: planID),
                    performance: .off, options: .off
                ),
                destination: destination,
                credentials: credentials
            )
            for try await _ in stream {}
        }

        func snapshotCount() async throws -> Int {
            try await runner.run(
                .snapshots,
                destination: destination,
                credentials: credentials,
                decoding: [ResticSnapshot].self
            ).count
        }
        let before = try await snapshotCount()
        XCTAssertEqual(before, 5)

        try await runner.runIgnoringOutput(
            .forget(planID: planID, retention: .lastN(2), performance: .off),
            destination: destination,
            credentials: credentials
        )

        let after = try await snapshotCount()
        XCTAssertEqual(after, 2, "keep the last 2 must leave exactly two snapshots")

        // And the repository is still sound after the prune rewrote it.
        try await runner.runIgnoringOutput(
            .check(data: destination.checkSample),
            destination: destination,
            credentials: credentials
        )
    }

    /// A retention pass must leave alone every snapshot its own plan did not
    /// make. The wizard offers to connect a plan to a repository "created
    /// earlier — by another plan, a previous install, or another Mac", so a
    /// repository holding someone else's history is a supported setup, not a
    /// corner case — and `forget` with no filter applies its policy to all of
    /// it.
    ///
    /// This builds the hardest version of that: foreign snapshots of the same
    /// folder, from the same host, interleaved with ours, so nothing but the
    /// tags tells them apart. Theirs are the restic command line's (no tag),
    /// another plan's or another Mac's, and the ones Keelhaven made up to
    /// 0.9.6, which carry no plan's tag.
    func testRetentionLeavesSnapshotsItsPlanDidNotMakeAlone() async throws {
        let (runner, destination, credentials, sourceURL) = try await makeEmptyRepository()

        let otherPlanID = UUID()
        var revision = 0
        func backUp(tag: String?) async throws -> String {
            revision += 1
            try Data("revision \(revision)\n".utf8)
                .write(to: sourceURL.appendingPathComponent("a.txt"))
            var snapshotID: String?
            let stream = runner.backupStream(
                .backup(sources: [sourceURL.path], excludes: [], tag: tag, performance: .off, options: .off),
                destination: destination,
                credentials: credentials
            )
            for try await event in stream {
                if case .summary(let summary) = event {
                    snapshotID = summary.snapshotID
                }
            }
            return try XCTUnwrap(snapshotID)
        }

        var ours: [String] = []
        var theirs: [String] = []
        for _ in 0..<3 {
            ours.append(try await backUp(tag: ResticCommand.snapshotTags(planID: planID)))
            theirs.append(try await backUp(tag: nil))
            theirs.append(try await backUp(tag: ResticCommand.snapshotTags(planID: otherPlanID)))
            theirs.append(try await backUp(tag: "keelhaven"))
        }

        try await runner.runIgnoringOutput(
            .forget(planID: planID, retention: .lastN(1), performance: .off),
            destination: destination,
            credentials: credentials
        )

        let remaining = try await runner.run(
            .snapshots,
            destination: destination,
            credentials: credentials,
            decoding: [ResticSnapshot].self
        ).map(\.id)
        XCTAssertEqual(
            Set(remaining), Set(theirs + [try XCTUnwrap(ours.last)]),
            "the policy applies to our snapshots and to nothing else in the repository"
        )

        // And the repository is still sound after the prune rewrote it.
        try await runner.runIgnoringOutput(
            .check(data: destination.checkSample),
            destination: destination,
            credentials: credentials
        )
    }

    /// The macOS first-run failure, end to end against the real binary: a
    /// source file this process cannot open makes restic exit 3 — and restic
    /// still writes a snapshot containing everything it *could* read. Two
    /// things are being pinned here, both of which the app depends on:
    ///
    /// 1. the error names the file that failed, not just "some source file";
    /// 2. the summary event arrives *before* the failure, which is the only
    ///    reason a failed run can record the id of the incomplete snapshot it
    ///    left behind (see `AppState.performBackup`).
    func testUnreadableSourceFileFailsTheRunButStillWritesASnapshot() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }
        try XCTSkipIf(getuid() == 0, "mode bits do not restrict root")

        let repoURL = workDirectory.appendingPathComponent("repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        let readable = sourceURL.appendingPathComponent("readable.txt")
        let locked = sourceURL.appendingPathComponent("locked.txt")
        try Data("readable\n".utf8).write(to: readable)
        try Data("locked\n".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)
        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )

        var summary: BackupSummary?
        let stream = runner.backupStream(
            .backup(
                sources: [sourceURL.path], excludes: [], tag: "keelhaven-test",
                performance: .off, options: .off
            ),
            destination: destination,
            credentials: credentials
        )
        do {
            for try await event in stream {
                if case .summary(let value) = event { summary = value }
            }
            XCTFail("Expected the run to fail on the unreadable file")
        } catch let error as ResticError {
            guard case .someSourcesUnreadable(let paths, let total, _) = error else {
                return XCTFail("Expected someSourcesUnreadable, got \(error)")
            }
            XCTAssertEqual(paths, [locked.path])
            XCTAssertEqual(total, 1)
        }

        let incomplete = try XCTUnwrap(summary?.snapshotID, "The summary precedes the failure")
        XCTAssertEqual(summary?.totalFilesProcessed, 1, "Only the readable file was archived")

        // And the snapshot really is in the repository, missing the file it
        // could not read — which is why the restore window marks it.
        let snapshots = try await runner.run(
            .snapshots,
            destination: destination,
            credentials: credentials,
            decoding: [ResticSnapshot].self
        )
        XCTAssertEqual(snapshots.map(\.id), [incomplete])
    }

    /// The pair the snapshot browser is built on, end to end against the real
    /// binary: `ls` streams the absolute paths, `SnapshotTree` turns them into
    /// a tree, and `restore --include` puts exactly the selected file back.
    ///
    /// The last assertion is the one that matters. `restore` recreates the
    /// absolute path inside the target, so a selective restore is not "the
    /// file appears at the top of the folder" — the UI has to say where it
    /// lands, and this pins where that is.
    func testListBuildsATreeAndRestoreIncludeTakesOneFile() async throws {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }

        let repoURL = workDirectory.appendingPathComponent("repo", isDirectory: true)
        let sourceURL = workDirectory.appendingPathComponent("src", isDirectory: true)
        let nestedURL = sourceURL.appendingPathComponent("docs/deep", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedURL, withIntermediateDirectories: true)
        try Data("wanted\n".utf8).write(to: nestedURL.appendingPathComponent("wanted.txt"))
        try Data("ignored\n".utf8).write(to: sourceURL.appendingPathComponent("other.txt"))

        let destination = Destination.local(path: repoURL.path)
        let credentials = RepoCredentials(repositoryPassword: "integration-test-password")
        let runner = ResticRunner(binaryURL: binary)
        _ = try await runner.run(
            .initRepository,
            destination: destination,
            credentials: credentials,
            decoding: ResticInitResult.self
        )

        let snapshotID = try await backUp(sourceURL, with: runner, to: destination, credentials: credentials)

        // ls: every line decodes, and the header carries the roots the tree
        // needs to hide the filesystem above the source folder.
        let (rootPaths, nodes) = try await contents(
            of: snapshotID, with: runner, in: destination, credentials: credentials
        )
        XCTAssertEqual(rootPaths, [sourceURL.path])
        XCTAssertTrue(
            nodes.contains { $0.path.hasPrefix("/private") || $0.path.hasPrefix("/var") || $0.path.hasPrefix("/tmp") },
            "restic walks from the filesystem root; the tree is what hides it"
        )

        let tree = SnapshotTree.build(from: nodes, rootedAt: rootPaths)
        XCTAssertEqual(tree.roots.map(\.path), [sourceURL.path])
        XCTAssertEqual(tree.fileCount, 2)
        let wanted = try XCTUnwrap(tree.search("wanted.txt").first)

        // A selective restore puts that one file back, and nothing else.
        let target = workDirectory.appendingPathComponent("restored", isDirectory: true)
        var restoreSummary: RestoreSummary?
        let restore = runner.restoreStream(
            .restore(snapshotID: snapshotID, target: target.path, includes: [wanted.path]),
            destination: destination,
            credentials: credentials
        )
        for try await event in restore {
            if case .summary(let summary) = event { restoreSummary = summary }
        }
        XCTAssertEqual(try XCTUnwrap(restoreSummary).bytesRestored, 7)

        let landed = target.appendingPathComponent(wanted.path)
        XCTAssertEqual(try String(contentsOf: landed, encoding: .utf8), "wanted\n")
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: target.appendingPathComponent(sourceURL.path).appendingPathComponent("other.txt").path
            ),
            "The unselected file must not be restored"
        )
    }

    /// restic's own check of the structure passes over damaged file contents;
    /// reading data back finds them. The packs it names are then the ones a
    /// later check reads, and once they are fine again it passes.
    func testCheckFindsDamagedDataAndReadsItAgain() async throws {
        let (runner, destination, credentials, sourceURL) = try await makeEmptyRepository()
        try Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
            .write(to: sourceURL.appendingPathComponent("photo.raw"))
        _ = try await backUp(sourceURL, with: runner, to: destination, credentials: credentials)
        func check(_ damaged: Set<UInt8>) async throws {
            try await runner.check(damagedPacks: damaged, destination: destination, credentials: credentials)
        }
        try await check([])

        let data = URL(fileURLWithPath: destination.repositoryLocation).appendingPathComponent("data")
        let packs = try FileManager.default.subpathsOfDirectory(atPath: data.path)
            .map { data.appendingPathComponent($0) }
            .filter { !$0.hasDirectoryPath && $0.lastPathComponent.count == 64 }
        let pack = try XCTUnwrap(packs.first { try Data(contentsOf: $0).count > 100_000 })
        let intact = try Data(contentsOf: pack)
        var broken = intact
        broken[1000] ^= 0xff
        try replace(pack, with: broken)

        let firstByte = try XCTUnwrap(UInt8(pack.lastPathComponent.prefix(2), radix: 16))
        for damaged in [[], [firstByte]] as [Set<UInt8>] {
            do {
                try await check(damaged)
                XCTFail("the damage went unnoticed")
            } catch let error as ResticError {
                XCTAssertEqual(CheckData.damagedPacks(in: error.localizedDescription), [firstByte])
            }
        }

        try replace(pack, with: intact)
        try await check([firstByte, firstByte &+ 1])
    }

    /// restic makes its files read-only.
    private func replace(_ file: URL, with data: Data) throws {
        try FileManager.default.removeItem(at: file)
        try data.write(to: file)
    }

    /// A real snapshot's listing is far bigger than a pipe. restic writes
    /// about 330 bytes per entry, so 64 KB is some 200 files — a small
    /// folder — and the two-file listing above could never have shown that
    /// the first version of the stream stopped dead at that point, with
    /// restic blocked on a write nobody was reading (see `PipeReader`).
    /// Six hundred files is three pipes' worth.
    func testListingMoreThanAPipeHoldsArrivesWhole() async throws {
        let (runner, destination, credentials, sourceURL) = try await makeEmptyRepository()
        for index in 0..<600 {
            try Data("\(index)".utf8).write(to: sourceURL.appendingPathComponent("file-\(index).txt"))
        }

        let snapshotID = try await backUp(sourceURL, with: runner, to: destination, credentials: credentials)
        let (rootPaths, nodes) = try await contents(
            of: snapshotID, with: runner, in: destination, credentials: credentials
        )

        let tree = SnapshotTree.build(from: nodes, rootedAt: rootPaths)
        XCTAssertEqual(tree.fileCount, 600)
        // Finder's order, all the way down a long folder.
        XCTAssertEqual(
            tree.roots.first?.children?.prefix(3).map(\.name),
            ["file-0.txt", "file-1.txt", "file-2.txt"]
        )
    }

    /// A selected file must come back as itself, whatever its name. restic
    /// reads `--include` as a pattern, so every name here is one that means
    /// something else to a glob — and each sits next to a decoy the pattern
    /// would match instead of it, or as well as it. Before the paths were
    /// escaped, this restored `photo1.jpg` for `photo[1].jpg`, took
    /// `starfish.txt` along with `star*.txt`, and brought back nothing for
    /// the folder or the backslash.
    func testRestoreIncludeTakesANameLiterallyEvenWhenItLooksLikeAPattern() async throws {
        let (runner, destination, credentials, sourceURL) = try await makeEmptyRepository()

        let selected = ["photo[1].jpg", "star*.txt", "what?.md", #"back\slash.txt"#, "[2024] Taxes/return.pdf"]
        let decoys = ["photo1.jpg", "starfish.txt", "whatX.md", "2 Taxes/return.pdf"]
        for name in selected + decoys {
            let file = sourceURL.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data(name.utf8).write(to: file)
        }

        let snapshotID = try await backUp(sourceURL, with: runner, to: destination, credentials: credentials)

        // The folder is selected as a folder, the way the browser offers it.
        let includes = ["photo[1].jpg", "star*.txt", "what?.md", #"back\slash.txt"#, "[2024] Taxes"]
            .map { sourceURL.appendingPathComponent($0).path }
        let target = workDirectory.appendingPathComponent("restored", isDirectory: true)
        let restore = runner.restoreStream(
            .restore(snapshotID: snapshotID, target: target.path, includes: includes),
            destination: destination,
            credentials: credentials
        )
        for try await _ in restore {}

        let landedRoot = target.appendingPathComponent(sourceURL.path)
        func cameBack(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: landedRoot.appendingPathComponent(name).path)
        }
        for name in selected {
            XCTAssertTrue(cameBack(name), "\(name) was selected and did not come back")
        }
        for name in decoys {
            XCTAssertFalse(cameBack(name), "\(name) was not selected and came back anyway")
        }
    }
}

