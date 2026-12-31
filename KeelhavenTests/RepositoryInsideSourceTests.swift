import KeelhavenCore
import XCTest

/// A plan never backs up the folder its own backup is stored in. Each run
/// would store the repository inside itself, and it would grow by about its
/// own size every time.
@MainActor
final class RepositoryInsideSourceTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RepositoryInsideSourceTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makePlan(destination: Destination = .local(path: "/Users/me/Documents/Backup")) -> BackupPlan {
        BackupPlan(
            name: "Pictures", sourcePaths: ["/Users/me/Pictures"],
            destination: destination, schedule: .hourly
        )
    }

    // MARK: - Edit Plan

    func testEditPlanCannotSaveAFolderThatHoldsTheRepository() {
        let model = EditPlanModel()
        model.load(from: makePlan())
        XCTAssertTrue(model.isValid)

        model.sourcePaths.append("/Users/me/Documents")
        XCTAssertFalse(model.isValid)

        model.sourcePaths.removeAll { $0 == "/Users/me/Documents" }
        XCTAssertTrue(model.isValid)
    }

    func testEditPlanCannotSaveTheRepositoryFolderItself() {
        let model = EditPlanModel()
        model.load(from: makePlan())
        model.sourcePaths.append("/Users/me/Documents/Backup")
        XCTAssertFalse(model.isValid)
    }

    func testEditPlanAcceptsFoldersBesideTheRepository() {
        let model = EditPlanModel()
        model.load(from: makePlan())
        // Inside the repository's parent, and a name that only starts the same.
        model.sourcePaths += ["/Users/me/Documents/Letters", "/Users/me/Documents/Backup-old", "/Users/me/Doc"]
        XCTAssertTrue(model.isValid)
    }

    func testEditPlanAcceptsAnyFolderWhenTheRepositoryIsNotOnThisMac() {
        let model = EditPlanModel()
        model.load(from: makePlan(destination: .rest(RESTConfig(url: "https://backup.example.com/me", username: ""))))
        model.sourcePaths.append("/")
        XCTAssertTrue(model.isValid)
    }

    /// The window's Save button is not the only caller.
    func testSavingLeavesThePlanAloneWhenAFolderHoldsTheRepository() {
        let state = AppState(bootstraps: false, keychain: InMemoryKeychain(), storeDirectory: folder)
        let plan = makePlan()
        state.plans = [plan]

        save(state, plan, name: "Renamed", sourcePaths: ["/Users/me/Pictures", "/Users/me/Documents"])
        XCTAssertEqual(state.plans[0].sourcePaths, ["/Users/me/Pictures"])
        XCTAssertEqual(state.plans[0].name, "Pictures")

        save(state, plan, name: "Renamed", sourcePaths: ["/Users/me/Pictures", "/Users/me/Music"])
        XCTAssertEqual(state.plans[0].sourcePaths, ["/Users/me/Pictures", "/Users/me/Music"])
        XCTAssertEqual(state.plans[0].name, "Renamed")
    }

    private func save(_ state: AppState, _ plan: BackupPlan, name: String, sourcePaths: [String]) {
        state.updatePlan(
            id: plan.id, name: name, sourcePaths: sourcePaths,
            excludePatterns: plan.excludePatterns, schedule: plan.schedule,
            checkCadence: plan.checkCadence, retention: plan.retention,
            performance: plan.performance, backupOptions: plan.backupOptions,
            sftpIdentityFile: nil
        )
    }

    // MARK: - New plan

    /// The wizard asked first; it and Edit Plan now ask the same question.
    func testTheWizardRefusesADestinationInsideAFolder() {
        let model = WizardModel()
        model.sourcePaths = ["/Users/me/Documents"]
        model.destinationType = .local

        model.localPath = "/Users/me/Documents/Backup"
        XCTAssertTrue(model.localDestinationInsideSource)
        XCTAssertTrue(model.destinationHasConflict)

        model.localPath = "/Users/me/Documents"
        XCTAssertTrue(model.localDestinationInsideSource)

        model.localPath = "/Users/me/Documents-backup"
        XCTAssertFalse(model.localDestinationInsideSource)

        model.localPath = ""
        XCTAssertFalse(model.localDestinationInsideSource)

        model.localPath = "/Users/me/Documents/Backup"
        model.destinationType = .sftp
        XCTAssertFalse(model.localDestinationInsideSource)
    }
}
