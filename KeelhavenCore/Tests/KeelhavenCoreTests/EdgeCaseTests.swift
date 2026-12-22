import XCTest
@testable import KeelhavenCore

final class ResticErrorDescriptionTests: XCTestCase {
    func testClassifyMapsExitCode11ToRepositoryLocked() {
        let error = ResticError.classify(exitCode: 11, stderr: "Fatal: repo already locked")
        XCTAssertEqual(error, .repositoryLocked(message: "repo already locked"))
    }

    /// The lock is the only failure the app offers a fix for, so every other
    /// case must stay out of that branch — a stray true would put an unlock
    /// button on a failure unlocking cannot help. That includes the
    /// unreadable-source case, whose fix is a permission, not an unlock.
    func testOnlyRepositoryLockedIsUnlockable() {
        XCTAssertTrue(ResticError.repositoryLocked(message: "m").isRepositoryLocked)
        let others: [ResticError] = [
            .binaryNotFound,
            .repositoryDoesNotExist(message: "m"),
            .repositoryAlreadyExists(message: "m"),
            .wrongPassword(message: "m"),
            .someSourcesUnreadable(paths: ["/tmp/x"], totalUnreadable: 1, message: "m"),
            .commandFailed(exitCode: 3, message: "m"),
            .outputDecodingFailed(message: "m"),
        ]
        for error in others {
            XCTAssertFalse(error.isRepositoryLocked, "\(error) must not offer unlock")
        }
    }

    func testEveryCaseHasAnActionableDescription() {
        let cases: [(ResticError, String)] = [
            (.binaryNotFound, "backup engine is missing"),
            (.repositoryDoesNotExist(message: "m"), "was not found"),
            (.repositoryAlreadyExists(message: "m"), "already contains a backup repository"),
            (.repositoryLocked(message: "m"), "locked by another process"),
            (.wrongPassword(message: "m"), "password is incorrect"),
            (.someSourcesUnreadable(paths: ["/tmp/x"], totalUnreadable: 1, message: "m"), "Full Disk Access"),
            (.commandFailed(exitCode: 3, message: "m"), "exit code 3"),
            (.outputDecodingFailed(message: "m"), "restic's output"),
        ]
        for (error, expectedFragment) in cases {
            let description = error.localizedDescription
            XCTAssertTrue(
                description.contains(expectedFragment),
                "\(error) description missing “\(expectedFragment)”: \(description)"
            )
        }
    }

    /// The unreadable-source sentence is what survives into the run record and
    /// the notification, so it has to name the fix rather than restate restic.
    /// It deliberately does not quote restic's "at least one source file could
    /// not be read", which names no file and no remedy.
    func testUnreadableSourceDescriptionPointsAtFullDiskAccess() throws {
        let error = ResticError.someSourcesUnreadable(
            paths: ["/Users/someone/Documents"],
            totalUnreadable: 1,
            message: "Warning: at least one source file could not be read"
        )
        let description = try XCTUnwrap(error.errorDescription)
        XCTAssertTrue(description.contains("Full Disk Access"))
        XCTAssertTrue(description.contains("Privacy & Security"))
        XCTAssertFalse(description.contains("at least one source file"))
    }
}

final class ResticDateDecodingTests: XCTestCase {
    func testUnrecognizedDateThrows() {
        let json = Data(#"{"when":"not-a-date"}"#.utf8)
        XCTAssertThrowsError(
            try ResticJSON.decoder.decode([String: Date].self, from: json)
        ) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("Expected dataCorrupted, got \(error)")
            }
        }
    }
}

final class DestinationDisplayNameTests: XCTestCase {
    func testDisplayNamesForAllDestinationTypes() {
        XCTAssertEqual(Destination.local(path: "/Volumes/Backup").displayName, "/Volumes/Backup")
        XCTAssertEqual(
            Destination.s3(S3Config(
                endpoint: "s3.amazonaws.com", bucket: "mybucket", pathPrefix: "", accessKeyID: "k"
            )).displayName,
            "s3://mybucket"
        )
        XCTAssertEqual(
            Destination.sftp(SFTPConfig(user: "sxp", host: "nas.local", path: "/backups")).displayName,
            "sxp@nas.local"
        )
        XCTAssertEqual(
            Destination.rest(RESTConfig(url: "http://nas.local:8000/")).displayName,
            "rest://nas.local:8000"
        )
        XCTAssertEqual(
            Destination.rest(RESTConfig(url: "https://backups.example.com/")).displayName,
            "rest://backups.example.com"
        )
        // Malformed URL: URLComponents can't extract a host, so the raw
        // string is shown rather than a blank label.
        XCTAssertEqual(
            Destination.rest(RESTConfig(url: "not a url")).displayName,
            "not a url"
        )
    }
}

final class ResticCommandExtraTests: XCTestCase {
    func testStatsAndCheckArguments() {
        XCTAssertEqual(ResticCommand.stats.arguments, ["stats", "--json"])
        XCTAssertEqual(
            ResticCommand.check(data: .sample(size: "1G")).arguments, ["check", "--read-data-subset=1G"]
        )
        // restic numbers the parts from 1.
        XCTAssertEqual(
            ResticCommand.check(data: .packs(firstByte: 0)).arguments, ["check", "--read-data-subset=1/256"]
        )
        XCTAssertEqual(
            ResticCommand.check(data: .packs(firstByte: 255)).arguments, ["check", "--read-data-subset=256/256"]
        )
    }
}

final class StoreEdgeTests: XCTestCase {
    func testDefaultDirectoryIsKeelhavenInApplicationSupport() {
        let directory = PlanStore.defaultDirectory()
        XCTAssertEqual(directory.lastPathComponent, "Keelhaven")
        XCTAssertTrue(directory.path.contains("Application Support"))
    }

    func testDeleteHistoryRemovesOnlyThatPlan() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeelhavenHistory-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = RunHistoryStore(directory: directory)
        let kept = UUID()
        let deleted = UUID()
        try await store.append(BackupRunRecord(date: Date(), success: true), planID: kept)
        try await store.append(BackupRunRecord(date: Date(), success: false), planID: deleted)

        try await store.deleteHistory(for: deleted)

        let keptRecords = try await store.history(for: kept)
        let deletedRecords = try await store.history(for: deleted)
        XCTAssertEqual(keptRecords.count, 1)
        XCTAssertTrue(deletedRecords.isEmpty)
    }
}

/// `S3Config.isBackblazeB2` decides whether the wizard warns that deleted
/// data keeps being billed until a bucket lifecycle rule clears it (issue
/// #47). A false negative costs someone money silently; a false positive
/// tells them to change a setting that does not exist on their provider.
final class BackblazeB2DetectionTests: XCTestCase {
    private func config(_ endpoint: String) -> S3Config {
        S3Config(endpoint: endpoint, bucket: "b", pathPrefix: "", accessKeyID: "k")
    }

    func testRecognisesBackblazeEndpoints() {
        // The form B2's own console shows, plus the shapes people paste.
        XCTAssertTrue(config("s3.us-west-004.backblazeb2.com").isBackblazeB2)
        XCTAssertTrue(config("s3.eu-central-003.backblazeb2.com").isBackblazeB2)
        XCTAssertTrue(config("https://s3.us-west-004.backblazeb2.com").isBackblazeB2)
        XCTAssertTrue(config("https://s3.us-west-004.backblazeb2.com/").isBackblazeB2)
        XCTAssertTrue(config("S3.US-WEST-004.BackblazeB2.com").isBackblazeB2)
        XCTAssertTrue(config("backblazeb2.com").isBackblazeB2)
        XCTAssertTrue(config("s3.us-west-004.backblazeb2.com:443").isBackblazeB2)
        // A trailing dot is a valid fully-qualified host.
        XCTAssertTrue(config("s3.us-west-004.backblazeb2.com.").isBackblazeB2)
    }

    func testDoesNotMistakeOtherProvidersForBackblaze() {
        XCTAssertFalse(config("s3.amazonaws.com").isBackblazeB2)
        XCTAssertFalse(config("s3.wasabisys.com").isBackblazeB2)
        XCTAssertFalse(config("minio.example.com:9000").isBackblazeB2)
        XCTAssertFalse(config("").isBackblazeB2)
        // The suffix check exists for these: the name appears, the host is
        // somebody else's.
        XCTAssertFalse(config("minio.backblazeb2.com.example.net").isBackblazeB2)
        XCTAssertFalse(config("notbackblazeb2.com").isBackblazeB2)
        XCTAssertFalse(config("https://example.com/backblazeb2.com").isBackblazeB2)
    }

    /// Credentials in the endpoint must not hide the host behind them.
    func testStripsCredentialsBeforeMatching() {
        XCTAssertTrue(config("https://key@s3.us-west-004.backblazeb2.com").isBackblazeB2)
        XCTAssertFalse(config("https://s3.us-west-004.backblazeb2.com@evil.example.com").isBackblazeB2)
    }
}

