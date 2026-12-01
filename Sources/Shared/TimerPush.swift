import Foundation
import SwiftData

/// Best-effort immediate delivery of a pending write to the server, callable from any
/// process — notably the widget/intents extension, which can't run the `@MainActor`
/// `SyncEngine`. Every widget timer action is a create, or a stopped timer's DELETE, and neither
/// needs `SyncEngine`'s GET-before-write conflict checks: a create can't conflict, and a timer the
/// user just stopped goes whatever changed on it. On any failure it leaves the mutation queued
/// for the app's next sync.
enum TimerPush {
    /// How long a claimed-but-undelivered write is skipped by the app's push loop, so the app
    /// and the extension don't both `POST` the same record. After this it's treated as a stale
    /// claim (e.g. the extension was killed mid-push) and delivered normally.
    static let claimWindow: TimeInterval = 30

    /// Deliver the pending create for `localID` now, if signed in. Best-effort and silent.
    ///
    /// A parked row (``QueueItem/isBlocked``) is never sent from here: the app owns that verdict
    /// and the user's recovery choice, and a stale-timer create in particular must go out at most
    /// once more, on the user's say-so. The extension only ever pushes what it just created.
    @MainActor
    static func pushCreate(localID: UUID, in context: ModelContext,
                           client: APIClient? = KeychainStore.load().map { APIClient(config: $0) }) async {
        guard let client else { return }
        let descriptor = FetchDescriptor<PendingMutation>(
            predicate: #Predicate { $0.localID == localID && $0.opRaw == "create" })
        guard let mutation = try? context.fetch(descriptor).first, !mutation.isBlocked,
              LocalStore.fetch(localID: localID, in: context) != nil else { return }

        mutation.claimedAt = .now // tell the app's push loop to skip this briefly
        try? context.save()

        let sent = Sent(mutation)
        do {
            let response = try await client.createRaw(path: sent.kind.path, body: sent.payload)
            settle(sent, response: response, in: context)
            try? context.save()
        } catch {
            mutation.claimedAt = nil // release so the app retries on its next sync
            try? context.save()
        }
    }

    /// Deliver the queued DELETE that stops the timer `localID`, if signed in. Best-effort, like
    /// ``pushCreate``, and sent first: a 404 parks the create logged from the timer as a likely
    /// duplicate, so ``pushCreate`` then leaves it alone.
    @MainActor
    static func pushTimerDelete(localID: UUID, in context: ModelContext,
                                client: APIClient? = KeychainStore.load().map { APIClient(config: $0) }) async {
        guard let client else { return }
        let descriptor = FetchDescriptor<PendingMutation>(
            predicate: #Predicate { $0.localID == localID && $0.opRaw == "delete" })
        guard let mutation = try? context.fetch(descriptor).first, !mutation.isBlocked,
              let serverID = mutation.serverID else { return }

        mutation.claimedAt = .now
        try? context.save()

        let repo = LocalRepository(context: context)
        do {
            // The same check as the app's: a moved start means another device restarted the
            // timer. Leave the DELETE queued for the app's sync, which raises the conflict.
            let current = try await client.getRaw(path: EntityKind.timer.path, id: serverID)
            guard LocalStore.timerStartUnchanged(current, mutation.baseSnapshot) else {
                mutation.claimedAt = nil
                try? context.save()
                return
            }
            try await client.deleteRaw(path: EntityKind.timer.path, id: serverID)
            repo.settleTimerDelete(mutation, alreadyGone: false)
        } catch APIError.notFound {
            repo.settleTimerDelete(mutation, alreadyGone: true)
        } catch {
            mutation.claimedAt = nil
        }
        try? context.save()
    }

    /// A create or update as it went out: the queue row may change, or go, while it is on its way.
    struct Sent {
        let mutationID: UUID
        let localID: UUID
        let kind: EntityKind
        let op: MutationOp
        let payload: Data
        let createdAt: Date

        @MainActor init(_ mutation: PendingMutation) {
            mutationID = mutation.id
            localID = mutation.localID
            kind = mutation.kind
            op = mutation.op
            payload = mutation.payload
            createdAt = mutation.createdAt
        }
    }

    /// Settle a create or update the server answered with `response`. Shared with `SyncEngine`.
    ///
    /// The app keeps working while a request is out, so the queue may have moved on by the time the
    /// answer lands:
    /// - The row's payload changed (an edit coalesced into it): the server holds what was sent, not
    ///   what the record says now. The row stays queued, as an update of the server's copy, and the
    ///   record keeps its newer fields.
    /// - The row was replaced (a delete queued meanwhile): that row now acts on the server's copy.
    /// - The record was deleted here before its create was answered, or the timer it created was
    ///   stopped: the server's copy is unwanted, so its DELETE is queued in the create's place.
    @MainActor
    static func settle(_ sent: Sent, response: Data, in context: ModelContext) {
        let body = (try? JSONSerialization.jsonObject(with: response) as? [String: Any]) ?? [:]
        let serverID = body["id"] as? Int
        let entity = LocalStore.fetch(localID: sent.localID, in: context)
        let localID = sent.localID
        let pending = (try? context.fetch(FetchDescriptor<PendingMutation>(
            predicate: #Predicate { $0.localID == localID }))) ?? []

        if let mutation = pending.first(where: { $0.id == sent.mutationID }) {
            guard mutation.payload != sent.payload else {
                if let entity { reconcile(response, into: entity) }
                context.delete(mutation)
                return
            }
            mutation.claimedAt = nil
            actOnServerCopy(mutation, response: response, serverID: serverID, entity: entity)
            return
        }
        if let replacement = pending.first {
            actOnServerCopy(replacement, response: response, serverID: serverID, entity: entity)
            return
        }
        let stoppedTimer = entity?.kind == .timer && entity?.stoppedAt != nil
        if sent.op == .create, let serverID, entity == nil || stoppedTimer {
            if let entity {
                // Held for the DELETE, as any stopped timer with a server copy is, so a pull
                // before it goes out doesn't put the server's start back on the draft.
                entity.serverID = serverID
                entity.baseSnapshot = response
                entity.syncState = .pendingDelete
            } else {
                // Hidden, like any record being deleted, and holding the server id so a pull
                // before the DELETE doesn't bring the record back as a new one.
                context.insert(LocalEntity(
                    localID: sent.localID, kind: sent.kind, serverID: serverID,
                    childID: sent.kind.childID(from: body), timestamp: sent.kind.timestamp(from: body),
                    payload: response, syncState: .pendingDelete, baseSnapshot: response))
            }
            context.insert(PendingMutation(
                localID: sent.localID, kind: sent.kind, op: .delete, payload: Data("{}".utf8),
                baseSnapshot: response, serverID: serverID, createdAt: sent.createdAt))
            return
        }
        if let entity { reconcile(response, into: entity) }
    }

    /// Point a queued row at the server copy the answered write made: a create becomes an update
    /// of it, so it isn't posted twice. The record keeps its own, newer fields.
    @MainActor
    private static func actOnServerCopy(_ mutation: PendingMutation, response: Data, serverID: Int?,
                                        entity: LocalEntity?) {
        if mutation.op == .create {
            mutation.opRaw = MutationOp.update.rawValue
            if entity?.syncState == .pendingCreate { entity?.syncState = .pendingUpdate }
        }
        if let serverID { mutation.serverID = serverID }
        mutation.baseSnapshot = response
        if let serverID { entity?.serverID = serverID }
        entity?.baseSnapshot = response
    }

    /// Apply an authoritative server response onto a cached entity after a create. Shared with
    /// `SyncEngine` so the reconcile rules live in one place.
    static func reconcile(_ response: Data, into entity: LocalEntity) {
        guard let obj = try? JSONSerialization.jsonObject(with: response) as? [String: Any] else { return }
        entity.payload = response
        entity.baseSnapshot = response
        entity.serverID = obj["id"] as? Int
        entity.timestamp = entity.kind.timestamp(from: obj)
        entity.childID = entity.kind.childID(from: obj)
        entity.syncState = .synced
        entity.updatedAt = .now
    }
}
