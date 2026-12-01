import Foundation
import SwiftData

/// Applies a ``WatchAction`` to the local store.
///
/// An action the watch could not send to the server itself goes through ``LocalRepository``, so
/// it is queued and synced exactly like a write made on the iPhone. One the server already has
/// arrives with its ``WatchDirectResult``: its records are stored as synced, under the watch's IDs,
/// and nothing is queued, so it never reaches the server twice.
///
/// Idempotent: the watch names every record it asks for, and an action whose record already
/// exists (or whose target is already gone) changes nothing. The connector also skips action IDs
/// it has seen, so this is the second line of defence, not the only one.
@MainActor
struct WatchActionApplier {
    let context: ModelContext

    /// Apply `action`, which the watch may already have sent to the server (`direct`). Returns
    /// whether the store changed.
    @discardableResult
    func apply(_ action: WatchAction, direct: WatchDirectResult? = nil) -> Bool {
        var changed = false
        if let direct {
            for id in direct.deleted { changed = forget(id) || changed }
            for (id, record) in direct.records {
                changed = storeSynced(record, localID: id, timerActivity: Self.timerActivity(of: action)) || changed
            }
            if direct.complete {
                try? context.save()
                return changed
            }
        }
        return queue(action, timerAlreadyGone: direct?.deleted.isEmpty == false) || changed
    }

    // MARK: Queued through the repository

    private func queue(_ action: WatchAction, timerAlreadyGone: Bool) -> Bool {
        let repo = LocalRepository(context: context)
        switch action.command {
        case let .logChange(recordID, childID, time, wet, solid):
            guard LocalStore.fetch(localID: recordID, in: context) == nil else { return false }
            let payload = WatchAPI.change(childID: childID, time: time, wet: wet, solid: solid)
            return repo.create(kind: .change, payload: payload, source: .watch, localID: recordID) != nil

        case let .startTimer(timerID, childID, activity, start):
            guard LocalStore.fetch(localID: timerID, in: context) == nil else { return false }
            let timerActivity = TimerActivity(rawValue: activity.rawValue) ?? .feeding
            let payload = WatchAPI.timer(childID: childID, activity: activity, start: start)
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
            let (path, payload) = WatchAPI.record(record)
            let kind = EntityKind.allCases.first { $0.path == path } ?? .feeding
            // A running timer already deleted here is gone, just not synced yet.
            if let timer = LocalStore.fetch(localID: timerID, in: context), timer.kind == .timer,
               timer.syncState != .pendingDelete || timer.stoppedAt != nil {
                let activity = TimerActivity(timer: timer)?.rawValue ?? "other"
                let logged = repo.convertTimer(timer, to: kind, payload: payload,
                                               source: .watch, localID: recordID)
                Analytics.timerStopped(activity: activity, source: .watch)
                return logged != nil
            }
            guard let logged = repo.create(kind: kind, payload: payload, source: .watch,
                                           localID: recordID) else { return false }
            // The watch stopped the timer on the server itself, so this is no duplicate.
            if timerAlreadyGone { return true }
            // The timer is gone here: another device logged or discarded it while the watch still
            // showed it running. Saving it again would most likely be a duplicate, so the record
            // waits in Pending Changes with the same choice a stale timer from the iPhone gets.
            if let create = pendingMutation(for: logged.localID) {
                create.fail(LocalRepository.staleTimerMessage, disposition: .blockedStaleTimer)
                try? context.save()
            }
            return true

        case let .logRecord(recordID, record):
            guard LocalStore.fetch(localID: recordID, in: context) == nil else { return false }
            let (path, payload) = WatchAPI.record(record)
            let kind = EntityKind.allCases.first { $0.path == path } ?? .feeding
            return repo.create(kind: kind, payload: payload, source: .watch, localID: recordID) != nil

        case let .setRecordTimes(recordID, start, end):
            guard let entity = LocalStore.fetch(localID: recordID, in: context),
                  entity.syncState != .pendingDelete else { return false }
            var payload = entity.payloadObject
            for (key, value) in WatchAPI.times(start: start, end: end) { payload[key] = value }
            repo.update(entity, payload: payload)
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

    // MARK: Already on the server

    /// Store a record the server already has as synced under `localID`. A copy a pull brought in
    /// first takes the watch's ID, so later actions from the watch find it.
    private func storeSynced(_ record: WatchDirectResult.Record, localID: UUID, timerActivity: EntityKind?) -> Bool {
        guard let kind = EntityKind.allCases.first(where: { $0.path == record.path }),
              let object = try? JSONSerialization.jsonObject(with: record.payload) as? [String: Any],
              let serverID = object["id"] as? Int else { return false }

        let entity: LocalEntity
        if let mine = LocalStore.fetch(localID: localID, in: context) {
            entity = mine
        } else if let pulled = LocalStore.fetch(kind: kind, serverID: serverID, in: context) {
            if pulled.syncState == .synced, pendingMutation(for: pulled.localID) == nil {
                pulled.localID = localID
            }
            entity = pulled
        } else {
            entity = LocalEntity(localID: localID, kind: kind, serverID: serverID, childID: nil,
                                 timestamp: .distantPast, payload: record.payload, syncState: .synced,
                                 timerActivityRaw: timerActivity?.rawValue)
            context.insert(entity)
        }
        // An edit made on the iPhone and not yet pushed wins; it goes out with the next sync.
        if entity.syncState != .synced, pendingMutation(for: entity.localID) != nil { return false }
        TimerPush.reconcile(record.payload, into: entity)
        if kind == .timer, entity.timerActivityRaw == nil { entity.timerActivityRaw = timerActivity?.rawValue }
        return true
    }

    /// Drop a record whose server copy is gone, with anything queued for it.
    private func forget(_ localID: UUID) -> Bool {
        guard let entity = LocalStore.fetch(localID: localID, in: context) else { return false }
        if let pending = pendingMutation(for: localID) { context.delete(pending) }
        context.delete(entity)
        return true
    }

    private static func timerActivity(of action: WatchAction) -> EntityKind? {
        guard case let .startTimer(_, _, activity, _) = action.command else { return nil }
        return TimerActivity(rawValue: activity.rawValue)?.convertKind
    }

    private func pendingMutation(for localID: UUID) -> PendingMutation? {
        var descriptor = FetchDescriptor<PendingMutation>(predicate: #Predicate { $0.localID == localID })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }
}
