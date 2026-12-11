import Foundation

/// What changed from one snapshot to the next, read from `restic diff --json`,
/// and which paths a restore must be given to bring back only that.
///
/// restic 0.19.1 marks every changed path with a modifier (checked against
/// the binary — `Fixtures/diff.jsonl` — and against its `cmd_diff.go`):
///
/// - `+` added and `-` removed. An added or removed folder is listed, and so
///   is everything inside it, each on its own line.
/// - `M` a file whose contents changed. `M?` is the same with every piece of
///   metadata restic keeps unchanged — dates, size, inode — which restic
///   reads as possible bit rot rather than an edit.
/// - `T` a path that is now a different kind of thing: a file that became a
///   folder, or the reverse. restic does **not** list what is inside such a
///   folder, neither the new contents nor the old.
/// - `U` metadata only, printed for `--metadata` (`ResticCommand.diff`
///   passes it): permissions or dates changed, or — the reason for the flag
///   — a symlink now points somewhere else. Without the flag restic does not
///   report that link at all. A file whose contents changed is `M`, not
///   `MU`: `U` means nothing but the metadata.
///
/// A path that ends in `/` is a folder: in the newer snapshot, or for `-` in
/// the older one.
public struct SnapshotChanges: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case added
        case modified
        /// restic's `U` on anything but a folder: the same contents with
        /// other metadata, or a symlink with a new target.
        case metadataChanged
        case typeChanged
        case removed
    }

    public struct Entry: Equatable, Sendable {
        /// As restic printed it, trailing `/` and all.
        public let path: String
        public let kind: Kind
        /// restic's `M?`: the contents differ though nothing else does.
        public let possibleBitRot: Bool

        public var isDirectory: Bool { path.hasSuffix("/") }
    }

    /// Every change, in the order restic walked the two trees — a folder
    /// before what is inside it, and names in order within a folder.
    public private(set) var entries: [Entry] = []

    public init() {}

    public init(_ changes: some Sequence<ResticDiffChange>) {
        for change in changes {
            record(change)
        }
    }

    public mutating func record(_ change: ResticDiffChange) {
        let kind: Kind
        switch change.modifier {
        case "+":
            kind = .added
        case "-":
            kind = .removed
        case "U" where change.path.hasSuffix("/"):
            // A folder's own permissions or dates. Restoring it would mean
            // restoring everything inside it, and listing it would bury the
            // real changes under every folder a change touched, since each
            // of those has a new date too.
            return
        case "U":
            // A symlink retargeted, or a file's permissions or dates. The
            // restore brings it back as the newer snapshot has it.
            kind = .metadataChanged
        default:
            // `T`, `M`, `M?` — and anything a later restic adds. Taking an
            // unknown modifier for a change restores a file that perhaps did
            // not need it; ignoring it could leave out one that did.
            kind = change.modifier.contains("T") ? .typeChanged : .modified
        }
        entries.append(Entry(path: change.path, kind: kind, possibleBitRot: change.modifier == "M?"))
    }

    public var added: [Entry] { entries.filter { $0.kind == .added } }
    /// Contents, metadata or the kind of thing changed.
    public var modified: [Entry] { entries.filter { $0.kind != .added && $0.kind != .removed } }
    public var removed: [Entry] { entries.filter { $0.kind == .removed } }

    /// The paths to restore from the newer snapshot: everything added or
    /// changed, in restic's order.
    ///
    /// A folder that is new — added, or something else before — is new all
    /// the way down, so it is restored whole and what is inside it is left
    /// off the list. For a type change that is not a shortcut but the only
    /// way: restic does not list that folder's contents at all. Every other
    /// folder line is dropped too, since restoring a folder means restoring
    /// everything in it.
    ///
    /// No trailing `/`: restic matches a folder's pattern without one
    /// (`ResticCommand.restore`).
    public var restorePaths: [String] {
        var paths: [String] = []
        var wholeFolder: String?
        for entry in entries where entry.kind != .removed {
            if let wholeFolder, entry.path.hasPrefix(wholeFolder) {
                continue
            }
            if entry.isDirectory {
                wholeFolder = entry.path
                paths.append(String(entry.path.dropLast()))
            } else {
                paths.append(entry.path)
            }
        }
        return paths
    }
}

/// The paths a restore is to bring back, written the way restic will read
/// them.
///
/// Most go in a file for `--include-file`. A list of changes can run to
/// hundreds of thousands of paths, more than a command line holds. The few
/// that no line of that file can name go on the command line instead.
public struct RestoreIncludeList: Equatable, Sendable {
    public enum Pattern: Equatable, Sendable {
        /// A line for the include file, already escaped.
        case line(String)
        /// A raw path for `--include`.
        case argument(String)
    }

    public let patterns: [Pattern]

    public init(paths: some Sequence<String>) {
        patterns = paths.map { path in
            Self.includeFileLine(for: path).map(Pattern.line) ?? .argument(path)
        }
    }

    init(patterns: [Pattern]) {
        self.patterns = patterns
    }

    public var isEmpty: Bool { patterns.isEmpty }

    public var fileLines: [String] {
        patterns.compactMap { pattern in
            if case .line(let line) = pattern { return line }
            return nil
        }
    }

    public var arguments: [String] {
        patterns.compactMap { pattern in
            if case .argument(let path) = pattern { return path }
            return nil
        }
    }

    /// The include file's contents: one pattern per line.
    public var fileContents: String {
        fileLines.map { $0 + "\n" }.joined()
    }

    /// The list cut into pieces of at most `size` patterns, in order.
    ///
    /// restic checks every entry it walks against every pattern, so one long
    /// list costs time in proportion to its square. Measured against restic
    /// 0.19.1 on a local repository: 40 000 files took 33 s as one list,
    /// 16 s as eight lists of 5 000, 24 s as twenty of 2 000 — past that,
    /// starting restic again for each piece costs more than it saves. Paths
    /// that sit together in the snapshot stay together in a piece, so each
    /// restic run walks only its own corner of the tree.
    public func batches(ofAtMost size: Int) -> [RestoreIncludeList] {
        precondition(size > 0)
        return stride(from: 0, to: patterns.count, by: size).map { start in
            RestoreIncludeList(patterns: Array(patterns[start..<min(start + size, patterns.count)]))
        }
    }

    /// `path` as a line of an `--include-file`, or nil when no line can name
    /// it.
    ///
    /// restic does three things to each line before matching it, and each one
    /// breaks real file names. Checked against 0.19.1, where the unescaped
    /// lines restored the wrong files or none at all:
    ///
    /// - It is a glob, as on the command line: `\ * ? [ ]` are escaped with a
    ///   backslash (`ResticCommand.literalPattern`).
    /// - `$NAME` and `${NAME}` are replaced from the environment: a file
    ///   called `$HOME.txt` matched nothing. `$$` is how a line spells `$`.
    /// - Whitespace is trimmed from both ends. A path starts with `/`, so only
    ///   the end matters, but it matters on every Mac: the file behind a
    ///   custom folder icon is called `Icon\r`, and its trimmed line restored
    ///   a file called `Icon` instead. Trailing whitespace is written as a
    ///   one-character class, `[\r]`, which no trimming reaches.
    ///
    /// A newline is the one thing a line cannot hold. Those paths go on the
    /// command line, where none of the above happens.
    public static func includeFileLine(for path: String) -> String? {
        let scalars = Array(path.unicodeScalars)
        guard !scalars.contains("\n") else { return nil }

        var trailingWhitespace = 0
        while trailingWhitespace < scalars.count,
              scalars[scalars.count - 1 - trailingWhitespace].properties.isWhitespace {
            trailingWhitespace += 1
        }

        var line = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            if index >= scalars.count - trailingWhitespace {
                line.append(contentsOf: "[\(scalar)]".unicodeScalars)
                continue
            }
            if "\\*?[]".unicodeScalars.contains(scalar) {
                line.append("\\")
            } else if scalar == "$" {
                line.append("$")
            }
            line.append(scalar)
        }
        return String(line)
    }
}
