import Foundation
import Sparkle

/// In-app updates through Sparkle (issue #111), reading the signed feed at
/// keelhaven.app/appcast.xml once a day.
///
/// Every install is asked for (`SUAllowsAutomaticUpdates` is off): releases
/// are ad-hoc signed, so macOS treats each version as a new app and takes
/// Full Disk Access away from it. An update nobody saw would leave backups
/// quietly missing files. A found update shows as a row in the menu bar
/// panel instead of a window popping up over whatever the user is doing.
///
/// Sparkle checks each download against the EdDSA key in Info.plist
/// (`SUPublicEDKey`), and the feed itself too (`SURequireSignedFeed`), so a
/// compromised website cannot ship code. That key, not an Apple certificate,
/// is what makes an update trusted here.
///
/// Sparkle calls every delegate method below on the main thread.
@MainActor
final class Updater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private weak var appState: AppState?
    private var controller: SPUStandardUpdaterController?
    /// Sparkle's go-ahead for an install held back while restic runs.
    private var pendingInstall: (() -> Void)?

    /// Tests pass `false`, so the test run never reads the real feed.
    init(appState: AppState, startsChecking: Bool = true) {
        self.appState = appState
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: startsChecking,
            updaterDelegate: self,
            userDriverDelegate: self
        )
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    // MARK: - Showing a found update

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// A scheduled check that finds something only lights up the panel row;
    /// the row's click brings Sparkle's window up (`checkForUpdates`).
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        MainActor.assumeIsolated {
            appState?.availableUpdateVersion = update.displayVersionString
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated {
            // A held install keeps its row: it says why nothing happened yet.
            guard pendingInstall == nil else { return }
            appState?.availableUpdateVersion = nil
        }
    }

    // MARK: - Never while restic runs

    /// Installing quits Keelhaven, which would leave a restic process
    /// running with nobody to record its result, or hold a repository lock
    /// open. Wait for it to finish instead: any restic, not only a backup,
    /// and the check or retention pass chained onto one too
    /// (`AppState.installMustWait`).
    nonisolated func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        MainActor.assumeIsolated {
            guard let appState, appState.installMustWait else { return false }
            pendingInstall = installHandler
            appState.updateWaitsForRestic = true
            installWhenResticIsIdle()
            return true
        }
    }

    private func installWhenResticIsIdle() {
        guard let appState, let install = pendingInstall else { return }
        guard appState.installMustWait else {
            pendingInstall = nil
            appState.updateWaitsForRestic = false
            install()
            return
        }
        withObservationTracking {
            _ = appState.installMustWait
        } onChange: {
            // onChange fires before the new value is stored: look again on
            // the next turn, when it is.
            Task { @MainActor [weak self] in
                self?.installWhenResticIsIdle()
            }
        }
    }
}
