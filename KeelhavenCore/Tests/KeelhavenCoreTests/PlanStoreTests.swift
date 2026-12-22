import XCTest
@testable import KeelhavenCore

final class PlanStorePersistenceTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeelhavenTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testLoadFromEmptyDirectoryReturnsNoPlans() async throws {
        let store = PlanStore(directory: directory)
        let plans = try await store.load()
        XCTAssertEqual(plans, [])
    }

    func testSaveAndLoadRoundTrip() async throws {
        let store = PlanStore(directory: directory)
        let plan = BackupPlan(
            name: "Documents",
            sourcePaths: ["/Users/me/Documents"],
            destination: .local(path: "/Volumes/Backup/repo"),
            schedule: .daily(hour: 21, minute: 0),
            createdAt: Date(timeIntervalSince1970: 1_755_200_000)
        )
        try await store.save([plan])

        let reloaded = PlanStore(directory: directory)
        let plans = try await reloaded.load()
        XCTAssertEqual(plans, [plan])
    }

    func testSaveOverwritesPreviousContents() async throws {
        let store = PlanStore(directory: directory)
        let first = BackupPlan(
            name: "First",
            sourcePaths: ["/a"],
            destination: .local(path: "/repo1"),
            schedule: .hourly,
            createdAt: Date(timeIntervalSince1970: 1_755_200_000)
        )
        try await store.save([first])
        try await store.save([])
        let plans = try await store.load()
        XCTAssertEqual(plans, [])
    }

    // MARK: - Plans that cannot be read

    /// A schedule from some later version must not take the other plans down
    /// with it, and saving must not drop it.
    func testKeepsAPlanItCannotRead() async throws {
        let readable = makePlan("Documents")
        try await write(plans: [readable, makePlan("Photos")]) { entries in
            entries[1]["schedule"] = ["monthly": ["day": 1, "share": 0.1]]
        }
        let before = try storedPlans()[1]

        let store = PlanStore(directory: directory)
        let loaded = try await store.load()
        XCTAssertEqual(loaded, [readable])
        let names = await store.unreadablePlanNames
        XCTAssertEqual(names, ["Photos"])

        let added = makePlan("Music")
        try await store.save(loaded + [added])

        let reloaded = PlanStore(directory: directory)
        let plans = try await reloaded.load()
        XCTAssertEqual(plans, [readable, added])
        let after = try XCTUnwrap(storedPlans().last)
        XCTAssertEqual(after as NSDictionary, before as NSDictionary)
    }

    func testCountsAPlanWithNoReadableName() async throws {
        try write("[42]")
        let store = PlanStore(directory: directory)
        let plans = try await store.load()
        XCTAssertEqual(plans, [])
        let count = await store.unreadablePlanCount
        let names = await store.unreadablePlanNames
        XCTAssertEqual(count, 1)
        XCTAssertEqual(names, [])
    }

    func testRenamesAFileItCannotReadInsteadOfReplacingIt() async throws {
        // Cut short, valid JSON that is not a list, and an empty file.
        let contents = ["[{\"name\": \"Docu", "{}", ""]
        for content in contents {
            try write(content)
            let store = PlanStore(directory: directory)
            do {
                _ = try await store.load()
                XCTFail("loaded \(content)")
            } catch {
                let count = await store.unreadablePlanCount
                XCTAssertEqual(count, 0)
            }
            let plan = makePlan("New")
            try await store.save([plan])
            try await store.save([plan])
            let plans = try await PlanStore(directory: directory).load()
            XCTAssertEqual(plans, [plan])
        }
        let kept = try ["plans-unreadable.json", "plans-unreadable-2.json", "plans-unreadable-3.json"].map {
            try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8)
        }
        XCTAssertEqual(kept, contents)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 4)
    }

    func testSavingWithoutLoadingFirstKeepsWhatCannotBeRead() async throws {
        try write("not json")
        try await PlanStore(directory: directory).save([])
        XCTAssertEqual(
            try String(contentsOf: directory.appendingPathComponent("plans-unreadable.json"), encoding: .utf8),
            "not json"
        )
    }

    private func makePlan(_ name: String) -> BackupPlan {
        BackupPlan(
            name: name, sourcePaths: ["/Users/me/\(name)"], destination: .local(path: "/Volumes/Backup/\(name)"),
            schedule: .hourly, createdAt: Date(timeIntervalSince1970: 1_755_200_000)
        )
    }

    private var planFile: URL { directory.appendingPathComponent("plans.json") }

    private func write(_ content: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: planFile)
    }

    /// Saves real plans, then edits their JSON.
    private func write(plans: [BackupPlan], edit: (inout [[String: Any]]) -> Void) async throws {
        try await PlanStore(directory: directory).save(plans)
        var entries = try storedPlans()
        edit(&entries)
        try JSONSerialization.data(withJSONObject: entries).write(to: planFile)
    }

    private func storedPlans() throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: planFile)) as? [[String: Any]])
    }

    func testRunHistoryAppendAndCap() async throws {
        let store = RunHistoryStore(directory: directory)
        let planID = UUID()
        let base = Date(timeIntervalSince1970: 1_755_200_000)

        for index in 0..<(RunHistoryStore.maxRecordsPerPlan + 5) {
            let record = BackupRunRecord(date: base.addingTimeInterval(Double(index)), success: true)
            try await store.append(record, planID: planID)
        }

        let history = try await store.history(for: planID)
        XCTAssertEqual(history.count, RunHistoryStore.maxRecordsPerPlan)
        // Oldest entries were dropped; the newest survives.
        XCTAssertEqual(history.last?.date, base.addingTimeInterval(Double(RunHistoryStore.maxRecordsPerPlan + 4)))
    }
}
