import Foundation
import KeelhavenCore
import Observation

/// Draft state for the Edit Plan window, seeded from the stored plan and
/// written back through `AppState.updatePlan` on Save. The four settings the
/// wizard also collects live in `options`, so both windows edit one model.
@MainActor
@Observable
final class EditPlanModel {
    var name = ""
    var sourcePaths: [String] = []
    var scheduleKind: ScheduleKind = .daily
    var dailyTime = Schedule.defaultDailyTime
    var weekday = Calendar.current.firstWeekday
    var hourInterval = Schedule.defaultHourInterval
    var options = PlanOptionsDraft()
    /// The SFTP key as typed. Only meaningful for an SFTP plan.
    var sftpIdentityFile = ""
    private var isSFTP = false

    func load(from plan: BackupPlan) {
        name = plan.name
        sourcePaths = plan.sourcePaths
        (scheduleKind, dailyTime, weekday, hourInterval) = plan.schedule.editorComponents
        options.load(from: plan)
        if case .sftp(let config) = plan.destination {
            isSFTP = true
            sftpIdentityFile = config.identityFile ?? ""
        } else {
            isSFTP = false
            sftpIdentityFile = ""
        }
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !sourcePaths.isEmpty
            && !(isSFTP && SSHKeyField.problem(with: sftpIdentityFile) != nil)
    }

    /// What Save writes: nil for "no particular key".
    var builtIdentityFile: String? {
        SSHKeyField.stored(sftpIdentityFile)
    }

    func builtSchedule() -> Schedule {
        Schedule(kind: scheduleKind, dailyTime: dailyTime, weekday: weekday, hours: hourInterval)
    }
}
