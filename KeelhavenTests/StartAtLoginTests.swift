import XCTest

/// The wizard offers to start Keelhaven at login. A login item that only
/// exists here stands in for the real one of whoever runs the tests.
@MainActor
final class StartAtLoginTests: XCTestCase {
    private final class FakeLoginItem {
        var isEnabled = false
        var refuses = false

        var service: LoginItemService {
            LoginItemService(
                isEnabled: { self.isEnabled },
                setEnabled: { enabled in
                    if self.refuses { throw CocoaError(.userCancelled) }
                    self.isEnabled = enabled
                }
            )
        }
    }

    func testIsTickedForTheFirstPlanOnly() {
        let model = WizardModel()
        model.offerStartAtLogin(alreadyOn: false, hasPlans: false)
        XCTAssertTrue(model.offersStartAtLogin)
        XCTAssertTrue(model.startsAtLogin)

        model.offerStartAtLogin(alreadyOn: false, hasPlans: true)
        XCTAssertTrue(model.offersStartAtLogin)
        XCTAssertFalse(model.startsAtLogin)

        model.offerStartAtLogin(alreadyOn: true, hasPlans: false)
        XCTAssertFalse(model.offersStartAtLogin)
        XCTAssertFalse(model.startsAtLogin)
    }

    func testFollowsWhatMacOSReports() {
        let item = FakeLoginItem()
        let state = AppState(bootstraps: false, loginItem: item.service)
        XCTAssertFalse(state.startsAtLogin)

        XCTAssertTrue(state.setStartsAtLogin(true))
        XCTAssertTrue(state.startsAtLogin)

        // Turned off in System Settings, where macOS then refuses the app.
        item.isEnabled = false
        item.refuses = true
        state.refreshStartsAtLogin()
        XCTAssertFalse(state.startsAtLogin)
        XCTAssertFalse(state.setStartsAtLogin(true))
        XCTAssertFalse(state.startsAtLogin)
    }
}
