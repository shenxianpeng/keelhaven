import KeelhavenCore
import XCTest

/// A backup that could not read every file still stores what it could, and
/// the due check and retention pass still follow it.
@MainActor
final class PartialBackupTests: RealResticTestCase {
    func testChecksAndCleansUpWithoutDeletingTheLastCompleteSnapshot() async throws {
        let plan = try await makeWeeklyPlan(on: folder.appendingPathComponent("drive"))
        let locked = URL(fileURLWithPath: plan.sourcePaths[0]).appendingPathComponent("locked.txt")
        try Data("secret".utf8).write(to: locked)
        try await backUp()
        let complete = try XCTUnwrap(state.plans[0].lastRun?.snapshotID)

        try setPermissions(0o000, of: locked)
        state.plans[0].createdAt = Date().addingTimeInterval(-30 * 86400)
        state.plans[0].checkCadence = .weekly
        state.plans[0].retention = .lastN(1)

        // Twice, so that "keep the last one" has an incomplete one to remove.
        for _ in 0..<2 {
            state.plans[0].lastPrune = nil
            try await backUp()
            let partial = state.plans[0]
            XCTAssertEqual(partial.lastRun?.success, false)
            XCTAssertEqual(partial.lastCheck?.success, true, partial.lastCheck?.errorMessage ?? "no check")
            XCTAssertEqual(partial.lastPrune?.success, true, partial.lastPrune?.errorMessage ?? "no cleanup")
            guard case .failedUnreadable = state.runStates[plan.id] else {
                return XCTFail("the row must still say that files are missing")
            }
            let kept = try await snapshotIDs()
            XCTAssertEqual(kept, [complete, try XCTUnwrap(partial.lastRun?.snapshotID)])
        }

        // Readable again: the newest is complete, so the old one may go.
        try setPermissions(0o600, of: locked)
        state.plans[0].lastPrune = nil
        try await backUp()
        XCTAssertEqual(state.plans[0].lastRun?.success, true, state.plans[0].lastRun?.errorMessage ?? "")
        let kept = try await snapshotIDs()
        XCTAssertEqual(kept, [try XCTUnwrap(state.plans[0].lastRun?.snapshotID)])
    }

    private func backUp() async throws {
        state.runBackup(state.plans[0])
        try await waitUntilIdle()
    }

    private func setPermissions(_ mode: Int, of url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    private func snapshotIDs() async throws -> Set<String> {
        let plan = state.plans[0]
        let snapshots = try await ResticRunner(binaryURL: XCTUnwrap(state.resticBinaryURL)).run(
            .snapshots, destination: plan.destination,
            credentials: state.restoreCredentials(for: plan), decoding: [ResticSnapshot].self
        )
        return Set(snapshots.map(\.id))
    }
}
