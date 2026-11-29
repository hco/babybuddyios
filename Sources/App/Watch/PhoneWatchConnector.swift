import Foundation
import OSLog
import SwiftData
import UIKit
import WatchConnectivity

/// The iPhone end of the Apple Watch link.
///
/// Receives the watch's actions, applies them to the local store (``WatchActionApplier``) and
/// hands them to the normal sync, then tells the watch what the store now holds
/// (``WatchSnapshotBuilder``) through the application context. It also hands the watch the
/// server credentials, so the watch can write to the server itself when it reaches it.
///
/// Actions arrive twice by design: a queued `transferUserInfo` the system delivers whenever it
/// can, and, while the iPhone is reachable, a `sendMessage` carrying every action the watch hasn't
/// seen confirmed, which also wakes this app in the background. Each path keeps the watch's order,
/// so an action is only ever applied after the ones before it. ``ProcessedLog`` drops repeats.
@MainActor
final class PhoneWatchConnector: NSObject {
    nonisolated static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "BabyBuddy", category: "watch")

    private let container: ModelContainer
    private let processed = ProcessedLog()
    private var lastSent: WatchSnapshot?
    /// The credentials last handed to the watch in this launch; `.some(nil)` for "signed out".
    private var lastSentCredentials: WatchCredentials??
    private var pendingPush: Task<Void, Never>?

    /// Whether the app is signed in to a server.
    var isSignedIn: @MainActor () -> Bool = { false }
    /// The server and token the watch may use, `nil` when it may not (signed out, demo).
    var credentials: @MainActor () -> WatchCredentials? = { nil }
    /// Sync and refresh what depends on the store. Run after the watch changed something.
    var afterChange: @MainActor () async -> Void = {}

    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    init(container: ModelContainer) {
        self.container = container
        super.init()
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    private var watchIsThere: Bool {
        guard let session else { return false }
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    // MARK: Snapshot and credentials

    /// Send the watch the current state, if it differs from what it last got, and the credentials
    /// if they changed. Cheap to call.
    ///
    /// `force` sends both even when unchanged, and even while the session says no watch app is
    /// installed: the watch just asked, so it is there, whatever the session still believes.
    func pushSnapshot(force: Bool = false) {
        guard let session else { return }
        guard force || watchIsThere else {
            Self.log.debug("Snapshot not sent: activated \(session.activationState == .activated), paired \(session.isPaired), watch app installed \(session.isWatchAppInstalled)")
            return
        }
        if force {
            lastSent = nil
            lastSentCredentials = nil
        }
        pushCredentials()
        let snapshot = makeSnapshot()
        if let lastSent, lastSent.sameContent(as: snapshot) { return }
        guard let data = try? WatchCoding.encoder.encode(snapshot) else { return }
        do {
            try session.updateApplicationContext([WatchWire.snapshot: data])
            lastSent = snapshot
            Self.log.info("Snapshot sent: \(snapshot.children.count) children, signed in \(snapshot.signedIn)")
        } catch {
            // Not delivered; the next change tries again.
            Self.log.error("Snapshot not delivered: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Queue the credentials for the watch when they differ from what this launch sent. A queued
    /// transfer, not the application context, which the system keeps in plain sight.
    private func pushCredentials() {
        guard let session else { return }
        let current = credentials()
        if let lastSentCredentials, lastSentCredentials == current { return }
        let data = current.flatMap { try? WatchCoding.encoder.encode($0) } ?? Data()
        session.transferUserInfo([WatchWire.credentials: data])
        lastSentCredentials = .some(current)
    }

    /// ``pushSnapshot`` once a burst of saves has settled.
    func schedulePush() {
        pendingPush?.cancel()
        pendingPush = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.pushSnapshot()
        }
    }

    private func makeSnapshot() -> WatchSnapshot {
        WatchSnapshotBuilder.build(
            context: container.mainContext, server: AppSession.cachedServer, signedIn: isSignedIn(),
            lastServerSync: SharedDefaults.lastSyncDate,
            selectedChildID: SharedDefaults.selectedChildID, processed: processed.recent)
    }

    // MARK: Actions

    /// Apply the actions not seen before, in order, each with what it already did on the server.
    /// Returns whether the store changed.
    @discardableResult
    func apply(_ actions: [WatchAction], direct: [UUID: WatchDirectResult] = [:]) -> Bool {
        let applier = WatchActionApplier(context: container.mainContext)
        var changed = false
        let server = AppSession.cachedServer
        for action in actions where !processed.contains(action.id) {
            // Made for a server this iPhone has since left: its child IDs would land on the wrong
            // child here. Marked processed so the watch drops it.
            if action.belongs(toServer: server), applier.apply(action, direct: direct[action.id]) { changed = true }
            processed.insert(action.id)
        }
        return changed
    }

    /// Apply delivered actions, answer with a snapshot, and sync in the background.
    private func receive(_ actions: [WatchAction], direct: [UUID: WatchDirectResult],
                         pull: Bool = false) -> [String: Any] {
        let changed = apply(actions, direct: direct)
        let reply = replyPayload()
        pushSnapshot()
        if changed || pull { runAfterChange() }
        return reply
    }

    private func replyPayload() -> [String: Any] {
        var reply: [String: Any] = [:]
        if let data = try? WatchCoding.encoder.encode(makeSnapshot()) { reply[WatchWire.snapshot] = data }
        // The reply is the quickest way to the watch after a sign-in.
        reply[WatchWire.credentials] = credentials().flatMap { try? WatchCoding.encoder.encode($0) } ?? Data()
        return reply
    }

    /// Run ``afterChange`` with background time: the watch's message may be what launched the app.
    private func runAfterChange() {
        let background = BackgroundTime()
        background.begin()
        Task {
            await afterChange()
            pushSnapshot()
            background.end()
        }
    }

    /// Sync when the watch opens and the last pull is more than two minutes old, so the watch sees
    /// what the other parent logged.
    private func refreshIfStale() {
        guard isSignedIn() else { return }
        if let last = SharedDefaults.lastSyncDate, Date.now.timeIntervalSince(last) < 120 { return }
        runAfterChange()
    }

    nonisolated private static func decodeActions(_ data: Data?) -> [WatchAction] {
        guard let data else { return [] }
        return (try? WatchCoding.decoder.decode([WatchAction].self, from: data)) ?? []
    }

    nonisolated private static func decodeDirect(_ data: Data?) -> [UUID: WatchDirectResult] {
        guard let data else { return [:] }
        return (try? WatchCoding.decoder.decode([UUID: WatchDirectResult].self, from: data)) ?? [:]
    }
}

extension PhoneWatchConnector: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Self.log.info("Session activated: state \(activationState.rawValue), paired \(session.isPaired), watch app installed \(session.isWatchAppInstalled), error \(error?.localizedDescription ?? "none", privacy: .public)")
        Task { @MainActor in self.pushSnapshot() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // The user switched to another watch: start a session with it.
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Self.log.info("Watch state changed: paired \(session.isPaired), watch app installed \(session.isWatchAppInstalled)")
        Task { @MainActor in
            self.lastSent = nil
            self.lastSentCredentials = nil
            self.pushSnapshot()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if WatchSnapshotRequest.isRequest(userInfo) {
            Self.log.info("The watch asked for a snapshot")
            Task { @MainActor in self.pushSnapshot(force: true) }
            return
        }
        guard let data = userInfo[WatchWire.action] as? Data,
              let action = try? WatchCoding.decoder.decode(WatchAction.self, from: data) else { return }
        let result = (userInfo[WatchWire.direct] as? Data)
            .flatMap { try? WatchCoding.decoder.decode(WatchDirectResult.self, from: $0) }
        Task { @MainActor in
            _ = self.receive([action], direct: result.map { [action.id: $0] } ?? [:])
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        let actions = Self.decodeActions(message[WatchWire.actions] as? Data)
        let direct = Self.decodeDirect(message[WatchWire.direct] as? Data)
        let isHello = message[WatchWire.hello] != nil
        let pull = message[WatchWire.pull] != nil
        Task { @MainActor in
            let reply = self.receive(actions, direct: direct, pull: pull)
            if isHello && !pull { self.refreshIfStale() }
            replyHandler(reply)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let actions = Self.decodeActions(message[WatchWire.actions] as? Data)
        let direct = Self.decodeDirect(message[WatchWire.direct] as? Data)
        Task { @MainActor in _ = self.receive(actions, direct: direct) }
    }
}

/// A `UIApplication` background task, ended once, whichever comes first: the work or the expiry.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    func begin() {
        id = UIApplication.shared.beginBackgroundTask(withName: "watch-sync") { [self] in
            MainActor.assumeIsolated { self.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// The IDs of watch actions already applied, newest last, kept across launches. The newest ones
/// go back to the watch in every snapshot so it can drop them from its journal.
@MainActor
final class ProcessedLog {
    private static let key = "watchProcessedActionIDs"
    /// How many IDs are kept, and how many travel in a snapshot.
    static let capacity = 300

    private let defaults: UserDefaults
    private var ids: [UUID]
    private var lookup: Set<UUID>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ids = (defaults.stringArray(forKey: Self.key) ?? []).compactMap(UUID.init(uuidString:))
        lookup = Set(ids)
    }

    var recent: [UUID] { ids }

    func contains(_ id: UUID) -> Bool { lookup.contains(id) }

    func insert(_ id: UUID) {
        guard lookup.insert(id).inserted else { return }
        ids.append(id)
        if ids.count > Self.capacity {
            let dropped = ids.prefix(ids.count - Self.capacity)
            dropped.forEach { lookup.remove($0) }
            ids.removeFirst(dropped.count)
        }
        defaults.set(ids.map(\.uuidString), forKey: Self.key)
    }
}
