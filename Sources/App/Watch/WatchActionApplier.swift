import Foundation
import SwiftData

/// Applies a ``WatchAction`` to the local store through ``LocalRepository``, so a write from the
/// watch is queued and synced exactly like one made on the iPhone.
///
/// Idempotent: the watch names every record it asks for, and an action whose record already
/// exists (or whose target is already gone) changes nothing. The connector also skips action IDs
/// it has seen, so this is the second line of defence, not the only one.
@MainActor
struct WatchActionApplier {
    let context: ModelContext

    /// Apply `action`. Returns whether the store changed.
    @discardableResult
    func apply(_ action: WatchAction) -> Bool {
        let repo = LocalRepository(context: context)
        switch action.command {
        case let .logChange(recordID, childID, time, wet, solid):
            guard LocalStore.fetch(localID: recordID, in: context) == nil else { return false }
            let payload: [String: Any] = [
                "child": childID, "time": Self.iso(time), "wet": wet, "solid": solid,
            ]
            return repo.create(kind: .change, payload: payload, source: .watch, localID: recordID) != nil

        case let .startTimer(timerID, childID, activity, start):
            guard LocalStore.fetch(localID: timerID, in: context) == nil else { return false }
            let timerActivity = TimerActivity(rawValue: activity.rawValue) ?? .feeding
            let payload: [String: Any] = [
                "child": childID, "start": Self.iso(start), "name": timerActivity.timerName,
            ]
            let timer = repo.create(kind: .timer, payload: payload,
                                    timerActivity: timerActivity.convertKind, localID: timerID)
            if timer != nil { Analytics.timerStarted(activity: timerActivity.rawValue, source: .watch) }
            return timer != nil

        case let .setTimerStart(timerID, start):
            guard let timer = LocalStore.fetch(localID: timerID, in: context), timer.kind == .timer,
                  timer.syncState != .pendingDelete || timer.stoppedAt != nil else { return false }
            repo.setTimerStart(timer, to: start)
            return true

        case let .finishTimer(timerID, recordID, record):
            guard LocalStore.fetch(localID: recordID, in: context) == nil else { return false }
            let (kind, payload) = Self.payload(for: record)
            if let timer = LocalStore.fetch(localID: timerID, in: context), timer.kind == .timer {
                let activity = TimerActivity(timer: timer)?.rawValue ?? "other"
                let logged = repo.convertTimer(timer, to: kind, payload: payload,
                                               source: .watch, localID: recordID)
                Analytics.timerStopped(activity: activity, source: .watch)
                return logged != nil
            }
            // The timer is gone here: another device logged or discarded it while the watch still
            // showed it running. Saving it again would most likely be a duplicate, so the record
            // waits in Pending Changes with the same choice a stale timer from the iPhone gets.
            guard let logged = repo.create(kind: kind, payload: payload, source: .watch,
                                           localID: recordID) else { return false }
            let localID = logged.localID
            var descriptor = FetchDescriptor<PendingMutation>(
                predicate: #Predicate { $0.localID == localID })
            descriptor.fetchLimit = 1
            if let create = try? context.fetch(descriptor).first {
                create.fail(LocalRepository.staleTimerMessage, disposition: .blockedStaleTimer)
                try? context.save()
            }
            return true

        case let .discardTimer(timerID):
            guard let timer = LocalStore.fetch(localID: timerID, in: context), timer.kind == .timer
            else { return false }
            if timer.stoppedAt == nil { repo.stopTimer(timer) }
            repo.discardStoppedTimer(timer)
            return true

        case let .deleteRecord(recordID):
            guard let entity = LocalStore.fetch(localID: recordID, in: context),
                  entity.syncState != .pendingDelete else { return false }
            repo.delete(entity)
            return true
        }
    }

    /// The create payload for a finished timer's record.
    static func payload(for record: WatchRecord) -> (EntityKind, [String: Any]) {
        switch record {
        case let .feeding(feeding):
            var payload: [String: Any] = [
                "child": feeding.childID, "start": iso(feeding.start), "end": iso(feeding.end),
                "type": feeding.type, "method": feeding.method,
            ]
            if let notes = feeding.notes, !notes.isEmpty { payload["notes"] = notes }
            return (.feeding, payload)
        case let .sleep(childID, start, end):
            return (.sleep, ["child": childID, "start": iso(start), "end": iso(end)])
        case let .tummyTime(childID, start, end):
            return (.tummyTime, ["child": childID, "start": iso(start), "end": iso(end)])
        }
    }

    private static func iso(_ date: Date) -> String { APIDate.isoDateTime.string(from: date) }
}
