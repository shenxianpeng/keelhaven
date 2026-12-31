import Foundation

/// A restic subcommand plus its arguments. The repository location and all
/// secrets travel via environment variables, never argv (argv is visible to
/// every process on the machine).
public enum ResticCommand: Equatable, Sendable {
    /// The tags every snapshot a plan writes carries: `keelhaven`, and one
    /// of the plan's own. A retention pass removes only snapshots with both
    /// (see `forget`).
    ///
    /// One string for both jobs because the two must never part ways:
    /// `backup --tag a,b` writes both tags, and `forget --tag a,b` asks for
    /// snapshots that have both (checked against restic 0.19.1). A backup
    /// tagged anything else is a backup retention silently stops seeing.
    public static func snapshotTags(planID: UUID) -> String {
        "keelhaven,keelhaven-plan-\(planID.uuidString.lowercased())"
    }

    case initRepository
    case backup(sources: [String], excludes: [String], tag: String?, performance: PerformanceOptions, options: BackupOptions)
    /// Everything `backup` does except the writing: restic walks the sources,
    /// reports what it would store, and leaves the repository untouched
    /// (issue #43).
    ///
    /// A separate case rather than a flag on `backup`, because it is a
    /// different intent, not a plan setting — nothing about a preview should
    /// ever be persisted, and no call site that means "back up" can reach it
    /// by getting a boolean wrong.
    case previewBackup(sources: [String], excludes: [String], tag: String?, performance: PerformanceOptions, options: BackupOptions)
    case snapshots
    case stats
    /// Verifies the repository's structure, and reads `data` back in full.
    /// Without the second half a check passes while stored files are damaged
    /// beyond restoring (restic 0.19.1).
    case check(data: CheckData)
    /// Applies a retention policy to the snapshots this plan made, and
    /// compacts the repository (`forget --prune --tag …`). No `--json`: the
    /// output is progress text we don't parse — the exit code decides,
    /// exactly like `check`.
    ///
    /// It takes the plan's id rather than a tag, on purpose. A repository can
    /// hold snapshots this plan never wrote — the wizard offers to connect to
    /// one "created earlier … or by another Mac" — and without a filter
    /// restic applies the keep policy to all of them. Nor may the tag ever be
    /// empty: restic reads `--tag ""` as "snapshots with no tags", which are
    /// exactly the ones that are not ours. An id can be neither forgotten nor
    /// blank.
    ///
    /// Not `--host`: macOS often calls itself just "Mac", so two Macs can
    /// share a name.
    ///
    /// Snapshots from 0.9.6 and earlier carry only `keelhaven`. Nothing in
    /// them says which plan they belong to, so no pass removes them.
    ///
    /// `--read-concurrency` is deliberately not passed on: it is a `backup`
    /// flag, and restic exits with a usage error when it appears here.
    case forget(planID: UUID, retention: RetentionPolicy, performance: PerformanceOptions)
    /// What `forget` would remove, as JSON (`ResticForgetGroup`), removing
    /// nothing. For a pass that must spare a snapshot: restic has no flag to
    /// keep one by its id.
    case forgetPreview(planID: UUID, retention: RetentionPolicy)
    /// Removes exactly these snapshots and compacts the repository. The ids
    /// must come from `forgetPreview`: restic applies no tag filter to them.
    case forgetSnapshots(ids: [String], performance: PerformanceOptions)
    /// Reads the repository config — the cheapest command that proves a
    /// password opens an existing repository (used when adopting one).
    case catConfig
    /// Lists a snapshot's contents: the snapshot header, then one node per
    /// entry, in the order restic walked it (issue #61).
    ///
    /// One call for the whole snapshot rather than one per directory. That is
    /// a measured decision, not a preference: see `SnapshotTree`.
    case ls(snapshotID: String)
    /// Restores a snapshot into the target folder.
    ///
    /// `includes` narrows the restore to selected paths — absolute, exactly as
    /// `ls` reports them (verified against restic 0.19.1: an included file
    /// lands alone under the target, an included directory lands with its
    /// subtree). An empty list restores the whole snapshot, the way this
    /// command behaved before the list existed.
    ///
    /// Pass the paths as they are. restic reads `--include` as a pattern, so
    /// they are escaped on the way out — see `literalPattern`.
    case restore(snapshotID: String, target: String, includes: [String])
    /// Restores the paths a list names — for lists far longer than a command
    /// line should carry, which is what a differential restore produces.
    ///
    /// `includeFile` holds the patterns `RestoreIncludeList` wrote, already
    /// escaped for that file's rules. `includes` are the few paths no line of
    /// that file can name (a newline in the name), passed as `restore`'s are
    /// — raw, escaped on the way out. At least one of the two must be
    /// non-empty, or restic would restore the whole snapshot.
    case restoreListed(snapshotID: String, target: String, includeFile: String?, includes: [String])
    /// What changed from one snapshot to the next, one JSON line per path
    /// (`SnapshotChanges`). With `--metadata`: without it restic reports
    /// nothing at all for a symlink whose target changed, since a link has
    /// no contents to compare. The flag also reports changed permissions
    /// and dates, as `U`.
    case diff(from: String, to: String)
    /// The ids of the locks in the repository, one to a line. `--no-lock`,
    /// since asking must not add a lock of its own.
    case listLocks
    /// One lock: who took it and when it was last renewed (`ResticLock`).
    /// `--no-lock`, or the lock being asked about could refuse the question.
    case catLock(id: String)
    /// Clears stale locks so retention passes can run again.
    ///
    /// Deliberately without `--remove-all`, which tears out every lock, the
    /// ones in use too. Verified against restic 0.19.1: the plain command
    /// removes the locks restic calls stale. That is a lock nobody renewed
    /// for thirty minutes, and a lock that names this machine's hostname
    /// when no process here has its id. A lock held from a machine with
    /// another hostname stays where it is. One held from a second Mac with
    /// the same hostname does not: restic cannot tell it from a lock left by
    /// a process that died here (`ResticRunner.pastStaleLocks`).
    case unlock

    public var arguments: [String] {
        switch self {
        case .initRepository:
            return ["init", "--json"]
        case .backup(let sources, let excludes, let tag, let performance, let options):
            return Self.backupArguments(
                dryRun: false, sources: sources, excludes: excludes,
                tag: tag, performance: performance, options: options
            )
        case .previewBackup(let sources, let excludes, let tag, let performance, let options):
            return Self.backupArguments(
                dryRun: true, sources: sources, excludes: excludes,
                tag: tag, performance: performance, options: options
            )
        case .snapshots:
            return ["snapshots", "--json"]
        case .stats:
            return ["stats", "--json"]
        case .check(let data):
            return ["check", "--read-data-subset=\(data.subset)"]
        case .forget(let planID, let retention, let performance):
            // A prune rewrites and re-uploads pack files, so the upload cap
            // and pack size matter here for the same reasons they do during
            // a backup.
            return ["forget", "--prune", "--tag", Self.snapshotTags(planID: planID)]
                + performance.arguments(includingReadConcurrency: false)
                + retention.keepArguments
        case .forgetPreview(let planID, let retention):
            return ["forget", "--dry-run", "--json", "--tag", Self.snapshotTags(planID: planID)]
                + retention.keepArguments
        case .forgetSnapshots(let ids, let performance):
            return ["forget", "--prune"]
                + performance.arguments(includingReadConcurrency: false)
                + ids
        case .catConfig:
            return ["cat", "config", "--json"]
        case .ls(let snapshotID):
            return ["ls", snapshotID, "--json"]
        case .restore(let snapshotID, let target, let includes):
            return ["restore", snapshotID, "--target", target, "--json"]
                + includes.flatMap { ["--include", Self.literalPattern($0)] }
        case .restoreListed(let snapshotID, let target, let includeFile, let includes):
            return ["restore", snapshotID, "--target", target, "--json"]
                + (includeFile.map { ["--include-file", $0] } ?? [])
                + includes.flatMap { ["--include", Self.literalPattern($0)] }
        case .diff(let from, let to):
            return ["diff", from, to, "--metadata", "--json"]
        case .listLocks:
            return ["list", "locks", "--no-lock"]
        case .catLock(let id):
            return ["cat", "lock", id, "--no-lock"]
        case .unlock:
            return ["unlock"]
        }
    }

    /// A path, written so that restic's pattern matcher takes it literally.
    ///
    /// `--include` is a glob, and file names are full of glob characters.
    /// Verified against restic 0.19.1 with the names passed as they were:
    /// `photo[1].jpg` restored `photo1.jpg` instead — the wrong file, and no
    /// error — `star*.txt` brought `starfish.txt` along with it, and a folder
    /// called `[2024] Taxes` restored nothing at all. A backslash in front of
    /// each of `\ * ? [ ]` makes the matcher read the character itself; with
    /// that, each of those names restores exactly the file it names.
    static func literalPattern(_ path: String) -> String {
        var pattern = ""
        for character in path {
            if "\\*?[]".contains(character) {
                pattern.append("\\")
            }
            pattern.append(character)
        }
        return pattern
    }

    /// One place that knows the shape of a backup command line, so a preview
    /// can never drift from the real thing in excludes, tag or throughput —
    /// which would make it a preview of a backup nobody is going to run.
    private static func backupArguments(
        dryRun: Bool,
        sources: [String],
        excludes: [String],
        tag: String?,
        performance: PerformanceOptions,
        options: BackupOptions
    ) -> [String] {
        var args = ["backup", "--json"]
        if dryRun {
            args.append("--dry-run")
        }
        args.append(contentsOf: performance.arguments(includingReadConcurrency: true))
        args.append(contentsOf: options.arguments)
        for pattern in excludes {
            args.append("--exclude")
            args.append(pattern)
        }
        if let tag, !tag.isEmpty {
            args.append("--tag")
            args.append(tag)
        }
        args.append(contentsOf: sources)
        return args
    }
}
