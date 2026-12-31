import KeelhavenCore
import XCTest

/// A repository that failed its check never looks healthy, however well the
/// backups into it go.
@MainActor
final class FailedCheckTests: RealResticTestCase {
    func testADamagedRepositoryStaysMarkedAfterTheNextBackup() async throws {
        let drive = folder.appendingPathComponent("drive")
        let plan = try await makeWeeklyPlan(on: drive)
        let big = URL(fileURLWithPath: plan.sourcePaths[0]).appendingPathComponent("big")
        try Data((0..<200_000).map { _ in UInt8.random(in: 0...255) }).write(to: big)
        try await backUp()
        XCTAssertEqual(state.menuBarIcon, .idle)

        // restic goes on backing up unchanged files into a repository that
        // has lost their data; only a check notices.
        try FileManager.default.removeItem(at: largestPack(in: drive.appendingPathComponent("repository/data")))
        state.plans[0].checkCadence = .weekly
        state.plans[0].createdAt = Date().addingTimeInterval(-30 * 86400)
        try await backUp()
        XCTAssertEqual(state.plans[0].lastCheck?.success, false)
        assertNeedsAttention("after the failed check")

        // The next check is a week away.
        try await backUp()
        assertNeedsAttention("after another backup")

        state.runStates = [:]
        assertNeedsAttention("after a relaunch")

        state.plans[0].lastCheck = CheckRunRecord(date: Date(), success: true)
        XCTAssertEqual(state.menuBarIcon, .idle)
    }

    /// Damage inside a pack, which the structure check alone does not see.
    func testDamagedDataFailsTheCheckAndIsReadAgain() async throws {
        let drive = folder.appendingPathComponent("drive")
        let plan = try await makeWeeklyPlan(on: drive)
        let big = URL(fileURLWithPath: plan.sourcePaths[0]).appendingPathComponent("big")
        try Data((0..<200_000).map { _ in UInt8.random(in: 0...255) }).write(to: big)
        try await backUp()

        let pack = try largestPack(in: drive.appendingPathComponent("repository/data"))
        let intact = try Data(contentsOf: pack)
        var broken = intact
        broken[1000] ^= 0xff
        try replace(pack, with: broken)
        try await verify()
        XCTAssertEqual(state.plans[0].lastCheck?.success, false)
        XCTAssertEqual(state.plans[0].lastCheck?.errorMessage?.contains("exit code"), false)
        XCTAssertEqual(state.plans[0].lastCheck?.damagedPacks, [try XCTUnwrap(UInt8(pack.lastPathComponent.prefix(2), radix: 16))])

        try replace(pack, with: intact)
        try await verify()
        XCTAssertEqual(state.plans[0].lastCheck?.success, true, state.plans[0].lastCheck?.errorMessage ?? "")
        XCTAssertNil(state.plans[0].lastCheck?.damagedPacks)
    }

    func testAFailedBackupStillShowsInTheMenuBarAfterARelaunch() {
        state = AppState(bootstraps: false)
        var plan = BackupPlan(
            name: "Documents", sourcePaths: ["/tmp"], destination: .local(path: "/Volumes/Backup"), schedule: .hourly
        )
        plan.lastRun = BackupRunRecord(date: Date(), success: false, errorMessage: "no such drive")
        state.plans = [plan]
        state.runStates = [plan.id: .idle]
        XCTAssertEqual(state.menuBarIcon, .symbol("exclamationmark.triangle"))
    }

    private func assertNeedsAttention(_ message: String, line: UInt = #line) {
        let plan = state.plans[0]
        XCTAssertEqual(plan.lastRun?.success, true, plan.lastRun?.errorMessage ?? message, line: line)
        XCTAssertEqual(plan.health(runState: state.runStates[plan.id] ?? .idle), .needsAttention, message, line: line)
        XCTAssertEqual(state.menuBarIcon, .symbol("exclamationmark.triangle"), message, line: line)
    }

    private func backUp() async throws {
        state.runBackup(state.plans[0])
        try await waitUntilIdle()
    }

    private func verify() async throws {
        state.runCheck(state.plans[0])
        try await waitUntilIdle()
    }

    /// restic makes its files read-only.
    private func replace(_ file: URL, with data: Data) throws {
        try FileManager.default.removeItem(at: file)
        try data.write(to: file)
    }

    private func largestPack(in data: URL) throws -> URL {
        let files = try FileManager.default.subpathsOfDirectory(atPath: data.path)
            .map { data.appendingPathComponent($0) }
            .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
        let largest = try files.max {
            try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                < $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        }
        return try XCTUnwrap(largest)
    }
}
