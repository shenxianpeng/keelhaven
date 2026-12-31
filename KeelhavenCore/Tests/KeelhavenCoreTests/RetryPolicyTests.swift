import XCTest
@testable import KeelhavenCore

final class RetryPolicyTests: XCTestCase {
    private let ended = Date(timeIntervalSince1970: 1_800_000_000)
    private let driveMissing = ResticError.repositoryDoesNotExist(message: "")

    private func failure(startedAt: Date) -> BackupRunRecord {
        BackupRunRecord(date: startedAt, success: false, errorMessage: "failed")
    }

    private func retry(_ error: ResticError?, after previous: BackupRunRecord? = nil) -> BackupRunRecord {
        RetryPolicy.schedulingRetry(for: failure(startedAt: ended), after: error, previous: previous, now: ended)
    }

    private func weeklyPlan(lastRun: BackupRunRecord) -> BackupPlan {
        BackupPlan(
            name: "Weekly", sourcePaths: ["/tmp"], destination: .local(path: "/Volumes/Backup/repo"),
            schedule: .weekly(weekday: 1, hour: 21, minute: 0), lastRun: lastRun
        )
    }

    // MARK: - Delays

    func testWaitsLongerAfterEachFailureUpToAnHour() {
        var previous: BackupRunRecord?
        var delays: [TimeInterval] = []
        for attempt in 1...5 {
            let record = retry(driveMissing, after: previous)
            XCTAssertEqual(record.failedAttempts, attempt)
            delays.append(record.retryAt!.timeIntervalSince(ended))
            previous = record
        }
        XCTAssertEqual(delays, [300, 900, 3600, 3600, 3600])
    }

    func testASuccessStartsTheCountAgain() {
        let success = BackupRunRecord(date: ended, success: true)
        XCTAssertEqual(retry(driveMissing, after: success).failedAttempts, 1)
    }

    func testKeepsTheRestOfTheRecord() {
        let record = retry(driveMissing)
        XCTAssertEqual(record.date, ended)
        XCTAssertFalse(record.success)
        XCTAssertEqual(record.errorMessage, "failed")
    }

    // MARK: - Which failures

    func testRetriesOnlyWhatMayPassOnItsOwn() {
        for error in [driveMissing, .repositoryLocked(message: ""), .commandFailed(exitCode: 1, message: "")] {
            XCTAssertNotNil(retry(error).retryAt, "\(error)")
        }
        let needsAPerson: [ResticError] = [
            .binaryNotFound, .repositoryAlreadyExists(message: ""), .wrongPassword(message: ""),
            .someSourcesUnreadable(paths: [], totalUnreadable: 0, message: ""), .outputDecodingFailed(message: ""),
        ]
        for error in needsAPerson {
            XCTAssertNil(retry(error).retryAt, "\(error)")
        }
        // Not a restic failure at all, such as a Keychain that said no.
        XCTAssertNil(retry(nil).retryAt)
    }

    // MARK: - The schedule

    func testAFailedWeeklyBackupIsDueAgainMinutesLater() {
        let plan = weeklyPlan(lastRun: retry(driveMissing))
        XCTAssertFalse(SchedulePolicy.isDue(plan, now: ended.addingTimeInterval(299)))
        XCTAssertTrue(SchedulePolicy.isDue(plan, now: ended.addingTimeInterval(300)))
    }

    /// Stopping a run by hand must not start it again (issue #78).
    func testAFailureWithoutARetryWaitsForTheSchedule() {
        let plan = weeklyPlan(lastRun: failure(startedAt: ended))
        XCTAssertFalse(SchedulePolicy.isDue(plan, now: ended.addingTimeInterval(3600)))
    }

    func testTheScheduledTimeWinsWhenItComesFirst() {
        var plan = weeklyPlan(lastRun: failure(startedAt: ended))
        plan.schedule = .hourly
        plan.lastRun?.retryAt = ended.addingTimeInterval(7200)
        XCTAssertEqual(SchedulePolicy.nextRun(for: plan), ended.addingTimeInterval(3600))
    }

    // MARK: - Drives

    func testKnowsWhichVolumesAPlanUses() {
        var plan = weeklyPlan(lastRun: failure(startedAt: ended))
        XCTAssertTrue(plan.usesVolume(at: "/Volumes/Backup"))
        XCTAssertTrue(plan.usesVolume(at: "/Volumes/Backup/"))
        XCTAssertFalse(plan.usesVolume(at: "/Volumes/Back"))

        plan.sourcePaths = ["/Volumes/Photos"]
        plan.destination = .rest(RESTConfig(url: "http://127.0.0.1:8000/"))
        XCTAssertTrue(plan.usesVolume(at: "/Volumes/Photos"))
        XCTAssertFalse(plan.usesVolume(at: "/Volumes/Backup"))
    }
}
