import KeelhavenCore
import Sparkle
import XCTest

/// Installing an update quits Keelhaven, so it must never happen while
/// restic runs: Sparkle's go-ahead is held until the run is over (#111).
///
/// The tests at the end run the real restic that `make test-app` vendors,
/// against a repository in a temporary folder, because what they guard is
/// the order of real work: the check and retention pass after a backup, and
/// a restore, which has no run state at all.
@MainActor
final class UpdaterTests: XCTestCase {
    private var state: AppState!
    private var updater: Updater!
    /// Only an argument to the delegate call: never started.
    private let sparkle = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil
    ).updater

    override func setUp() async throws {
        state = AppState(bootstraps: false)
        updater = Updater(appState: state, startsChecking: false)
    }

    override func tearDown() async throws {
        updater = nil
        state = nil
        if let folder {
            try? FileManager.default.removeItem(at: folder)
        }
        folder = nil
    }

    private func askToInstall(_ onInstall: @escaping () -> Void) -> Bool {
        updater.updater(sparkle, shouldPostponeRelaunchForUpdate: .empty(), untilInvokingBlock: onInstall)
    }

    func testInstallsAtOnceWhenResticIsIdle() {
        var installed = 0
        XCTAssertFalse(askToInstall { installed += 1 })
        XCTAssertEqual(installed, 0, "Sparkle installs by itself when not postponed")
        XCTAssertFalse(state.updateWaitsForRestic)
    }

    func testWaitsForTheRunningResticThenInstallsOnce() async throws {
        let plan = UUID()
        state.runStates[plan] = .running(progress: nil, bytesDone: nil)
        var installed = 0

        XCTAssertTrue(askToInstall { installed += 1 })
        XCTAssertTrue(state.updateWaitsForRestic)

        // Still running: a change that leaves restic busy installs nothing.
        state.runStates[plan] = .running(progress: 0.5, bytesDone: 10)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(installed, 0)

        state.runStates[plan] = nil
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(installed, 1)
        XCTAssertFalse(state.updateWaitsForRestic)

        state.runStates[plan] = .running(progress: nil, bytesDone: nil)
        state.runStates[plan] = nil
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(installed, 1, "the go-ahead is used once")
    }

    func testRestoreWorkHoldsTheInstallWithoutARunState() async throws {
        var installed = 0
        let gate = AsyncStream<Void>.makeStream()
        let work = state.resticTask {
            for await _ in gate.stream {}
        }
        XCTAssertTrue(state.runStates.isEmpty)

        XCTAssertTrue(askToInstall { installed += 1 })
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(installed, 0)

        gate.continuation.finish()
        await work.value
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(installed, 1)
        XCTAssertFalse(state.installMustWait)
    }

    // MARK: - With the real restic

    /// A backup whose check and retention pass are both due. Its row reads
    /// `succeeded` while the "Backup complete" notification posts, before
    /// the check starts: an install held only by run states went ahead
    /// there and quit in the middle of the chain, leaving the repository
    /// locked.
    func testHoldsTheInstallUntilTheCheckAndRetentionAfterABackupAreDone() async throws {
        var plan = try await makeRealPlan()
        plan.checkCadence = .weekly
        plan.retention = .lastN(1)
        state.plans = [plan]

        state.runBackup(plan)
        var atInstall: (check: CheckRunRecord?, prune: PruneRunRecord?)?
        XCTAssertTrue(askToInstall {
            atInstall = (self.state.plans[0].lastCheck, self.state.plans[0].lastPrune)
        })
        try await waitUntil { atInstall != nil }

        XCTAssertEqual(state.plans[0].lastRun?.success, true, state.plans[0].lastRun?.errorMessage ?? "")
        XCTAssertEqual(atInstall?.check?.success, true, "installed before the check was done")
        XCTAssertEqual(atInstall?.prune?.success, true, "installed before the retention pass was done")
        XCTAssertFalse(state.installMustWait)
    }

    /// A restore never takes a run state, so nothing but the restic work
    /// counter tells the updater it is going.
    func testHoldsTheInstallUntilARestoreIsDone() async throws {
        var plan = try await makeRealPlan()
        plan.checkCadence = .off
        state.plans = [plan]
        state.runBackup(plan)
        try await waitUntil { !self.state.installMustWait }
        XCTAssertEqual(state.plans[0].lastRun?.success, true, state.plans[0].lastRun?.errorMessage ?? "")

        let model = RestoreModel()
        await model.loadSnapshots(appState: state, plan: plan)
        XCTAssertEqual(model.snapshots.count, 1)
        XCTAssertFalse(state.installMustWait, "listing snapshots is over")

        let target = try makeFolder("restored")
        model.restore(appState: state, plan: plan, into: target)
        var restoredFirst: Bool?
        XCTAssertTrue(askToInstall {
            if case .finished = model.phase { restoredFirst = true } else { restoredFirst = false }
        })
        try await waitUntil { restoredFirst != nil }
        XCTAssertEqual(restoredFirst, true, "installed before the restore was done")
    }

    // MARK: - A real repository

    private var folder: URL?

    private func makeFolder(_ name: String) throws -> URL {
        if folder == nil {
            folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("UpdaterTests-\(UUID().uuidString)", isDirectory: true)
        }
        let url = folder!.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The binary `make test-app` vendors before it builds. A missing one
    /// fails rather than skips, like the core's integration suites in CI.
    private func vendoredRestic() throws -> URL {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Vendor/restic/restic")
        guard FileManager.default.isExecutableFile(atPath: url.path) else {
            XCTFail("No restic at \(url.path). Run make restic (make test-app does).")
            throw CocoaError(.fileNoSuchFile)
        }
        return url
    }

    /// A plan backing up one small folder into a fresh local repository,
    /// created a month ago so a weekly check is due, with an AppState that
    /// keeps its keychain and plan files to itself.
    private func makeRealPlan() async throws -> BackupPlan {
        let restic = try vendoredRestic()
        let source = try makeFolder("source")
        try Data("hello".utf8).write(to: source.appendingPathComponent("note.txt"))
        let repository = try makeFolder("repository")

        let keychain = InMemoryKeychain()
        state = AppState(bootstraps: false, keychain: keychain, storeDirectory: try makeFolder("store"))
        state.resticBinaryURL = restic
        updater = Updater(appState: state, startsChecking: false)

        let plan = BackupPlan(
            name: "Notes",
            sourcePaths: [source.path],
            destination: .local(path: repository.path),
            schedule: .hourly,
            createdAt: Date().addingTimeInterval(-30 * 86400)
        )
        let password = "correct horse battery staple"
        try keychain.setSecret(password, account: KeychainAccount.repositoryPassword(planID: plan.id))
        _ = try await ResticRunner(binaryURL: restic).run(
            .initRepository,
            destination: plan.destination,
            credentials: RepoCredentials(repositoryPassword: password),
            decoding: ResticInitResult.self
        )
        return plan
    }

    private func waitUntil(
        timeout: Duration = .seconds(60),
        _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("timed out")
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
