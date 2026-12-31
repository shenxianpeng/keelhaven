import XCTest
@testable import KeelhavenCore

final class CheckDataTests: XCTestCase {
    /// `Fixtures/check-damaged-packs.stderr.txt` is unmodified restic 0.19.1
    /// output for a repository with two damaged packs, 85e41c… and 2e74cb….
    func testFindsTheDamagedPacksInResticsMessage() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/check-damaged-packs.stderr.txt", withExtension: nil))
        let error = ResticError.classify(exitCode: 1, stderr: try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(CheckData.damagedPacks(in: error.localizedDescription), [0x85, 0x2e])
    }

    func testOtherFailuresNameNoDamagedPack() {
        let id = String(repeating: "ab", count: 32)
        XCTAssertEqual(CheckData.damagedPacks(in: "pack \(id): does not exist"), [])
        XCTAssertEqual(CheckData.damagedPacks(in: "download error: connection reset"), [])
    }

    func testReadsLessOverTheNetwork() {
        XCTAssertEqual(Destination.local(path: "/Volumes/Backup").checkSample, .sample(size: "5G"))
        XCTAssertEqual(Destination.rest(RESTConfig(url: "https://example.com")).checkSample, .sample(size: "1G"))
    }

    /// Records written before the field existed.
    func testARecordWithoutDamagedPacksStillLoads() throws {
        let record = try JSONDecoder().decode(CheckRunRecord.self, from: Data(#"{"date": 0, "success": false}"#.utf8))
        XCTAssertNil(record.damagedPacks)
    }
}
