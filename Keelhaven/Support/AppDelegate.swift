import AppKit

/// A menu-bar-only app gives zero visible feedback when double-clicked while
/// already running. The delegate can't see AppState or open SwiftUI windows,
/// so it forwards the event; MenuBarLabelView decides what to show.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The state whose restic processes quitting stops first. It registers
    /// itself here, since the delegate has no other way to reach it.
    static weak var appState: AppState?

    /// Tells AppKit that quitting can go ahead. A test replaces it, because
    /// there nothing is quitting.
    var replyToShouldTerminate: @MainActor @Sendable (Bool) -> Void = {
        NSApp.reply(toApplicationShouldTerminate: $0)
    }

    /// Quitting waits for restic to remove its locks and exit, which usually
    /// takes two seconds (`AppState.prepareToQuit`).
    func applicationShouldTerminate(_ _: NSApplication) -> NSApplication.TerminateReply {
        guard let resticIsGone = Self.appState?.prepareToQuit() else { return .terminateNow }
        let reply = replyToShouldTerminate
        Task.detached {
            await resticIsGone.value
            // Handed to the run loop itself, in every mode. AppKit waits
            // for the answer in a mode of its own, and the main queue can
            // be held up by a modal dialog.
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated { reply(true) }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        return .terminateLater
    }

    func applicationDidFinishLaunching(_ _: Notification) {
        // About and Welcome read NSApp.applicationIconImage, which resolves
        // through the system icon cache — and this bundle shipped many builds
        // *without* an icon, so the cache serves the generic one even though
        // Assets.car now has the real icon (issue #36). Loading it from our
        // own asset catalog sidesteps the cache entirely.
        if let icon = NSImage(named: "AppIcon") {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationShouldHandleReopen(
        _ _: NSApplication,
        hasVisibleWindows _: Bool
    ) -> Bool {
        NotificationCenter.default.post(name: .keelhavenReopen, object: nil)
        return false
    }
}
