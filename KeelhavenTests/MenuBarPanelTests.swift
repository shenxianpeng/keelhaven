import AppKit
import KeelhavenCore
import SwiftUI
import XCTest

/// The menu bar panel must stay exactly as tall as its content, with its top
/// edge where it was (#105).
///
/// SwiftUI only gets this wrong in a build made with an older SDK than the
/// one on most developers' Macs, so a local build can look fine while the
/// release is broken. These tests do not depend on that: the real
/// `MenuBarView` sits in a window that never follows its content by itself
/// (`sizingOptions = []`), which is the bug, on every SDK.
@MainActor
final class MenuBarPanelTests: XCTestCase {
    /// Right under the menu bar, like the real panel. Read from the screen:
    /// AppKit pushes a window that starts any higher back down to here.
    private var top: CGFloat = 0

    private var state: AppState!
    private var window: NSWindow!
    /// A second copy of the panel, in no window, that only reports how tall
    /// the content wants to be.
    private var reference: NSHostingView<AnyView>!

    override func setUp() async throws {
        top = try XCTUnwrap(NSScreen.main, "these tests need a screen").visibleFrame.maxY
        state = AppState(bootstraps: false)
        state.resticBinaryURL = URL(fileURLWithPath: "/usr/bin/false")
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
        reference = nil
        state = nil
    }

    // MARK: - Opening

    func testPanelOpenedTooShortGrowsToItsContent() {
        showPlans(1)
        openPanel(height: 100)
        assertFits()
    }

    func testPanelOpenedTooTallShrinksToItsContent() {
        showPlans(1)
        openPanel(height: 800)
        assertFits()
    }

    // MARK: - Content that comes and goes

    /// What the reporter saw: the cleanup warning clears after a backup.
    func testPanelShrinksWhenTheCleanupWarningClears() {
        var plan = makePlan("Documents")
        plan.retention = .month
        plan.lastPrune = PruneRunRecord(date: Date(), success: false, errorMessage: "repository is locked", blockedByLock: true)
        show([plan])
        openPanel()
        let withWarning = window.frame.height

        state.plans[0].lastPrune = PruneRunRecord(date: Date(), success: true)
        assertFits()
        XCTAssertLessThan(window.frame.height, withWarning)
    }

    /// Every state a row can be in, each followed by a return to idle.
    func testPanelFollowsEveryRunState() {
        showPlans(1)
        openPanel()
        assertFits()
        let idle = window.frame.height
        let long = String(repeating: "Fatal: unable to open config file: connection reset by peer. ", count: 5)
        let states: [PlanRunState] = [
            .running(progress: 0.4, bytesDone: 1_000),
            .running(progress: nil, bytesDone: 1_000),
            .running(progress: nil, bytesDone: nil),
            .checking,
            .previewing(progress: 0.4),
            .previewing(progress: nil),
            .pruning,
            .unlocking,
            .succeeded(Date()),
            .failed(long),
            .failedLocked(long),
            .failedUnreadable(paths: ["/tmp/a", "/tmp/b"], totalUnreadable: 9, message: long),
        ]
        for runState in states {
            state.runStates[state.plans[0].id] = runState
            assertFits("\(runState)")
            state.runStates[state.plans[0].id] = .idle
            assertFits("idle after \(runState)")
            XCTAssertEqual(window.frame.height, idle, "idle after \(runState)")
        }
    }

    func testPanelShrinksWhenTheStartupErrorClears() {
        showPlans(1)
        openPanel()
        let quiet = window.frame.height

        state.startupError = "Keelhaven needs restic 0.19.0 or newer. Update it with: brew upgrade restic"
        assertFits()
        XCTAssertGreaterThan(window.frame.height, quiet)

        state.startupError = nil
        assertFits()
        XCTAssertEqual(window.frame.height, quiet)
    }

    func testPanelFollowsThePlanList() {
        showPlans(1)
        openPanel()
        let one = window.frame.height

        showPlans(7)
        assertFits("seven plans")
        let seven = window.frame.height
        XCTAssertGreaterThan(seven, one)

        // The list scrolls past its cap, so more plans add no height.
        showPlans(20)
        assertFits("twenty plans")
        XCTAssertEqual(window.frame.height, seven)

        showPlans(0)
        assertFits("no plans")
        XCTAssertLessThan(window.frame.height, seven)

        showPlans(1)
        assertFits("one plan again")
        XCTAssertEqual(window.frame.height, one)
    }

    // MARK: - Timing

    func testPanelFitsWhenContentShrankWhileItWasClosed() {
        showPlans(1)
        state.runStates[state.plans[0].id] = .failedLocked("locked")
        openPanel()

        window.orderOut(nil)
        settle()
        state.runStates[state.plans[0].id] = .idle
        settle()
        window.orderFrontRegardless()
        assertFits()
    }

    func testPanelFitsAfterManyQuickChanges() {
        showPlans(1)
        openPanel()
        let idle = window.frame.height
        for index in 0..<30 {
            state.runStates[state.plans[0].id] = index.isMultiple(of: 2) ? .failedLocked("locked") : .idle
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        assertFits()
        XCTAssertEqual(window.frame.height, idle)
    }

    // MARK: - Helpers

    private func makePlan(_ name: String) -> BackupPlan {
        BackupPlan(name: name, sourcePaths: ["/tmp"], destination: .local(path: "/Volumes/Backup"), schedule: .hourly)
    }

    private func show(_ plans: [BackupPlan]) {
        state.runStates = [:]
        state.plans = plans
    }

    private func showPlans(_ count: Int) {
        show((0..<count).map { makePlan("Plan \($0)") })
    }

    private func openPanel(height: CGFloat = 400) {
        let panel = AnyView(MenuBarView().environment(state))
        reference = NSHostingView(rootView: panel)
        let host = NSHostingView(rootView: panel)
        host.sizingOptions = []
        window = NSWindow(
            contentRect: NSRect(x: 0, y: top - height, width: 340, height: height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFrontRegardless()
        settle()
    }

    /// SwiftUI needs a few turns of the run loop: the plan list first reports
    /// its height, and only then does the panel lay out at its final size.
    private func settle() {
        reference.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    }

    private func assertFits(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        settle()
        XCTAssertGreaterThan(reference.fittingSize.height, 200, "the reference is not laid out", file: file, line: line)
        XCTAssertEqual(window.frame.height, reference.fittingSize.height, accuracy: 1, "height: \(message)", file: file, line: line)
        XCTAssertEqual(window.frame.maxY, top, "top edge: \(message)", file: file, line: line)
    }
}
