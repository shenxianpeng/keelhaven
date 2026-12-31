import XCTest

/// A test case with a folder of its own and small shell scripts standing in
/// for restic, so that how restic is run can be tested where there is none.
class FakeResticTestCase: XCTestCase {
    private(set) var workDirectory: URL!

    override func setUpWithError() throws {
        workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeelhavenFakeBinary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDirectory)
    }

    /// Writes an executable shell script standing in for restic.
    func fakeBinary(script: String) throws -> URL {
        let url = workDirectory.appendingPathComponent("fake-restic")
        try ("#!/bin/sh\n" + script + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}
