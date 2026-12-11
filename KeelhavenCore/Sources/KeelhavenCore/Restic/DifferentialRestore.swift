import Foundation

/// Restoring what changed across a run of snapshots, rather than the files of
/// one: for each snapshot after the first, only what is new or different
/// since the one before, each into its own folder with a list of what
/// changed — deletions included, which no restore can bring back.
///
/// The first snapshot of the run is only the starting point. Nothing is
/// restored from it.
public enum DifferentialRestore {
    /// The snapshots a run covers, oldest first.
    public struct Series {
        public let snapshots: [ResticSnapshot]
        /// Snapshots inside the selected time range that belong to another
        /// series: another Mac's, or another plan's sharing the repository.
        public let skippedCount: Int

        /// One step per snapshot after the first.
        public var stepCount: Int { max(snapshots.count - 1, 0) }
    }

    /// Every snapshot from the oldest selected to the newest selected that
    /// backs up the same folders on the same Mac as the newest one does.
    ///
    /// A range, not just the snapshots picked, because what someone asks for
    /// with "these two and everything between" is every change in between,
    /// and a shift-click and a command-click should not give different
    /// answers to that. Narrowed to one series because a repository can hold
    /// several. Diffing a snapshot of one plan's folders against another's
    /// would list every file of both as added or removed.
    public static func series(in snapshots: [ResticSnapshot], selected: Set<String>) -> Series {
        let picked = snapshots.filter { selected.contains($0.id) }
        guard let newest = picked.max(by: { $0.time < $1.time }),
              let oldest = picked.min(by: { $0.time < $1.time })
        else { return Series(snapshots: [], skippedCount: 0) }

        let inRange = snapshots
            .filter { $0.time >= oldest.time && $0.time <= newest.time }
            .sorted { $0.time < $1.time }
        let members = inRange.filter { sameSeries($0, newest) }
        return Series(snapshots: members, skippedCount: inRange.count - members.count)
    }

    private static func sameSeries(_ a: ResticSnapshot, _ b: ResticSnapshot) -> Bool {
        a.hostname == b.hostname && a.paths.sorted() == b.paths.sorted()
    }

    /// The folder one step lands in, such as `2026-10-27 22.33.27 0290f218`.
    /// Fixed digits rather than the user's date format, so that sorting by
    /// name in Finder puts the folders in order.
    public static func folderName(for snapshot: ResticSnapshot, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "\(formatter.string(from: snapshot.time)) \(shortID(of: snapshot))"
    }

    /// restic's short id, or the first eight characters of the id where
    /// restic gave none.
    public static func shortID(of snapshot: ResticSnapshot) -> String {
        snapshot.shortID ?? String(snapshot.id.prefix(8))
    }

    /// How many patterns one restic run is given (`RestoreIncludeList.batches`).
    public static let batchSize = 5_000

    // MARK: - The list of changes

    /// The text of the list that goes beside each step's files.
    ///
    /// `snapshot` and `baseline` describe the two snapshots, such as "0290f218,
    /// 27 Oct 2026 at 22:33". The caller formats them because the dates belong
    /// in the user's own format.
    /// `unfinished` is for the step a run was on when it stopped or failed:
    /// the list then says that only some of what it names came back.
    public static func manifest(
        of changes: SnapshotChanges,
        snapshot: String,
        baseline: String,
        eitherIsIncomplete: Bool,
        unfinished: Bool = false
    ) -> String {
        var lines = [
            String(localized: "Changes in snapshot \(snapshot)", bundle: .module),
            String(localized: "since snapshot \(baseline)", bundle: .module),
            "",
        ]
        if unfinished {
            lines.append(String(localized: "INCOMPLETE: the restore stopped before this snapshot was finished. Some of the added and modified files listed below were not restored.", bundle: .module))
            lines.append("")
        }
        if eitherIsIncomplete {
            lines.append(String(localized: "One of these two snapshots is incomplete: some files could not be read when it was made. Files missing from it show up below as deleted, or as added again in the next one.", bundle: .module))
            lines.append("")
        }
        if changes.entries.isEmpty {
            lines.append(String(localized: "Nothing changed.", bundle: .module))
            return lines.joined(separator: "\n") + "\n"
        }

        let added = changes.added
        let modified = changes.modified
        let removed = changes.removed
        lines.append(String(localized: "Added (\(added.count))", bundle: .module))
        lines.append(contentsOf: added.map { displayPath($0.path) })
        lines.append("")
        lines.append(String(localized: "Modified (\(modified.count))", bundle: .module))
        lines.append(contentsOf: modified.map(modifiedLine))
        lines.append("")
        lines.append(String(localized: "Deleted (\(removed.count)). Not restored: they are not in this snapshot.", bundle: .module))
        lines.append(contentsOf: removed.map { displayPath($0.path) })
        return lines.joined(separator: "\n") + "\n"
    }

    private static func modifiedLine(_ entry: SnapshotChanges.Entry) -> String {
        let path = displayPath(entry.path)
        if entry.kind == .typeChanged {
            return String(localized: "\(path) (changed between file and folder)", bundle: .module)
        }
        if entry.kind == .metadataChanged {
            return String(localized: "\(path) (same contents, but its permissions or dates changed, or it is a link that now points elsewhere)", bundle: .module)
        }
        if entry.possibleBitRot {
            return String(localized: "\(path) (contents changed but its dates and size did not, which can mean disk corruption)", bundle: .module)
        }
        return path
    }

    /// One path per line, so a line break inside a name is spelled out rather
    /// than splitting it into two entries that do not exist.
    private static func displayPath(_ path: String) -> String {
        path.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
    }

    /// Writes the list into `folder` under a name nothing restored there
    /// already has, and returns where it went.
    ///
    /// The list goes in after the files. A snapshot of `/` could hold a file
    /// with the same name at its top, and restic would overwrite the list.
    public static func writeManifest(_ text: String, into folder: URL) throws -> URL {
        let name = String(localized: "Keelhaven changes", bundle: .module)
        var url = folder.appendingPathComponent("\(name).txt")
        var attempt = 1
        while FileManager.default.fileExists(atPath: url.path) {
            attempt += 1
            url = folder.appendingPathComponent("\(name) \(attempt).txt")
        }
        // Still never over the top of anything, should a file appear in the
        // meantime: that is an error, not an overwrite.
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    // MARK: - Running it

    public struct Progress: Equatable, Sendable {
        public enum Stage: Equatable, Sendable {
            /// restic is comparing the two snapshots.
            case comparing(changesFound: Int)
            /// Bringing back the changed files. `fraction` is of this step's
            /// restore, from 0 to 1.
            case restoring(fraction: Double)
        }

        /// From 0.
        public let step: Int
        public let stepCount: Int
        public let stage: Stage

        /// The whole run, from 0 to 1. Comparing counts as the start of a
        /// step: restic says nothing about how far along a diff is.
        public var fraction: Double {
            guard stepCount > 0 else { return 0 }
            var withinStep = 0.0
            if case .restoring(let fraction) = stage {
                withinStep = fraction
            }
            return (Double(step) + withinStep) / Double(stepCount)
        }
    }

    public struct StepResult: Sendable {
        public let snapshot: ResticSnapshot
        public let folder: URL
        public let manifest: URL
        public let added: Int
        public let modified: Int
        public let removed: Int
    }

    /// A run that ended before its last step: stopped, or failed. Carries
    /// what is on disk, so that nothing restored goes unmentioned and nothing
    /// half restored passes for finished.
    public struct Interrupted: Error {
        /// The steps that finished, oldest first. Their folders are whole.
        public let finished: [StepResult]
        /// The folder of the step that was under way, renamed to say it is
        /// incomplete and holding a list that says so too. Nil when the run
        /// ended before that step had a folder: while comparing.
        public let incompleteFolder: URL?
        /// What ended the run. `CancellationError` for a stop.
        public let underlying: Error
    }

    /// The name a step's folder takes when the step did not finish, such as
    /// `2026-10-27 22.33.27 0290f218 (incomplete)`. Still sorts in its place.
    public static func incompleteFolderName(for folderName: String) -> String {
        String(localized: "\(folderName) (incomplete)", bundle: .module)
    }

    /// Marks a step's folder as not finished: a list of the changes that
    /// says so, then the folder renamed. Best effort, since whatever ended
    /// the run (a full disk, a folder gone) can stop this too. Returns where
    /// the folder is now.
    static func markIncomplete(_ folder: URL, listing text: String) -> URL {
        _ = try? writeManifest(text, into: folder)
        let renamed = folder.deletingLastPathComponent()
            .appendingPathComponent(incompleteFolderName(for: folder.lastPathComponent), isDirectory: true)
        do {
            try FileManager.default.moveItem(at: folder, to: renamed)
            return renamed
        } catch {
            return folder
        }
    }
}

extension ResticRunner {
    /// Walks `series`, oldest first. For each snapshot after the first it
    /// compares against the previous one, restores the added and modified
    /// paths into a folder of its own under `target`, and writes the list of
    /// changes beside them.
    ///
    /// `describe` names a snapshot in the lists, and `progress` is called as
    /// the run moves along. Include files go in `scratchDirectory` and are
    /// removed once restic has read them. `batchSize` is there for the tests,
    /// to make a few files take several restic runs.
    ///
    /// Any error, a stop included, arrives as `DifferentialRestore.Interrupted`
    /// with the original inside: a stop as `CancellationError`. Whatever
    /// finished before it stays in `target`, and the step that was under way
    /// is marked incomplete (`markIncomplete`).
    public nonisolated func restoreChanges(
        across series: [ResticSnapshot],
        into target: URL,
        destination: Destination,
        credentials: RepoCredentials,
        incompleteSnapshotIDs: Set<String> = [],
        scratchDirectory: URL = FileManager.default.temporaryDirectory,
        batchSize: Int = DifferentialRestore.batchSize,
        describe: @escaping @Sendable (ResticSnapshot) -> String,
        progress: @escaping @Sendable (DifferentialRestore.Progress) async -> Void
    ) async throws -> [DifferentialRestore.StepResult] {
        let stepCount = max(series.count - 1, 0)
        var results: [DifferentialRestore.StepResult] = []
        for (step, (baseline, snapshot)) in zip(series, series.dropFirst()).enumerated() {
            var changes = SnapshotChanges()
            var folder: URL?
            let describeChanges = { (unfinished: Bool) in
                DifferentialRestore.manifest(
                    of: changes,
                    snapshot: describe(snapshot),
                    baseline: describe(baseline),
                    eitherIsIncomplete: incompleteSnapshotIDs.contains(baseline.id)
                        || incompleteSnapshotIDs.contains(snapshot.id),
                    unfinished: unfinished
                )
            }
            do {
            await progress(.init(step: step, stepCount: stepCount, stage: .comparing(changesFound: 0)))

            var seen = 0
            for try await change in diffStream(
                .diff(from: baseline.id, to: snapshot.id),
                destination: destination,
                credentials: credentials
            ) {
                changes.record(change)
                seen += 1
                if seen.isMultiple(of: 500) {
                    await progress(.init(step: step, stepCount: stepCount, stage: .comparing(changesFound: seen)))
                }
            }
            // A cancelled stream just ends, so the list could be short.
            try Task.checkCancellation()

            let stepFolder = target.appendingPathComponent(
                DifferentialRestore.folderName(for: snapshot),
                isDirectory: true
            )
            try FileManager.default.createDirectory(at: stepFolder, withIntermediateDirectories: true)
            folder = stepFolder

            let batches = RestoreIncludeList(paths: changes.restorePaths)
                .batches(ofAtMost: batchSize)
            for (index, batch) in batches.enumerated() {
                try await restore(
                    batch,
                    of: snapshot,
                    into: stepFolder,
                    destination: destination,
                    credentials: credentials,
                    scratchDirectory: scratchDirectory
                ) { fraction in
                    let overall = (Double(index) + fraction) / Double(batches.count)
                    await progress(.init(step: step, stepCount: stepCount, stage: .restoring(fraction: overall)))
                }
            }

            let manifest = try DifferentialRestore.writeManifest(describeChanges(false), into: stepFolder)
            results.append(DifferentialRestore.StepResult(
                snapshot: snapshot,
                folder: stepFolder,
                manifest: manifest,
                added: changes.added.count,
                modified: changes.modified.count,
                removed: changes.removed.count
            ))
            } catch {
                throw DifferentialRestore.Interrupted(
                    finished: results,
                    incompleteFolder: folder.map { DifferentialRestore.markIncomplete($0, listing: describeChanges(true)) },
                    underlying: error
                )
            }
        }
        return results
    }

    /// One restic restore of one batch.
    private nonisolated func restore(
        _ batch: RestoreIncludeList,
        of snapshot: ResticSnapshot,
        into folder: URL,
        destination: Destination,
        credentials: RepoCredentials,
        scratchDirectory: URL,
        progress: @Sendable (Double) async -> Void
    ) async throws {
        var includeFile: URL?
        if !batch.fileLines.isEmpty {
            // Only the user can read it. File names say a great deal about
            // a person, though they are no secret from restic.
            let url = scratchDirectory.appendingPathComponent("keelhaven-include-\(UUID().uuidString).txt")
            guard FileManager.default.createFile(
                atPath: url.path,
                contents: Data(batch.fileContents.utf8),
                attributes: [.posixPermissions: 0o600]
            ) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            includeFile = url
        }
        defer {
            if let includeFile {
                try? FileManager.default.removeItem(at: includeFile)
            }
        }

        // A stop ends the stream before restic has finished with the folder,
        // which a stop then renames. So whatever ended it, restic goes first.
        let exit = ProcessExit()
        do {
            for try await event in restoreStream(
                .restoreListed(
                    snapshotID: snapshot.id,
                    target: folder.path,
                    includeFile: includeFile?.path,
                    includes: batch.arguments
                ),
                destination: destination,
                credentials: credentials,
                exit: exit
            ) {
                if case .status(let status) = event { await progress(status.percentDone) }
            }
        } catch {
            await exit.wait()
            throw error
        }
        await exit.wait()
        try Task.checkCancellation()
        // restic reports progress about once a second, so a batch of small
        // files can finish without a word. Without this the bar would stand
        // still through a step of many quick batches.
        await progress(1)
    }
}
