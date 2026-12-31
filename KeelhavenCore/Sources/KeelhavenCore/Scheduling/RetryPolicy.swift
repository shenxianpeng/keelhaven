import Foundation

/// When a failed backup is tried again, kept timer-free like SchedulePolicy.
/// Without it a failure used up the plan's slot: a weekly backup that found
/// its drive unplugged waited a whole week for the next one.
public enum RetryPolicy {
    /// The wait after the first, second and every later failure in a row.
    /// Short at first, for a network still coming up after sleep, then hourly
    /// for a drive that stays unplugged.
    static let delays: [TimeInterval] = [5 * 60, 15 * 60, 60 * 60]

    /// `record`, with the next attempt filled in if `error` may pass on its own.
    ///
    /// `now` is when the run ended, not when it began: restic keeps trying an
    /// unreachable server for up to 15 minutes, and a retry counted from the
    /// start would be due the moment that gives up, holding every other plan
    /// back.
    public static func schedulingRetry(
        for record: BackupRunRecord,
        after error: ResticError?,
        previous: BackupRunRecord?,
        now: Date
    ) -> BackupRunRecord {
        guard error?.mayPassOnItsOwn == true else { return record }
        let attempts = (previous?.failedAttempts ?? 0) + 1
        var record = record
        record.failedAttempts = attempts
        record.retryAt = now.addingTimeInterval(delays[min(attempts, delays.count) - 1])
        return record
    }
}
