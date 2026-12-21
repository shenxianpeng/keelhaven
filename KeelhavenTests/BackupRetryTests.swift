import KeelhavenCore
import XCTest

/// A backup that fails because its drive is not there is tried again when the
/// drive is, instead of waiting for the plan's next slot. Runs the real restic
/// that `make test-app` vendors, against a repository in a temporary folder
/// that is moved away and back like an unplugged drive.
@MainActor
final class BackupRetryTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupRetryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        state = nil
        try? FileManager.default.removeItem(at: folder)
    }

    func testAWeeklyBackupRunsWhenItsDriveComesBack() async throws {
        let drive = folder.appendingPathComponent("drive")
        let unplugged = folder.appendingPathComponent("unplugged")
        let plan = try await makeWeeklyPlan(on: drive)
        try FileManager.default.moveItem(at: drive, to: unplugged)

        state.runBackup(plan)
        try await waitUntilIdle()
        let failed = try XCTUnwrap(state.plans[0].lastRun)
        XCTAssertFalse(failed.success)
        XCTAssertEqual(failed.failedAttempts, 1)
        XCTAssertLessThan(SchedulePolicy.nextRun(for: state.plans[0]), Date().addingTimeInterval(3600))

        // Some other drive: not this plan's business.
        state.volumeMounted(at: "/Volumes/Somewhere Else")
        XCTAssertFalse(state.isResticBusy)

        try FileManager.default.moveItem(at: unplugged, to: drive)
        state.volumeMounted(at: drive.path)
        XCTAssertTrue(state.isResticBusy)
        try await waitUntilIdle()
        let retried = try XCTUnwrap(state.plans[0].lastRun)
        XCTAssertTrue(retried.success, retried.errorMessage ?? "")
        XCTAssertNil(retried.retryAt)

        // Nothing left to retry: plugging the drive in again starts nothing.
        state.volumeMounted(at: drive.path)
        XCTAssertFalse(state.isResticBusy)
    }

    func testRepeatedFailuresStayOutOfTheHistory() async throws {
        let drive = folder.appendingPathComponent("drive")
        let plan = try await makeWeeklyPlan(on: drive)
        try FileManager.default.removeItem(at: drive)

        for _ in 0..<3 {
            state.runBackup(plan)
            try await waitUntilIdle()
        }
        XCTAssertEqual(state.plans[0].lastRun?.failedAttempts, 3)
        let history = try await RunHistoryStore(directory: folder.appendingPathComponent("store")).history(for: plan.id)
        XCTAssertEqual(history.count, 1)
    }

    // MARK: - Helpers

    private func makeWeeklyPlan(on drive: URL) async throws -> BackupPlan {
        let restic = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Vendor/restic/restic")
        guard FileManager.default.isExecutableFile(atPath: restic.path) else {
            XCTFail("No restic at \(restic.path). Run make restic (make test-app does).")
            throw CocoaError(.fileNoSuchFile)
        }
        let source = folder.appendingPathComponent("source")
        for url in [source, drive] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data("hello".utf8).write(to: source.appendingPathComponent("note.txt"))

        let keychain = InMemoryKeychain()
        state = AppState(bootstraps: false, keychain: keychain, storeDirectory: folder.appendingPathComponent("store"))
        state.resticBinaryURL = restic
        let plan = BackupPlan(
            name: "Weekly", sourcePaths: [source.path],
            destination: .local(path: drive.appendingPathComponent("repository").path),
            schedule: .weekly(weekday: 1, hour: 21, minute: 0), checkCadence: .off
        )
        let password = "correct horse battery staple"
        try keychain.setSecret(password, account: KeychainAccount.repositoryPassword(planID: plan.id))
        _ = try await ResticRunner(binaryURL: restic).run(
            .initRepository, destination: plan.destination,
            credentials: RepoCredentials(repositoryPassword: password), decoding: ResticInitResult.self
        )
        state.plans = [plan]
        return plan
    }

    private func waitUntilIdle() async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while state.installMustWait {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
