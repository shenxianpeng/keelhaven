import Sparkle
import XCTest

/// Installing an update quits Keelhaven, so it must never happen while
/// restic runs: Sparkle's go-ahead is held until the run is over (#111).
@MainActor
final class UpdaterTests: XCTestCase {
    private var state: AppState!
    private var updater: Updater!
    /// Only an argument to the delegate call: never started.
    private let sparkle = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil
    ).updater

    override func setUp() async throws {
        state = AppState(bootstraps: false)
        updater = Updater(appState: state, startsChecking: false)
    }

    override func tearDown() async throws {
        updater = nil
        state = nil
    }

    private func askToInstall(_ onInstall: @escaping () -> Void) -> Bool {
        updater.updater(sparkle, shouldPostponeRelaunchForUpdate: .empty(), untilInvokingBlock: onInstall)
    }

    func testInstallsAtOnceWhenResticIsIdle() {
        var installed = 0
        XCTAssertFalse(askToInstall { installed += 1 })
        XCTAssertEqual(installed, 0, "Sparkle installs by itself when not postponed")
        XCTAssertFalse(state.updateWaitsForRestic)
    }

    func testWaitsForTheRunningResticThenInstallsOnce() async throws {
        let plan = UUID()
        state.runStates[plan] = .running(progress: nil, bytesDone: nil)
        var installed = 0

        XCTAssertTrue(askToInstall { installed += 1 })
        XCTAssertTrue(state.updateWaitsForRestic)

        // Still running: a change that leaves restic busy installs nothing.
        state.runStates[plan] = .running(progress: 0.5, bytesDone: 10)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(installed, 0)

        state.runStates[plan] = nil
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(installed, 1)
        XCTAssertFalse(state.updateWaitsForRestic)

        state.runStates[plan] = .running(progress: nil, bytesDone: nil)
        state.runStates[plan] = nil
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(installed, 1, "the go-ahead is used once")
    }
}
