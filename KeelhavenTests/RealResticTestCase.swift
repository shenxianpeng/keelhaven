import KeelhavenCore
import XCTest

/// Runs the real restic that `make test-app` vendors against a repository in a
/// temporary folder, with an AppState that keeps its keychain and plan files
/// there too.
@MainActor
class RealResticTestCase: XCTestCase {
    var folder: URL!
    var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Self.self)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        state = nil
        try? FileManager.default.removeItem(at: folder)
    }

    func makeWeeklyPlan(on drive: URL) async throws -> BackupPlan {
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
        // Its own list of restic processes: a test that quits stops them
        // for good.
        state = AppState(
            bootstraps: false, keychain: keychain, storeDirectory: folder.appendingPathComponent("store"),
            processes: ResticProcesses()
        )
        state.resticBinaryURL = restic
        let plan = BackupPlan(
            name: "Weekly", sourcePaths: [source.path],
            destination: .local(path: drive.appendingPathComponent("repository").path),
            schedule: .weekly(weekday: 1, hour: 21, minute: 0), checkCadence: .off
        )
        let password = UUID().uuidString
        try keychain.setSecret(password, account: KeychainAccount.repositoryPassword(planID: plan.id))
        _ = try await ResticRunner(binaryURL: restic).run(
            .initRepository, destination: plan.destination,
            credentials: RepoCredentials(repositoryPassword: password), decoding: ResticInitResult.self
        )
        state.plans = [plan]
        return plan
    }

    func waitUntilIdle() async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while state.installMustWait {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
