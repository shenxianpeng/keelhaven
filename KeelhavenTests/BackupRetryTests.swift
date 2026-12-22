import KeelhavenCore
import XCTest

/// A backup that fails because its drive is not there is tried again when the
/// drive is, instead of waiting for the plan's next slot. Runs the real restic
/// that `make test-app` vendors, against a repository in a temporary folder
/// that is moved away and back like an unplugged drive.
@MainActor
final class BackupRetryTests: RealResticTestCase {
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
}
