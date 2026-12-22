import Foundation
import ServiceManagement

/// Registers the app to start at login so scheduled backups actually happen.
/// A value rather than static functions, so tests can pass their own and
/// never change the login items of whoever runs them.
struct LoginItemService {
    var isEnabled: () -> Bool
    var setEnabled: (Bool) throws -> Void

    static let system = LoginItemService(
        isEnabled: { SMAppService.mainApp.status == .enabled },
        setEnabled: { enabled in
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        }
    )

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
