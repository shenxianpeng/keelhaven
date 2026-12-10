import XCTest
@testable import KeelhavenCore

/// `restic diff` parsing and the include list a differential restore hands
/// restic. `Fixtures/diff.jsonl` is unmodified restic 0.19.1 output for two
/// snapshots of a folder in which a file was edited, a folder was removed, a
/// folder and a file were added, a link appeared, and one file became a
/// folder while one folder became a file. `Fixtures/diff-metadata.jsonl` is
/// the same for `diff --metadata` and two snapshots between which a link was
/// pointed at another file, one file's permissions and another's date
/// changed, a file was edited and one was added.
final class SnapshotChangesTests: XCTestCase {
    private func fixtureChanges(_ name: String = "diff.jsonl") throws -> [ResticDiffChange] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil))
        let text = try String(contentsOf: url, encoding: .utf8)
        return text.split(separator: "\n").compactMap { ResticJSON.decodeDiffChange(fromLine: String($0)) }
    }

    func testDecodesEveryChangeAndSkipsTheStatisticsLine() throws {
        let changes = try fixtureChanges()
        // Twelve lines: eleven changes and the closing statistics.
        XCTAssertEqual(changes.count, 11)
        XCTAssertEqual(changes.first, ResticDiffChange(path: "/src/becomes-dir/", modifier: "T"))
        XCTAssertNil(ResticJSON.decodeDiffChange(fromLine: "not json"))
        XCTAssertNil(ResticJSON.decodeDiffChange(fromLine: #"{"message_type":"change","path":"/x"}"#))
    }

    func testSortsTheFixtureIntoAddedModifiedAndRemoved() throws {
        let changes = SnapshotChanges(try fixtureChanges())

        XCTAssertEqual(changes.added.map(\.path), [
            "/src/link",
            "/src/new folder/",
            "/src/new folder/nested/",
            "/src/new folder/nested/n.txt",
            "/src/photo [1].jpg",
        ])
        XCTAssertEqual(changes.modified.map(\.path), [
            "/src/becomes-dir/",
            "/src/becomes-file",
            "/src/docs/report.txt",
        ])
        XCTAssertEqual(changes.modified.map(\.kind), [.typeChanged, .typeChanged, .modified])
        XCTAssertEqual(changes.removed.map(\.path), [
            "/src/old/",
            "/src/old/inner/",
            "/src/old/inner/a.txt",
        ])
        XCTAssertTrue(changes.removed[0].isDirectory)
        XCTAssertFalse(changes.removed[2].isDirectory)
    }

    /// New folders are restored whole and their contents left off the list.
    /// `becomes-dir/` has to be: restic lists nothing inside a folder whose
    /// type changed, so naming its files one by one is impossible.
    func testRestorePathsCollapseNewFoldersAndLeaveOutRemovals() throws {
        let changes = SnapshotChanges(try fixtureChanges())
        XCTAssertEqual(changes.restorePaths, [
            "/src/becomes-dir",
            "/src/becomes-file",
            "/src/docs/report.txt",
            "/src/link",
            "/src/new folder",
            "/src/photo [1].jpg",
        ])
    }

    /// Without `--metadata` restic says nothing about `link`, whose target
    /// is all that changed. With it, `link` and the two files whose
    /// permissions or date changed are `U`, and so is every folder above a
    /// change, which is left off.
    func testMetadataChangesAreRestoredButNotForFolders() throws {
        let changes = SnapshotChanges(try fixtureChanges("diff-metadata.jsonl"))

        XCTAssertEqual(changes.modified.map(\.path), [
            "/src/b.txt",
            "/src/dir/x.txt",
            "/src/edited.txt",
            "/src/link",
        ])
        XCTAssertEqual(changes.modified.map(\.kind), [.metadataChanged, .metadataChanged, .modified, .metadataChanged])
        XCTAssertEqual(changes.added.map(\.path), ["/src/new.txt"])
        XCTAssertEqual(changes.restorePaths, [
            "/src/b.txt",
            "/src/dir/x.txt",
            "/src/edited.txt",
            "/src/link",
            "/src/new.txt",
        ])
    }

    func testUnknownModifiersCountAsChanges() {
        var changes = SnapshotChanges()
        changes.record(ResticDiffChange(path: "/a/", modifier: "U"))
        changes.record(ResticDiffChange(path: "/a/rotten", modifier: "M?"))
        changes.record(ResticDiffChange(path: "/a/edited", modifier: "M"))
        changes.record(ResticDiffChange(path: "/a/odd", modifier: "X"))
        changes.record(ResticDiffChange(path: "/a/kind", modifier: "TU"))

        XCTAssertEqual(changes.entries.map(\.path), ["/a/rotten", "/a/edited", "/a/odd", "/a/kind"])
        XCTAssertEqual(changes.entries.map(\.possibleBitRot), [true, false, false, false])
        XCTAssertEqual(changes.entries.map(\.kind), [.modified, .modified, .modified, .typeChanged])
        XCTAssertEqual(changes.restorePaths, ["/a/rotten", "/a/edited", "/a/odd", "/a/kind"])
    }

    /// A folder restored whole covers only what is inside it. The next
    /// sibling, which shares its name as a prefix, is still listed.
    func testWholeFolderDoesNotSwallowASiblingWithTheSamePrefix() {
        let changes = SnapshotChanges([
            ResticDiffChange(path: "/a/new/", modifier: "+"),
            ResticDiffChange(path: "/a/new/inside", modifier: "+"),
            ResticDiffChange(path: "/a/newer", modifier: "+"),
        ])
        XCTAssertEqual(changes.restorePaths, ["/a/new", "/a/newer"])
    }

    // MARK: - Include file lines

    /// Each expectation here was restored by restic 0.19.1 from an include
    /// file to exactly the file it names, with decoys called `Icon`, `trail`,
    /// `nbsp` and `decoy-Icons` beside them left alone.
    func testIncludeFileLinesEscapeWhatResticWouldOtherwiseRewrite() {
        let cases: [(String, String)] = [
            ("/d/plain.txt", "/d/plain.txt"),
            ("/d/[x]*?.txt", #"/d/\[x\]\*\?.txt"#),
            (#"/d/back\slash"#, #"/d/back\\slash"#),
            ("/d/$HOME.txt", "/d/$$HOME.txt"),
            ("/d/${X}y", "/d/$${X}y"),
            ("/d/#hash", "/d/#hash"),
            ("/d/inner  space", "/d/inner  space"),
            ("/d/trail ", "/d/trail[ ]"),
            ("/d/Icon\r", "/d/Icon[\r]"),
            ("/d/nbsp\u{a0}", "/d/nbsp[\u{a0}]"),
            ("/d/two \t", "/d/two[ ][\t]"),
        ]
        for (path, line) in cases {
            XCTAssertEqual(RestoreIncludeList.includeFileLine(for: path), line, path)
        }
        XCTAssertNil(RestoreIncludeList.includeFileLine(for: "/d/a\nb"))
    }

    func testPathsNoLineCanNameGoOnTheCommandLine() {
        let list = RestoreIncludeList(paths: ["/d/one", "/d/a\nb", "/d/$two"])
        XCTAssertEqual(list.patterns, [.line("/d/one"), .argument("/d/a\nb"), .line("/d/$$two")])
        XCTAssertEqual(list.fileLines, ["/d/one", "/d/$$two"])
        XCTAssertEqual(list.arguments, ["/d/a\nb"])
        XCTAssertEqual(list.fileContents, "/d/one\n/d/$$two\n")
        XCTAssertFalse(list.isEmpty)
        XCTAssertTrue(RestoreIncludeList(paths: []).isEmpty)
    }

    func testBatchesKeepOrderAndSize() {
        let list = RestoreIncludeList(paths: (1...7).map { "/d/\($0)" })
        let batches = list.batches(ofAtMost: 3)
        XCTAssertEqual(batches.map(\.fileLines), [
            ["/d/1", "/d/2", "/d/3"],
            ["/d/4", "/d/5", "/d/6"],
            ["/d/7"],
        ])
        XCTAssertEqual(RestoreIncludeList(paths: []).batches(ofAtMost: 3), [])
    }

    // MARK: - Commands

    func testDiffAndListedRestoreArguments() {
        XCTAssertEqual(ResticCommand.diff(from: "aaa", to: "bbb").arguments, ["diff", "aaa", "bbb", "--metadata", "--json"])
        XCTAssertEqual(
            ResticCommand.restoreListed(snapshotID: "bbb", target: "/out", includeFile: "/tmp/list", includes: ["/d/a\nb*"]).arguments,
            ["restore", "bbb", "--target", "/out", "--json", "--include-file", "/tmp/list", "--include", "/d/a\nb\\*"]
        )
        XCTAssertEqual(
            ResticCommand.restoreListed(snapshotID: "bbb", target: "/out", includeFile: nil, includes: ["/d/x"]).arguments,
            ["restore", "bbb", "--target", "/out", "--json", "--include", "/d/x"]
        )
    }
}
