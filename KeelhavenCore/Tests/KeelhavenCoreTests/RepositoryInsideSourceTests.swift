import XCTest
@testable import KeelhavenCore

/// Which of a plan's folders its own repository is stored in.
final class RepositoryInsideSourceTests: XCTestCase {
    private let repository = Destination.local(path: "/Users/me/Documents/Backup")

    func testFindsTheFolderTheRepositoryIsIn() {
        XCTAssertEqual(
            repository.sourcesContainingRepository(["/Users/me/Pictures", "/Users/me/Documents", "/Users/me"]),
            ["/Users/me/Documents", "/Users/me"]
        )
    }

    func testFindsTheRepositoryFolderItself() {
        XCTAssertEqual(
            repository.sourcesContainingRepository(["/Users/me/Documents/Backup"]),
            ["/Users/me/Documents/Backup"]
        )
        XCTAssertEqual(repository.sourcesContainingRepository(["/"]), ["/"])
    }

    func testLeavesFoldersBesideOrBelowTheRepositoryAlone() {
        XCTAssertEqual(
            repository.sourcesContainingRepository([
                "/Users/me/Documents/Letters",
                "/Users/me/Documents/Backup-old",
                "/Users/me/Documents/Backup/data",
                "/Users/me/Doc",
                "",
            ]),
            []
        )
    }

    func testReadsPathsTheWayTheFileSystemDoes() {
        XCTAssertEqual(
            repository.sourcesContainingRepository(["/Users/me/Documents/", "/Users/me/Pictures/../Documents"]),
            ["/Users/me/Documents/", "/Users/me/Pictures/../Documents"]
        )
        XCTAssertEqual(
            Destination.local(path: "/Users/me/Documents//Backup/").sourcesContainingRepository(["/Users/me/Documents"]),
            ["/Users/me/Documents"]
        )
    }

    func testARepositoryThatIsNotOnThisMacIsInNoFolder() {
        let sources = ["/", "/Users/me"]
        XCTAssertEqual(Destination.local(path: "").sourcesContainingRepository(sources), [])
        XCTAssertEqual(
            Destination.s3(S3Config(endpoint: "s3.amazonaws.com", bucket: "Users", pathPrefix: "me", accessKeyID: "key"))
                .sourcesContainingRepository(sources),
            []
        )
        XCTAssertEqual(
            Destination.sftp(SFTPConfig(user: "me", host: "nas.local", port: 22, path: "/Users/me/Backup"))
                .sourcesContainingRepository(sources),
            []
        )
        XCTAssertEqual(
            Destination.rest(RESTConfig(url: "https://backup.example.com/Users/me")).sourcesContainingRepository(sources),
            []
        )
    }
}
