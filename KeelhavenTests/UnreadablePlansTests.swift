import KeelhavenCore
import XCTest

/// Saved plans that cannot be read are reported, and creating a plan does
/// not wipe them.
@MainActor
final class UnreadablePlansTests: RealResticTestCase {
    private var store: URL { folder.appendingPathComponent("store") }
    private var planFile: URL { store.appendingPathComponent("plans.json") }

    func testCreatingAPlanKeepsAFileThatCannotBeRead() async throws {
        let damaged = "[{\"name\": \"Docu"
        try await load(damaged)

        XCTAssertNotNil(state.planLoadError)
        XCTAssertFalse(state.shouldOfferWelcome)
        XCTAssertEqual(state.menuBarIcon, .symbol("exclamationmark.triangle"))

        try await createPlan()
        let kept = try String(contentsOf: store.appendingPathComponent("plans-unreadable.json"), encoding: .utf8)
        XCTAssertEqual(kept, damaged)
        let saved = try await PlanStore(directory: store).load()
        XCTAssertEqual(saved.map(\.name), ["New"])
    }

    func testNamesThePlansItLeftOut() async throws {
        try await load("[{\"name\": \"Photos\", \"schedule\": {\"monthly\": {}}}]")

        XCTAssertEqual(state.planLoadError?.contains("Photos"), true, state.planLoadError ?? "no message")
        XCTAssertFalse(state.shouldOfferWelcome)

        try await createPlan()
        let reloaded = PlanStore(directory: store)
        let saved = try await reloaded.load()
        XCTAssertEqual(saved.map(\.name), ["New"])
        let unreadable = await reloaded.unreadablePlanNames
        XCTAssertEqual(unreadable, ["Photos"])
    }

    func testReportsNothingWhenThereAreNoPlans() async throws {
        try await load("[]")
        XCTAssertNil(state.planLoadError)
        XCTAssertTrue(state.shouldOfferWelcome)
        XCTAssertEqual(state.menuBarIcon, .idle)
    }

    /// The state from the base class, with this file as its saved plans.
    private func load(_ content: String) async throws {
        _ = try await makeWeeklyPlan(on: folder.appendingPathComponent("drive"))
        state.plans = []
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: planFile)
        await state.loadPlans()
    }

    private func createPlan() async throws {
        try await state.createPlan(from: PlanDraft(
            name: "New", sourcePaths: [folder.appendingPathComponent("source").path],
            destination: .local(path: folder.appendingPathComponent("new").path),
            schedule: .weekly(weekday: 1, hour: 21, minute: 0),
            firstBackupStartsOnCreation: false, password: UUID().uuidString
        ))
    }
}
