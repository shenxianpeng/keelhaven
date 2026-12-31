import Foundation

/// Loads and saves the plan list as JSON in Application Support (or a custom
/// directory, used by tests). Writes are atomic; secrets never pass through here.
///
/// A save never deletes what a load could not read. Plans this version does
/// not understand (written by a newer one, or damaged) are written back as
/// they were, and a file that cannot be read at all is renamed, not replaced.
public actor PlanStore {
    private enum FileState {
        case notLoaded
        /// `unreadable` holds the plans that failed to decode, as raw JSON.
        case loaded(unreadable: [Any])
        case unreadable
    }

    private let fileURL: URL
    private var fileState = FileState.notLoaded

    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Keelhaven", isDirectory: true)
    }

    public init(directory: URL = PlanStore.defaultDirectory()) {
        self.fileURL = directory.appendingPathComponent("plans.json")
    }

    /// How many plans the last `load()` had to leave out.
    public var unreadablePlanCount: Int { unreadablePlans.count }

    /// The names of those plans, where even that much could be read.
    public var unreadablePlanNames: [String] {
        unreadablePlans.compactMap { ($0 as? [String: Any])?["name"] as? String }
    }

    /// Returns every plan that can be read. Throws only when the file as a
    /// whole cannot be.
    public func load() throws -> [BackupPlan] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            fileState = .loaded(unreadable: [])
            return []
        }
        fileState = .unreadable
        let data = try Data(contentsOf: fileURL)
        guard let entries = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var plans: [BackupPlan] = []
        var unreadable: [Any] = []
        for entry in entries {
            let entryData = try JSONSerialization.data(withJSONObject: entry, options: .fragmentsAllowed)
            if let plan = try? Self.decoder.decode(BackupPlan.self, from: entryData) {
                plans.append(plan)
            } else {
                unreadable.append(entry)
            }
        }
        fileState = .loaded(unreadable: unreadable)
        return plans
    }

    public func save(_ plans: [BackupPlan]) throws {
        if case .notLoaded = fileState {
            // Find out what is there before writing over it.
            _ = try? load()
        }
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if case .unreadable = fileState {
            // Throws rather than overwriting when the rename fails.
            try FileManager.default.moveItem(at: fileURL, to: unusedURLForUnreadableFile())
            fileState = .loaded(unreadable: [])
        }
        var data = try Self.encoder.encode(plans)
        if !unreadablePlans.isEmpty {
            let readable = try plans.map {
                try JSONSerialization.jsonObject(with: Self.encoder.encode($0))
            }
            data = try JSONSerialization.data(
                withJSONObject: readable + unreadablePlans, options: [.prettyPrinted, .sortedKeys]
            )
        }
        try data.write(to: fileURL, options: .atomic)
    }

    private var unreadablePlans: [Any] {
        if case .loaded(let unreadable) = fileState { return unreadable }
        return []
    }

    /// `plans-unreadable.json`, or the first numbered name that is free.
    private func unusedURLForUnreadableFile() -> URL {
        let directory = fileURL.deletingLastPathComponent()
        var url = directory.appendingPathComponent("plans-unreadable.json")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("plans-unreadable-\(number).json")
            number += 1
        }
        return url
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
