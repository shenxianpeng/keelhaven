import XCTest
@testable import KeelhavenCore

final class DifferentialRestoreTests: XCTestCase {
    private var workDirectory: URL!

    override func setUpWithError() throws {
        workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeelhavenDifferential-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let workDirectory {
            try? FileManager.default.removeItem(at: workDirectory)
        }
    }

    /// A snapshot as `restic snapshots --json` would describe it. The type
    /// has no memberwise initialiser: it only ever comes from restic.
    private func snapshot(
        _ id: String,
        at time: String,
        host: String = "mini",
        paths: [String] = ["/Users"],
        shortID: Bool = true
    ) throws -> ResticSnapshot {
        var object: [String: Any] = ["id": id, "time": time, "paths": paths, "hostname": host]
        if shortID {
            object["short_id"] = String(id.prefix(8))
        }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try ResticJSON.decoder.decode(ResticSnapshot.self, from: data)
    }

    // MARK: - Which snapshots

    func testSeriesRunsFromOldestToNewestSelectedIncludingThoseBetween() throws {
        let snapshots = [
            try snapshot("d4444444aaaa", at: "2026-10-04T10:00:00Z"),
            try snapshot("b2222222aaaa", at: "2026-10-02T10:00:00Z"),
            try snapshot("a1111111aaaa", at: "2026-10-01T10:00:00Z"),
            try snapshot("c3333333aaaa", at: "2026-10-03T10:00:00Z"),
            try snapshot("e5555555aaaa", at: "2026-10-05T10:00:00Z"),
        ]
        let series = DifferentialRestore.series(in: snapshots, selected: ["d4444444aaaa", "b2222222aaaa"])
        XCTAssertEqual(series.snapshots.map(\.id), ["b2222222aaaa", "c3333333aaaa", "d4444444aaaa"])
        XCTAssertEqual(series.stepCount, 2)
        XCTAssertEqual(series.skippedCount, 0)
    }

    /// Another Mac's snapshots, or another plan's folders, in the same
    /// repository and the same week, are left out and counted.
    func testSeriesLeavesOutOtherHostsAndOtherFolders() throws {
        let snapshots = [
            try snapshot("a1111111aaaa", at: "2026-10-01T10:00:00Z"),
            try snapshot("b2222222aaaa", at: "2026-10-02T10:00:00Z", host: "laptop"),
            try snapshot("c3333333aaaa", at: "2026-10-03T10:00:00Z", paths: ["/Library"]),
            try snapshot("d4444444aaaa", at: "2026-10-04T10:00:00Z", paths: ["/Users"]),
        ]
        let series = DifferentialRestore.series(in: snapshots, selected: ["a1111111aaaa", "d4444444aaaa"])
        XCTAssertEqual(series.snapshots.map(\.id), ["a1111111aaaa", "d4444444aaaa"])
        XCTAssertEqual(series.skippedCount, 2)
    }

    func testSeriesOfNothingOrOneHasNoSteps() throws {
        let snapshots = [try snapshot("a1111111aaaa", at: "2026-10-01T10:00:00Z")]
        XCTAssertEqual(DifferentialRestore.series(in: snapshots, selected: []).stepCount, 0)
        XCTAssertEqual(DifferentialRestore.series(in: snapshots, selected: ["a1111111aaaa"]).stepCount, 0)
    }

    func testFolderNamesSortByTime() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        XCTAssertEqual(
            DifferentialRestore.folderName(
                for: try snapshot("0290f2189999", at: "2026-10-27T22:33:27Z"),
                timeZone: utc
            ),
            "2026-10-27 22.33.27 0290f218"
        )
        // Without restic's short id, the first eight characters stand in.
        XCTAssertEqual(
            DifferentialRestore.folderName(
                for: try snapshot("abcdef0123456789", at: "2026-01-02T03:04:05Z", shortID: false),
                timeZone: utc
            ),
            "2026-01-02 03.04.05 abcdef01"
        )
    }

    // MARK: - The list of changes

    func testManifestListsEachKindOfChange() {
        let changes = SnapshotChanges([
            ResticDiffChange(path: "/u/new.txt", modifier: "+"),
            ResticDiffChange(path: "/u/edited.txt", modifier: "M"),
            ResticDiffChange(path: "/u/rotten.txt", modifier: "M?"),
            ResticDiffChange(path: "/u/now-a-folder/", modifier: "T"),
            ResticDiffChange(path: "/u/link", modifier: "U"),
            ResticDiffChange(path: "/u/gone/", modifier: "-"),
            ResticDiffChange(path: "/u/Icon\r", modifier: "-"),
        ])
        let text = DifferentialRestore.manifest(of: changes, snapshot: "bbbb", baseline: "aaaa", eitherIsIncomplete: false)
        XCTAssertEqual(text, """
        Changes in snapshot bbbb
        since snapshot aaaa

        Added (1)
        /u/new.txt

        Modified (4)
        /u/edited.txt
        /u/rotten.txt (contents changed but its dates and size did not, which can mean disk corruption)
        /u/now-a-folder/ (changed between file and folder)
        /u/link (same contents, but its permissions or dates changed, or it is a link that now points elsewhere)

        Deleted (2). Not restored: they are not in this snapshot.
        /u/gone/
        /u/Icon\\r

        """)
    }

    func testManifestOfNoChangesSaysSoAndWarnsAboutIncompleteSnapshots() {
        let text = DifferentialRestore.manifest(of: SnapshotChanges(), snapshot: "bbbb", baseline: "aaaa", eitherIsIncomplete: true)
        XCTAssertTrue(text.contains("One of these two snapshots is incomplete"))
        XCTAssertTrue(text.hasSuffix("Nothing changed.\n"))
    }

    /// The list never overwrites a restored file that has its name.
    func testManifestTakesTheNextFreeName() throws {
        let first = try DifferentialRestore.writeManifest("one", into: workDirectory)
        let second = try DifferentialRestore.writeManifest("two", into: workDirectory)
        XCTAssertEqual(first.lastPathComponent, "Keelhaven changes.txt")
        XCTAssertEqual(second.lastPathComponent, "Keelhaven changes 2.txt")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "one")

        let missing = workDirectory.appendingPathComponent("missing", isDirectory: true)
        XCTAssertThrowsError(try DifferentialRestore.writeManifest("x", into: missing))
    }

    func testProgressCoversTheWholeRun() {
        typealias Progress = DifferentialRestore.Progress
        XCTAssertEqual(Progress(step: 0, stepCount: 0, stage: .comparing(changesFound: 0)).fraction, 0)
        XCTAssertEqual(Progress(step: 1, stepCount: 4, stage: .comparing(changesFound: 9)).fraction, 0.25)
        XCTAssertEqual(Progress(step: 1, stepCount: 4, stage: .restoring(fraction: 0.5)).fraction, 0.375)
    }

    // MARK: - Against restic

    private struct Repository {
        let runner: ResticRunner
        let destination: Destination
        let credentials: RepoCredentials
        let source: URL
    }

    private func makeRepository() async throws -> Repository {
        guard let binary = IntegrationTestSupport.locateRestic() else {
            throw XCTSkip("restic is not installed; run: brew install restic")
        }
        let source = workDirectory.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let repository = Repository(
            runner: ResticRunner(binaryURL: binary),
            destination: .local(path: workDirectory.appendingPathComponent("repo").path),
            credentials: RepoCredentials(repositoryPassword: "integration-test-password"),
            source: source
        )
        _ = try await repository.runner.run(
            .initRepository,
            destination: repository.destination,
            credentials: repository.credentials,
            decoding: ResticInitResult.self
        )
        return repository
    }

    private func backUp(_ repository: Repository) async throws {
        let backup = repository.runner.backupStream(
            .backup(
                sources: [repository.source.path], excludes: [], tag: ResticCommand.snapshotTags(planID: UUID()),
                performance: .off, options: .off
            ),
            destination: repository.destination,
            credentials: repository.credentials
        )
        for try await _ in backup {}
    }

    private func snapshots(of repository: Repository) async throws -> [ResticSnapshot] {
        try await repository.runner.run(
            .snapshots,
            destination: repository.destination,
            credentials: repository.credentials,
            decoding: [ResticSnapshot].self
        ).sorted { $0.time < $1.time }
    }

    private func write(_ text: String, to name: String, in repository: Repository) throws {
        let url = repository.source.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Every file under `folder`, relative to the restored source, with its
    /// contents.
    private func restoredFiles(in folder: URL, of repository: Repository) throws -> [String: String] {
        let root = folder.appendingPathComponent(repository.source.path)
        var files: [String: String] = [:]
        for relative in FileManager.default.subpaths(atPath: root.path) ?? [] {
            let url = root.appendingPathComponent(relative)
            if (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                files[relative] = try String(contentsOf: url, encoding: .utf8)
            }
        }
        return files
    }

    /// Four snapshots, three steps: an edit with an addition and a deletion,
    /// then nothing at all, then the file names an include file mangles when
    /// they are not escaped. A batch size of one makes every path its own
    /// restic run, so the run with nothing but a command-line pattern happens
    /// too.
    func testRestoresOnlyWhatEachSnapshotChanged() async throws {
        let repository = try await makeRepository()
        try write("same", to: "unchanged.txt", in: repository)
        try write("v1", to: "docs/report.txt", in: repository)
        try write("bye", to: "old.txt", in: repository)
        try write("Icon", to: "decoys/Icon", in: repository)
        try write("trail", to: "decoys/trail", in: repository)
        try await backUp(repository)

        try write("v2", to: "docs/report.txt", in: repository)
        try write("hello", to: "new/inside.txt", in: repository)
        try FileManager.default.removeItem(at: repository.source.appendingPathComponent("old.txt"))
        try await backUp(repository)

        try await backUp(repository)

        let awkward = ["decoys/Icon\r", "decoys/trail ", "decoys/$HOME.txt", "decoys/a\nb", "decoys/[x]*?.txt"]
        for name in awkward {
            try write(name, to: name, in: repository)
        }
        try await backUp(repository)

        let series = try await snapshots(of: repository)
        XCTAssertEqual(series.count, 4)

        let target = workDirectory.appendingPathComponent("changes", isDirectory: true)
        let seen = Recorder()
        let results = try await repository.runner.restoreChanges(
            across: series,
            into: target,
            destination: repository.destination,
            credentials: repository.credentials,
            incompleteSnapshotIDs: [series[2].id],
            batchSize: 1,
            describe: { DifferentialRestore.shortID(of: $0) },
            progress: { await seen.add($0) }
        )

        XCTAssertEqual(results.map(\.snapshot.id), series.dropFirst().map(\.id))
        XCTAssertEqual(results.map(\.added), [2, 0, awkward.count])
        XCTAssertEqual(results.map(\.modified), [1, 0, 0])
        XCTAssertEqual(results.map(\.removed), [1, 0, 0])

        XCTAssertEqual(try restoredFiles(in: results[0].folder, of: repository), [
            "docs/report.txt": "v2",
            "new/inside.txt": "hello",
        ])
        XCTAssertEqual(try restoredFiles(in: results[1].folder, of: repository), [:])
        XCTAssertEqual(
            try restoredFiles(in: results[2].folder, of: repository),
            Dictionary(uniqueKeysWithValues: awkward.map { ($0, $0) })
        )

        let firstList = try String(contentsOf: results[0].manifest, encoding: .utf8)
        XCTAssertTrue(firstList.contains("/src/old.txt\n"), firstList)
        XCTAssertTrue(firstList.hasPrefix("Changes in snapshot \(DifferentialRestore.shortID(of: series[1]))"))
        let secondList = try String(contentsOf: results[1].manifest, encoding: .utf8)
        XCTAssertTrue(secondList.contains("incomplete"))
        XCTAssertTrue(secondList.hasSuffix("Nothing changed.\n"))

        let stages = await seen.values
        XCTAssertEqual(stages.first, .init(step: 0, stepCount: 3, stage: .comparing(changesFound: 0)))
        XCTAssertTrue(stages.contains { if case .restoring = $0.stage { $0.step == 2 } else { false } })
    }

    /// Enough changes for the comparing count to tick over.
    func testReportsChangesFoundWhileComparing() async throws {
        let repository = try await makeRepository()
        try await backUp(repository)
        for index in 0..<520 {
            try write("\(index)", to: "f\(index).txt", in: repository)
        }
        try await backUp(repository)

        let seen = Recorder()
        _ = try await repository.runner.restoreChanges(
            across: try await snapshots(of: repository),
            into: workDirectory.appendingPathComponent("changes", isDirectory: true),
            destination: repository.destination,
            credentials: repository.credentials,
            describe: { $0.id },
            progress: { await seen.add($0) }
        )
        let stages = await seen.values
        XCTAssertTrue(stages.contains(.init(step: 0, stepCount: 1, stage: .comparing(changesFound: 500))))
    }

    /// The case `diff --metadata` is there for: a link pointed at another
    /// file, and nothing else changed. Without the flag restic reports no
    /// change at all, and the step restored nothing.
    func testRestoresALinkWhoseTargetChanged() async throws {
        let repository = try await makeRepository()
        try write("a", to: "a.txt", in: repository)
        try write("b", to: "b.txt", in: repository)
        let link = repository.source.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "a.txt")
        try await backUp(repository)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "b.txt")
        try await backUp(repository)

        let results = try await repository.runner.restoreChanges(
            across: try await snapshots(of: repository),
            into: workDirectory.appendingPathComponent("changes", isDirectory: true),
            destination: repository.destination,
            credentials: repository.credentials,
            describe: { $0.id },
            progress: { _ in }
        )
        XCTAssertEqual(results.map(\.modified), [1])
        let restored = results[0].folder.appendingPathComponent(link.path)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: restored.path), "b.txt")
        XCTAssertEqual(try restoredFiles(in: results[0].folder, of: repository), [:])
    }

    /// The include file cannot be written, so the first step fails part-way:
    /// its folder exists but holds nothing. It is renamed to say so, with
    /// the list of what it should have held.
    func testAFailedStepIsMarkedIncomplete() async throws {
        let repository = try await makeRepository()
        try await backUp(repository)
        try write("x", to: "x.txt", in: repository)
        try await backUp(repository)
        let series = try await snapshots(of: repository)
        let target = workDirectory.appendingPathComponent("changes", isDirectory: true)

        do {
            _ = try await repository.runner.restoreChanges(
                across: series,
                into: target,
                destination: repository.destination,
                credentials: repository.credentials,
                scratchDirectory: workDirectory.appendingPathComponent("nowhere", isDirectory: true),
                describe: { $0.id },
                progress: { _ in }
            )
            XCTFail("Expected the include file to fail")
        } catch let interrupted as DifferentialRestore.Interrupted {
            XCTAssertEqual((interrupted.underlying as? CocoaError)?.code, .fileWriteUnknown)
            XCTAssertTrue(interrupted.finished.isEmpty)
            let folder = try XCTUnwrap(interrupted.incompleteFolder)
            let name = DifferentialRestore.folderName(for: series[1])
            XCTAssertEqual(folder.lastPathComponent, "\(name) (incomplete)")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [folder.lastPathComponent])
            let list = try String(contentsOf: folder.appendingPathComponent("Keelhaven changes.txt"), encoding: .utf8)
            XCTAssertTrue(list.contains("INCOMPLETE: the restore stopped"), list)
            XCTAssertTrue(list.contains("/x.txt\n"), list)
        }
    }

    /// restic itself fails: the step's folder is already there, and nothing
    /// may be written into it. Nor can it be renamed, which on macOS needs
    /// write access to the folder itself, so it is reported under the name
    /// it has. The run still waits for restic and ends `Interrupted`.
    func testAFailedResticRestoreIsMarkedIncomplete() async throws {
        let repository = try await makeRepository()
        try await backUp(repository)
        try write("x", to: "x.txt", in: repository)
        try await backUp(repository)
        let series = try await snapshots(of: repository)
        let target = workDirectory.appendingPathComponent("changes", isDirectory: true)
        let locked = target.appendingPathComponent(DifferentialRestore.folderName(for: series[1]), isDirectory: true)
        try FileManager.default.createDirectory(
            at: locked,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o500]
        )

        do {
            _ = try await repository.runner.restoreChanges(
                across: series,
                into: target,
                destination: repository.destination,
                credentials: repository.credentials,
                describe: { $0.id },
                progress: { _ in }
            )
            XCTFail("Expected restic restore to fail")
        } catch let interrupted as DifferentialRestore.Interrupted {
            XCTAssertTrue(interrupted.underlying is ResticError, "\(interrupted.underlying)")
            let folder = try XCTUnwrap(interrupted.incompleteFolder)
            XCTAssertEqual(folder, locked)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
    }

    /// The second comparison fails. The first step is whole and reported as
    /// such, and the second never got a folder.
    func testAFailedComparisonKeepsTheStepsBeforeIt() async throws {
        let repository = try await makeRepository()
        try await backUp(repository)
        try write("x", to: "x.txt", in: repository)
        try await backUp(repository)
        var series = try await snapshots(of: repository)
        series.append(try snapshot("ffffffffffffffff", at: "2030-01-01T00:00:00Z"))

        do {
            _ = try await repository.runner.restoreChanges(
                across: series,
                into: workDirectory.appendingPathComponent("changes", isDirectory: true),
                destination: repository.destination,
                credentials: repository.credentials,
                describe: { $0.id },
                progress: { _ in }
            )
            XCTFail("Expected restic diff to fail")
        } catch let interrupted as DifferentialRestore.Interrupted {
            // restic cannot find the made-up snapshot.
            XCTAssertTrue(interrupted.underlying is ResticError)
            XCTAssertEqual(interrupted.finished.map(\.snapshot.id), [series[1].id])
            XCTAssertNil(interrupted.incompleteFolder)
        }
    }

    /// Stopped while the second step is restoring: six files, one restic
    /// run each, and the stop comes with the first. Only the renamed folder
    /// is left of that step: restic is waited for, so it cannot bring the
    /// old name back by writing after the rename.
    func testAStopMarksTheStepUnderWayIncomplete() async throws {
        let repository = try await makeRepository()
        try await backUp(repository)
        try write("one", to: "one.txt", in: repository)
        try await backUp(repository)
        for index in 0..<6 {
            try write("\(index)", to: "two-\(index).txt", in: repository)
        }
        try await backUp(repository)
        let series = try await snapshots(of: repository)
        let target = workDirectory.appendingPathComponent("changes", isDirectory: true)

        do {
            _ = try await repository.runner.restoreChanges(
                across: series,
                into: target,
                destination: repository.destination,
                credentials: repository.credentials,
                batchSize: 1,
                describe: { $0.id },
                progress: { progress in
                    if progress.step == 1, case .restoring = progress.stage {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
            )
            XCTFail("Expected the stop to end the run")
        } catch let interrupted as DifferentialRestore.Interrupted {
            XCTAssertTrue(interrupted.underlying is CancellationError)
            XCTAssertEqual(interrupted.finished.map(\.snapshot.id), [series[1].id])
            let folder = try XCTUnwrap(interrupted.incompleteFolder)
            XCTAssertTrue(folder.lastPathComponent.hasSuffix(" (incomplete)"))
            XCTAssertEqual(
                Set(try FileManager.default.contentsOfDirectory(atPath: target.path)),
                [interrupted.finished[0].folder.lastPathComponent, folder.lastPathComponent]
            )
        }
    }

    /// Marking is best effort: with the folder gone there is nothing to
    /// write into or rename, and the folder is returned as it was.
    func testMarkingAFolderThatIsGoneLeavesItsName() {
        let gone = workDirectory.appendingPathComponent("gone", isDirectory: true)
        XCTAssertEqual(DifferentialRestore.markIncomplete(gone, listing: "x"), gone)
    }

    func testProcessExitWaitsForTheSignalOrTheLimit() async {
        let signalled = ProcessExit()
        signalled.signal()
        await signalled.wait()

        let later = ProcessExit()
        Task.detached {
            try? await Task.sleep(for: .milliseconds(20))
            later.signal()
        }
        await later.wait()

        // Never signalled: the limit ends the wait.
        await ProcessExit().wait(atMost: .milliseconds(20))
    }
}

private actor Recorder {
    private(set) var values: [DifferentialRestore.Progress] = []

    func add(_ value: DifferentialRestore.Progress) {
        values.append(value)
    }
}
