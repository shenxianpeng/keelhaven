import KeelhavenCore

/// A plan's at-a-glance health, distinct from `PlanRunState` because an idle
/// plan after a failed run and an idle plan that never ran both read as
/// "idle" there but need different colors/summaries here.
enum PlanHealth {
    case running
    case ok
    case neverBackedUp
    case needsAttention
}

extension BackupPlan {
    func health(runState: PlanRunState) -> PlanHealth {
        switch runState {
        case .running, .checking, .previewing, .pruning, .unlocking:
            return .running
        case .failed, .failedLocked, .failedUnreadable:
            return .needsAttention
        case .succeeded, .idle:
            // A failed integrity check outranks a good backup, also one that
            // finished just now: the backups exist but may not be restorable,
            // which is the one thing this dot must never show green for.
            if let lastCheck, !lastCheck.success { return .needsAttention }
            if case .succeeded = runState { return .ok }
            guard let lastRun else { return .neverBackedUp }
            return lastRun.success ? .ok : .needsAttention
        }
    }
}
