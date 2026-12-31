import AppKit

/// Opens a modal dialog that a task asked for.
///
/// `NSAlert.runModal()` returns when the dialog is closed. Called from a task
/// on the main actor, it keeps every other main-actor task waiting until
/// then: the scheduler's tick, a running backup's progress, the end of a
/// run. The dialog has an event loop of its own, but the main actor's tasks
/// arrive on the main queue, and the queue does not start the next one
/// while the task that opened the dialog has not returned. A preview result
/// left open overnight held up every scheduled backup.
///
/// So the task hands the dialog to the run loop and returns. The run loop
/// is not the queue: while a dialog it opened is up, the queue is served
/// as usual.
enum ModalDialog {
    @MainActor
    static func presentOutsideTask(_ present: @escaping @MainActor () -> Void) {
        RunLoop.main.perform {
            MainActor.assumeIsolated { present() }
        }
    }
}
