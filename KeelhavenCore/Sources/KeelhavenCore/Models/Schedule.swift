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

    /// The choices for `.everyHours`. All divide a day, so the runs keep
    /// landing near the same times of day.
    public static let hourIntervals = [2, 3, 4, 6, 8, 12]
}
