import XCTest
@testable import KeelhavenCore

final class FullestSnapshotTests: XCTestCase {
    private func run(_ id: String?, success: Bool = false) -> BackupRunRecord {
        BackupRunRecord(date: Date(), success: success, snapshotID: id)
    }

    private func updated(
        after run: BackupRunRecord, unreadable: [String]?,
        current: FullestSnapshot? = nil, history: [BackupRunRecord] = []
    ) -> FullestSnapshot? {
        FullestSnapshot.updated(after: run, unreadable: unreadable, current: current, history: history)
    }

    // MARK: - Which snapshot

    func testACompleteRunAlwaysTakesOver() {
        let old = FullestSnapshot(snapshotID: "old", unreadablePaths: ["a"])
        XCTAssertEqual(updated(after: run("new", success: true), unreadable: [], current: old), FullestSnapshot(snapshotID: "new"))
    }

    func testARunThatLacksMoreDoesNotTakeOver() {
        let complete = FullestSnapshot(snapshotID: "complete")
        XCTAssertEqual(updated(after: run("new"), unreadable: ["a"], current: complete), complete)

        // As many paths, but other ones.
        let lacksA = FullestSnapshot(snapshotID: "old", unreadablePaths: ["a"])
        XCTAssertEqual(updated(after: run("new"), unreadable: ["b"], current: lacksA), lacksA)
    }

    /// A file that can never be read must not hold an old snapshot forever.
    func testARunThatLacksTheSameTakesOver() {
        let old = FullestSnapshot(snapshotID: "old", unreadablePaths: ["a", "b"])
        XCTAssertEqual(
            updated(after: run("new"), unreadable: ["b"], current: old),
            FullestSnapshot(snapshotID: "new", unreadablePaths: ["b"])
        )
    }

    func testUnknownGapsNeverTakeOver() {
        let old = FullestSnapshot(snapshotID: "old", unreadablePaths: ["a"])
        XCTAssertEqual(updated(after: run("new"), unreadable: nil, current: old), old)
        XCTAssertEqual(updated(after: run("first"), unreadable: nil), FullestSnapshot(snapshotID: "first"))
    }

    // MARK: - From the history

    func testAnOlderPlanStartsFromItsLastCompleteRun() {
        let history = [run("one", success: true), run("two", success: true), run("three")]
        XCTAssertEqual(updated(after: run("new"), unreadable: ["a"], history: history), FullestSnapshot(snapshotID: "two"))
    }

    /// `--skip-if-unchanged` stored nothing: the newest snapshot is the one
    /// this run matched.
    func testAnUnchangedRunCountsForTheNewestSnapshot() {
        let current = FullestSnapshot(snapshotID: "one")
        let history = [run("one", success: true), run("two"), run(nil)]
        XCTAssertEqual(
            updated(after: run(nil, success: true), unreadable: [], current: current, history: history),
            FullestSnapshot(snapshotID: "two")
        )
        XCTAssertNil(updated(after: run(nil, success: true), unreadable: []))
    }

    // MARK: - What a run could not read

    func testKnowsWhenTheListOfPathsIsNotTheWholeStory() {
        func known(_ paths: [String], total: Int, sources: [String] = [NSTemporaryDirectory()]) -> [String]? {
            FullestSnapshot.knownUnreadable(paths: paths, total: total, sources: sources)
        }
        XCTAssertEqual(known(["a"], total: 1), ["a"])
        XCTAssertNil(known(["a"], total: 2), "the list is capped")
        XCTAssertNil(known([], total: 0), "restic named nothing")
        XCTAssertNil(known(["a"], total: 1, sources: ["/no/such/folder"]))
    }

    // MARK: - What retention spares

    func testRetentionSparesItOnlyWhenTheNewestLacksSomething() {
        var plan = BackupPlan(
            name: "Plan", sourcePaths: [], destination: .rest(RESTConfig(url: "")), schedule: .hourly
        )
        XCTAssertNil(plan.snapshotRetentionMustKeep)
        plan.fullestSnapshot = FullestSnapshot(snapshotID: "full")
        plan.lastRun = run("newest")
        XCTAssertEqual(plan.snapshotRetentionMustKeep, "full")
        plan.lastRun = run("full")
        XCTAssertNil(plan.snapshotRetentionMustKeep)
        plan.lastRun = run("newest", success: true)
        XCTAssertNil(plan.snapshotRetentionMustKeep)
    }

    func testSurvivesARoundTripWithItsPlan() throws {
        let plan = BackupPlan(
            name: "Plan", sourcePaths: [], destination: .rest(RESTConfig(url: "")), schedule: .hourly,
            fullestSnapshot: FullestSnapshot(snapshotID: "full", unreadablePaths: ["a"])
        )
        let decoded = try JSONDecoder().decode(BackupPlan.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(decoded.fullestSnapshot, plan.fullestSnapshot)
    }
}
