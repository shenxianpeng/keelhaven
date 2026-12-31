import Foundation

/// When a backup plan should run. Kept deliberately small: hourly, every few
/// hours, daily, weekly — no monthly (a 30-day loss window is not a backup)
/// and no minutes.
public enum Schedule: Codable, Hashable, Sendable {
    case hourly
    /// Every `hours` hours, counted from the last backup like `.hourly`
    /// (issue #113). The app offers only `hourIntervals`.
    case everyHours(Int)
    case daily(hour: Int, minute: Int)
    /// `weekday` follows the Calendar convention: 1 = Sunday … 7 = Saturday.
    case weekly(weekday: Int, hour: Int, minute: Int)

    /// The intervals the app offers under one "Every N hours" choice. All
    /// divide a day, so the runs keep landing near the same times of day.
    /// 1 is stored as `.hourly`, see `init(everyHours:)`.
    public static let hourIntervals = [1, 2, 3, 4, 6, 8, 12]

    /// Every `hours` hours. One hour is the long-standing `.hourly`, so a plan
    /// set to it still loads in versions from before `.everyHours` existed.
    public init(everyHours hours: Int) {
        self = hours == 1 ? .hourly : .everyHours(hours)
    }

    /// How many hours apart the runs are, or nil for a daily or weekly plan.
    public var hourInterval: Int? {
        switch self {
        case .hourly: return 1
        case .everyHours(let hours): return hours
        case .daily, .weekly: return nil
        }
    }
}
