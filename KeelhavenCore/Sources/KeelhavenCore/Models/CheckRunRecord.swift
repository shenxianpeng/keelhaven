import Foundation

/// Outcome of a repository integrity check, kept on the plan for the menu
/// bar and for the next-check due math.
public struct CheckRunRecord: Codable, Hashable, Sendable {
    public var date: Date
    public var success: Bool
    public var duration: TimeInterval?
    public var errorMessage: String?
    /// First bytes of the ids of packs found damaged. The next check reads
    /// these again: a new random sample could miss them and pass.
    public var damagedPacks: Set<UInt8>?

    public init(
        date: Date,
        success: Bool,
        duration: TimeInterval? = nil,
        errorMessage: String? = nil,
        damagedPacks: Set<UInt8>? = nil
    ) {
        self.date = date
        self.success = success
        self.duration = duration
        self.errorMessage = errorMessage
        self.damagedPacks = damagedPacks
    }
}
