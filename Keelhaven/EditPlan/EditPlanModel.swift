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
    /// Where the plan's repository is. Shown locked, never edited here.
    private var destination: Destination?

    func load(from plan: BackupPlan) {
        destination = plan.destination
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

    /// The listed folders the plan's own repository is stored in. The wizard
    /// refuses that pairing from the destination's side; here the destination
    /// is fixed, so the folder is what has to go.
    var sourcesContainingRepository: [String] {
        destination?.sourcesContainingRepository(sourcePaths) ?? []
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !sourcePaths.isEmpty
            && sourcesContainingRepository.isEmpty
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
