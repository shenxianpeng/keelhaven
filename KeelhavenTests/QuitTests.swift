import AppKit
import KeelhavenCore
import XCTest

/// Quitting in the middle of a backup. restic used to be left running, was
/// killed at its next line of output for writing to a pipe nobody read, and
/// left its lock in the repository. Every check and retention pass after
/// that was blocked until someone found Unlock Repository.
@MainActor
final class QuitTests: RealResticTestCase {
    override func tearDown() async throws {
        AppDelegate.appState = nil
        try await super.tearDown()
    }

    func testQuittingStopsABackupAndLeavesNoLockBehind() async throws {
        let drive = folder.appendingPathComponent("drive")
        let plan = try await makeWeeklyPlan(on: drive)
        let locks = drive.appendingPathComponent("repository/locks")
        // More than restic gets through before it is stopped: 20 GB that
        // take up no room on the disk.
        let big = URL(fileURLWithPath: plan.sourcePaths[0]).appendingPathComponent("big")
        XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 20 << 30)
        try handle.close()

        state.runBackup(plan)
        addTeardownBlock { @MainActor in
            // Only when the test failed is there still a backup to stop.
            self.state.stopBackup(plan)
            try await self.waitUntilIdle()
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while lockCount(in: locks) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(lockCount(in: locks), 1, "the backup never took its lock")

        let delegate = AppDelegate()
        AppDelegate.appState = state
        let mayQuit = expectation(description: "quitting may go ahead")
        delegate.replyToShouldTerminate = { goAhead in
            XCTAssertTrue(goAhead)
            mayQuit.fulfill()
        }
        guard delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater else {
            return XCTFail("Keelhaven quit at once and left restic running")
        }
        await fulfillment(of: [mayQuit], timeout: 30)

        XCTAssertEqual(lockCount(in: locks), 0, "restic left its lock in the repository")
        try await waitUntilIdle()
        // Not a failed run: nothing is written down, so the backup is due
        // again at the next launch.
        XCTAssertNil(state.plans[0].lastRun)
        XCTAssertTrue(SchedulePolicy.isDue(state.plans[0], now: Date()))
        XCTAssertEqual(state.runStates[plan.id], .idle)
    }

    func testQuittingWithNoResticRunningDoesNotWait() async throws {
        _ = try await makeWeeklyPlan(on: folder.appendingPathComponent("drive"))
        AppDelegate.appState = state
        XCTAssertEqual(AppDelegate().applicationShouldTerminate(NSApplication.shared), .terminateNow)
    }

    /// The check chained onto a backup must not start while Keelhaven quits:
    /// it would be left running like the backup was.
    func testNoResticStartsOnceKeelhavenIsQuitting() async throws {
        let plan = try await makeWeeklyPlan(on: folder.appendingPathComponent("drive"))
        XCTAssertNil(state.prepareToQuit())

        state.runBackup(plan)
        try await waitUntilIdle()
        XCTAssertNil(state.plans[0].lastRun)

        state.runCheck(plan)
        try await waitUntilIdle()
        XCTAssertNil(state.plans[0].lastCheck)
    }

    private func lockCount(in locks: URL) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: locks.path)) ?? []).count
    }
}
