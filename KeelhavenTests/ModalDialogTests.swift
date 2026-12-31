import AppKit
import XCTest

/// A dialog that a task opens must not stop the other main-actor tasks. A
/// backup that comes due is one of them, and nobody may be there to close
/// the dialog.
@MainActor
final class ModalDialogTests: XCTestCase {
    private var dialogIsOpen = false
    private var otherTaskRanWhileOpen = false

    func testOtherTasksRunWhileADialogATaskOpenedIsUp() async {
        let closed = expectation(description: "the dialog closed")
        Task { @MainActor in
            ModalDialog.presentOutsideTask {
                self.runDialogThatClosesWhenAnotherTaskRuns()
                closed.fulfill()
            }
        }
        await fulfillment(of: [closed], timeout: 30)
        XCTAssertTrue(otherTaskRanWhileOpen, "a main-actor task started while the dialog was open had to wait for it to close")
    }

    /// Stands in for `NSAlert.runModal()`: the same kind of event loop, on a
    /// window nobody has to click.
    private func runDialogThatClosesWhenAnotherTaskRuns() {
        let app = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        // The scheduler's tick, say.
        Task { @MainActor in
            guard self.dialogIsOpen else { return }
            self.otherTaskRanWhileOpen = true
            app.abortModal()
        }
        // The way out when that task is held up, which is the failure.
        let giveUp = Timer(timeInterval: 3, repeats: false) { _ in
            MainActor.assumeIsolated { app.abortModal() }
        }
        RunLoop.main.add(giveUp, forMode: .modalPanel)

        dialogIsOpen = true
        app.runModal(for: window)
        dialogIsOpen = false

        giveUp.invalidate()
        window.orderOut(nil)
    }
}
