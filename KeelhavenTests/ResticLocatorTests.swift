import XCTest

/// Which restic the app runs. Whatever it is gets the repository password
/// and runs with Keelhaven's Full Disk Access, and any program running as
/// the user can write the app's defaults.
///
/// The answer differs between a debug and a release build, so `make
/// test-app` runs this class once as each.
final class ResticLocatorTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var planted: URL!

    override func setUpWithError() throws {
        suiteName = "ResticLocatorTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        planted = FileManager.default.temporaryDirectory
            .appendingPathComponent("planted-restic-\(UUID().uuidString)")
        try Data("#!/bin/sh\n".utf8).write(to: planted)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: planted.path)
        defaults.set(planted.path, forKey: ResticLocator.overrideDefaultsKey)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: planted)
    }

    func testOnlyADebugBuildRunsTheResticNamedInDefaults() {
        let located = ResticLocator.locate(defaults: defaults)
        #if DEBUG
        XCTAssertEqual(located?.path, planted.path)
        #else
        XCTAssertNotEqual(located?.path, planted.path)
        #endif
    }
}
