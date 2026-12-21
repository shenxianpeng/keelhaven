import Foundation

/// The newest snapshot no later run has matched: everything it could not read
/// is all that is missing from it.
///
/// Retention keeps this one whatever the policy says. A run that could not
/// read some files still stores a snapshot, and to restic that is an ordinary
/// one. Were macOS to take away access to a folder, "keep the last 10" would
/// otherwise fill up with snapshots that lack it, and the last copy of those
/// files would be the one deleted.
public struct FullestSnapshot: Codable, Hashable, Sendable {
    public var snapshotID: String
    /// What the run that made it could not read. Empty for a complete one.
    public var unreadablePaths: [String]

    public init(snapshotID: String, unreadablePaths: [String] = []) {
        self.snapshotID = snapshotID
        self.unreadablePaths = unreadablePaths
    }

    /// The fullest snapshot once `run` is over.
    ///
    /// `unreadable` is every path the run could not read, or nil when they are
    /// not all known (`knownUnreadable`). The new snapshot takes over only if
    /// it lacks nothing the current one has, so a file that can never be read
    /// does not hold an old snapshot forever. `history` is the plan's earlier
    /// runs, oldest first: it stands in for `current` on a plan from before
    /// this was recorded, and for the id when `--skip-if-unchanged` stored
    /// nothing new.
    public static func updated(
        after run: BackupRunRecord,
        unreadable: [String]?,
        current: FullestSnapshot?,
        history: [BackupRunRecord]
    ) -> FullestSnapshot? {
        guard let id = run.snapshotID ?? history.last(where: { $0.snapshotID != nil })?.snapshotID else {
            return current
        }
        let lastComplete = history.last { $0.success && $0.snapshotID != nil }?.snapshotID
        guard let current = current ?? lastComplete.map({ FullestSnapshot(snapshotID: $0) }) else {
            // Nothing to compare with. Unknown gaps are recorded as none, so
            // that only a complete run can take over from here.
            return FullestSnapshot(snapshotID: id, unreadablePaths: unreadable ?? [])
        }
        guard let unreadable, Set(unreadable).isSubset(of: current.unreadablePaths) else {
            return current
        }
        return FullestSnapshot(snapshotID: id, unreadablePaths: unreadable)
    }

    /// `paths` if they are the whole story of what a run could not read, else
    /// nil: the list is capped (`ResticError.maxReportedUnreadablePaths`), and
    /// restic names no path at all for a source folder that is not there.
    public static func knownUnreadable(paths: [String], total: Int, sources: [String]) -> [String]? {
        guard total > 0, paths.count == total,
              sources.allSatisfy({ FileManager.default.fileExists(atPath: $0) })
        else { return nil }
        return paths
    }
}
