import Foundation

/// Minimal envelope used to dispatch a restic `--json` line to its concrete type.
public struct ResticMessageEnvelope: Decodable {
    public let messageType: String

    enum CodingKeys: String, CodingKey {
        case messageType = "message_type"
    }
}

/// `restic init --json` output.
public struct ResticInitResult: Decodable, Sendable {
    public let messageType: String
    public let id: String
    public let repository: String

    enum CodingKeys: String, CodingKey {
        case messageType = "message_type"
        case id
        case repository
    }
}

/// A `message_type: "status"` line from `restic backup --json`.
/// Every field except `percentDone` was observed to be absent in at least
/// one captured line, so they are all optional.
public struct BackupStatusMessage: Decodable, Sendable {
    public let percentDone: Double
    public let totalFiles: Int?
    public let filesDone: Int?
    public let totalBytes: Int64?
    public let bytesDone: Int64?
    public let secondsRemaining: Int?
    public let currentFiles: [String]?

    enum CodingKeys: String, CodingKey {
        case percentDone = "percent_done"
        case totalFiles = "total_files"
        case filesDone = "files_done"
        case totalBytes = "total_bytes"
        case bytesDone = "bytes_done"
        case secondsRemaining = "seconds_remaining"
        case currentFiles = "current_files"
    }
}

/// The `message_type: "summary"` line from `restic backup --json`, and the
/// nested `summary` object inside `restic snapshots --json` entries. The
/// nested form lacks `total_duration` and `snapshot_id`, hence those are optional.
public struct BackupSummary: Decodable, Sendable {
    public let filesNew: Int
    public let filesChanged: Int
    public let filesUnmodified: Int
    public let dirsNew: Int?
    public let dirsChanged: Int?
    public let dirsUnmodified: Int?
    public let dataAdded: Int64?
    public let dataAddedPacked: Int64?
    public let totalFilesProcessed: Int?
    public let totalBytesProcessed: Int64?
    public let totalDuration: Double?
    public let backupStart: Date?
    public let backupEnd: Date?
    public let snapshotID: String?
    /// `true` on the summary of a `--dry-run` backup. Absent otherwise.
    ///
    /// Note that a dry run still reports a `snapshot_id` — one is computed
    /// and thrown away — so this is the only field that distinguishes a
    /// preview's summary from a real backup's (issue #43).
    public let dryRun: Bool?

    enum CodingKeys: String, CodingKey {
        case filesNew = "files_new"
        case filesChanged = "files_changed"
        case filesUnmodified = "files_unmodified"
        case dirsNew = "dirs_new"
        case dirsChanged = "dirs_changed"
        case dirsUnmodified = "dirs_unmodified"
        case dataAdded = "data_added"
        case dataAddedPacked = "data_added_packed"
        case totalFilesProcessed = "total_files_processed"
        case totalBytesProcessed = "total_bytes_processed"
        case totalDuration = "total_duration"
        case backupStart = "backup_start"
        case backupEnd = "backup_end"
        case snapshotID = "snapshot_id"
        case dryRun = "dry_run"
    }
}

/// One entry of `restic forget --json`: the snapshots of one host and set of
/// folders, sorted by what the policy does with them. Only the removals are
/// read, and restic writes `null` when there are none.
public struct ResticForgetGroup: Decodable, Sendable {
    public struct Snapshot: Decodable, Sendable {
        public let id: String
    }

    public let remove: [Snapshot]?
}

/// One entry of `restic snapshots --json`.
public struct ResticSnapshot: Decodable, Identifiable, Sendable {
    public let id: String
    public let shortID: String?
    public let time: Date
    public let parent: String?
    public let tree: String?
    public let paths: [String]
    public let hostname: String?
    public let username: String?
    public let programVersion: String?
    public let summary: BackupSummary?

    enum CodingKeys: String, CodingKey {
        case id
        case shortID = "short_id"
        case time
        case parent
        case tree
        case paths
        case hostname
        case username
        case programVersion = "program_version"
        case summary
    }
}

/// A `message_type: "status"` line from `restic restore --json`.
public struct RestoreStatusMessage: Decodable, Sendable {
    public let percentDone: Double
    public let totalFiles: Int?
    public let filesRestored: Int?
    public let totalBytes: Int64?
    public let bytesRestored: Int64?
    public let secondsRemaining: Int?

    enum CodingKeys: String, CodingKey {
        case percentDone = "percent_done"
        case totalFiles = "total_files"
        case filesRestored = "files_restored"
        case totalBytes = "total_bytes"
        case bytesRestored = "bytes_restored"
        case secondsRemaining = "seconds_remaining"
    }
}

/// The final `message_type: "summary"` line from `restic restore --json`.
/// Note: `total_files` counts directories too, not just files.
public struct RestoreSummary: Decodable, Sendable {
    public let totalFiles: Int?
    public let filesRestored: Int
    public let totalBytes: Int64?
    public let bytesRestored: Int64?

    enum CodingKeys: String, CodingKey {
        case totalFiles = "total_files"
        case filesRestored = "files_restored"
        case totalBytes = "total_bytes"
        case bytesRestored = "bytes_restored"
    }
}

/// A decoded event from the `restic restore --json` stream.
public enum RestoreProgressEvent: Sendable {
    case status(RestoreStatusMessage)
    case summary(RestoreSummary)
}

/// `restic cat config --json` output — decoding it successfully proves the
/// supplied password opens the repository.
public struct ResticRepoConfig: Decodable, Sendable {
    public let version: Int
    public let id: String

    enum CodingKeys: String, CodingKey {
        case version
        case id
    }
}

/// A lock in the repository, as `restic cat lock` prints it. restic also
/// names the host, the user and the process there. Only the time is read:
/// two Macs can have the same hostname, and then a process id says nothing.
public struct ResticLock: Decodable, Sendable {
    /// When the lock was taken or last renewed.
    public let time: Date

    /// How long restic lets a lock go without being renewed before it calls
    /// it stale, on any machine. While it runs, restic renews its lock every
    /// five minutes.
    public static let abandonedAfter: TimeInterval = 30 * 60

    /// True once nobody has renewed the lock for that long.
    public func isAbandoned(at now: Date) -> Bool {
        now.timeIntervalSince(time) > Self.abandonedAfter
    }

    /// The ids in the output of `restic list locks`.
    public static func ids(inListing listing: Data) -> [String] {
        String(decoding: listing, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
    }
}

/// `restic stats --json` output.
public struct ResticStats: Decodable, Sendable {
    public let totalSize: Int64
    public let totalFileCount: Int
    public let snapshotsCount: Int

    enum CodingKeys: String, CodingKey {
        case totalSize = "total_size"
        case totalFileCount = "total_file_count"
        case snapshotsCount = "snapshots_count"
    }
}

/// The `message_type: "exit_error"` JSON line restic ≥0.17 writes to stderr on fatal errors.
public struct ResticExitError: Decodable, Sendable {
    public let code: Int
    public let message: String

    enum CodingKeys: String, CodingKey {
        case code
        case message
    }
}

/// A `message_type: "error"` JSON line on restic's stderr — one per item it
/// could not read, written *before* the run ends. This is the only place
/// restic says **which** file it choked on; the trailing `exit_error` line
/// only carries a summary that names no file at all.
///
/// Captured from restic 0.19.1 (`Fixtures/backup-permission-denied.stderr.jsonl`):
///
///     {"message_type":"error","error":{"message":"open /…/b.txt: permission denied"},
///      "during":"archival","item":"/…/b.txt"}
///
/// `item` is absent on some errors, which is why the nested message is the
/// fallback — uglier, but never empty.
public struct ResticSourceErrorMessage: Decodable, Sendable {
    public struct Payload: Decodable, Sendable {
        public let message: String

        enum CodingKeys: String, CodingKey {
            case message
        }
    }

    public let messageType: String
    public let error: Payload?
    public let item: String?

    enum CodingKeys: String, CodingKey {
        case messageType = "message_type"
        case error
        case item
    }

    /// The path restic could not read, or its raw sentence when restic named
    /// no item.
    public var unreadableItem: String? {
        item ?? error?.message
    }
}

/// One `message_type: "node"` line from `restic ls --json`: a single entry in
/// a snapshot, in the order restic walked it — parents before their children.
///
/// Captured from restic 0.19.1 (`Fixtures/ls-nested.jsonl`):
///
///     {"name":"b.txt","type":"file","path":"/…/docs/b.txt","uid":502,"size":7,
///      "mode":420,"permissions":"-rw-r--r--","mtime":"…","message_type":"node"}
///
/// Two things only the capture settles: `size` is present on files and absent
/// on directories *and* symlinks, and a symlink carries **no** `linktarget` at
/// all. Neither may be treated as a given.
public struct ResticLsNode: Decodable, Sendable, Hashable {
    public let name: String
    /// restic's own type string, kept as a string rather than decoded into an
    /// enum on purpose: the walk can also emit `dev`, `chardev`, `fifo`,
    /// `socket` and `irregular`, and throwing on one of those would drop a
    /// real entry out of the tree — and a file the user cannot see is a file
    /// they cannot restore.
    public let type: String
    /// Absolute, as stored in the snapshot — which is also what
    /// `restore --include` expects.
    public let path: String
    public let size: Int64?
    public let mtime: Date?
    public let linkTarget: String?

    enum CodingKeys: String, CodingKey {
        case name, type, path, size, mtime
        case linkTarget = "linktarget"
    }

    public var isDirectory: Bool { type == "dir" }
    public var isSymlink: Bool { type == "symlink" }
}

/// A decoded line of the `restic ls --json` stream.
public enum ResticLsEvent: Sendable {
    case snapshot(ResticSnapshot)
    case node(ResticLsNode)
}

/// One `message_type: "change"` line from `restic diff --json`: a path that
/// differs between the two snapshots, and how.
///
/// Captured from restic 0.19.1 (`Fixtures/diff.jsonl`):
///
///     {"message_type":"change","path":"/…/docs/report.txt","modifier":"M"}
///
/// The path is absolute as stored in the snapshot, like `ls` reports it, but
/// a folder's ends in `/`. What the modifiers mean is `SnapshotChanges`'s
/// business. The run ends with a `statistics` line, which nothing reads.
public struct ResticDiffChange: Decodable, Sendable, Equatable {
    public let path: String
    public let modifier: String

    public init(path: String, modifier: String) {
        self.path = path
        self.modifier = modifier
    }

    enum CodingKeys: String, CodingKey {
        case path
        case modifier
    }
}

/// A decoded event from the `restic backup --json` stream.
public enum BackupProgressEvent: Sendable {
    case status(BackupStatusMessage)
    case summary(BackupSummary)
}

/// Shared JSON decoding configuration for restic output.
public enum ResticJSON {
    /// restic emits ISO 8601 timestamps with fractional seconds and a zone
    /// offset (e.g. "2026-08-14T22:20:53.835558+03:00"), which the stock
    /// `.iso8601` strategy cannot parse.
    public static let decoder: JSONDecoder = {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = fractional.date(from: string) ?? plain.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unrecognized restic date: \(string)"
            )
        }
        return decoder
    }()

    /// Decode one line of the `restic restore --json` stream.
    /// Returns nil for lines that are not progress events.
    public static func decodeRestoreEvent(fromLine line: String) -> RestoreProgressEvent? {
        guard let data = line.data(using: .utf8),
              let envelope = try? decoder.decode(ResticMessageEnvelope.self, from: data)
        else { return nil }

        switch envelope.messageType {
        case "status":
            return (try? decoder.decode(RestoreStatusMessage.self, from: data)).map { .status($0) }
        case "summary":
            return (try? decoder.decode(RestoreSummary.self, from: data)).map { .summary($0) }
        default:
            return nil
        }
    }

    /// Decode one line of the `restic backup --json` stream.
    /// Returns nil for lines that are not progress events (e.g. verbose messages).
    public static func decodeProgressEvent(fromLine line: String) -> BackupProgressEvent? {
        guard let data = line.data(using: .utf8),
              let envelope = try? decoder.decode(ResticMessageEnvelope.self, from: data)
        else { return nil }

        switch envelope.messageType {
        case "status":
            return (try? decoder.decode(BackupStatusMessage.self, from: data)).map { .status($0) }
        case "summary":
            return (try? decoder.decode(BackupSummary.self, from: data)).map { .summary($0) }
        default:
            return nil
        }
    }

    /// Every item restic reported as unreadable on stderr, in the order it
    /// reported them. Non-JSON lines (a human reading the same run sees
    /// `warning: …` in a terminal) are ignored, as is the closing
    /// `exit_error` line, which names no item.
    ///
    /// A run that cannot read a whole protected folder can produce one of
    /// these per file, so callers must expect a long list — and thousands of
    /// files means thousands of lines here, all of which restic writes before
    /// it exits.
    public static func unreadableItems(inStderr stderr: String) -> [String] {
        stderr.split(separator: "\n").compactMap { line in
            guard let data = line.data(using: .utf8),
                  let error = try? decoder.decode(ResticSourceErrorMessage.self, from: data),
                  error.messageType == "error"
            else { return nil }
            return error.unreadableItem
        }
    }

    /// One line of the `restic ls --json` stream: the snapshot header first
    /// (same shape `restic snapshots --json` uses), then one node per entry.
    /// Returns nil for anything else, including the empty trailing line.
    public static func decodeLsEvent(fromLine line: String) -> ResticLsEvent? {
        guard let data = line.data(using: .utf8),
              let envelope = try? decoder.decode(ResticMessageEnvelope.self, from: data)
        else { return nil }

        switch envelope.messageType {
        case "snapshot":
            return (try? decoder.decode(ResticSnapshot.self, from: data)).map { .snapshot($0) }
        case "node":
            return (try? decoder.decode(ResticLsNode.self, from: data)).map { .node($0) }
        default:
            return nil
        }
    }

    /// Decode one line of the `restic diff --json` stream. Returns nil for
    /// lines that are not changes, the closing `statistics` among them.
    public static func decodeDiffChange(fromLine line: String) -> ResticDiffChange? {
        guard let data = line.data(using: .utf8),
              let envelope = try? decoder.decode(ResticMessageEnvelope.self, from: data),
              envelope.messageType == "change"
        else { return nil }
        return try? decoder.decode(ResticDiffChange.self, from: data)
    }
}
