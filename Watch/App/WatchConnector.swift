import Foundation
import OSLog
import WatchConnectivity

/// Gets the watch's actions to the server: straight there when it can, through the iPhone when
/// it can't.
///
/// Each flush first sends the journal, oldest first, to the server itself, for as long as that
/// works (credentials from the iPhone, the server answering). It stops at the first action that
/// fails, so nothing is ever sent ahead of an action still waiting. Then every unconfirmed action
/// goes to the iPhone twice: as a queued `transferUserInfo`, which the system keeps on the watch
/// and delivers whenever the iPhone is next in reach, and, when it is reachable now, as a message
/// carrying the whole journal, whose reply brings back a fresh snapshot. An action the server
/// already has travels with its result, so the iPhone only records it; any other the iPhone sends.
@MainActor
final class WatchConnector: NSObject {
    nonisolated static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "BabyBuddyWatch", category: "watch")

    private let store: WatchStore
    private var isFlushing = false
    private var flushAgain = false

    private var session: WCSession { WCSession.default }

    init(store: WatchStore) {
        self.store = store
        super.init()
        store.connector = self
        session.delegate = self
        session.activate()
    }

    /// Send `action`, and with it anything still unconfirmed.
    func deliver(_ action: WatchAction) {
        flush()
    }

    /// Deliver what's unconfirmed. Safe to call often: one flush runs at a time.
    func flush() {
        guard !isFlushing else { flushAgain = true; return }
        isFlushing = true
        Task {
            repeat {
                flushAgain = false
                await sendToServer()
                relay()
            } while flushAgain
            isFlushing = false
        }
    }

    // MARK: Straight to the server

    private func sendToServer() async {
        guard let credentials = WatchKeychain.credentials else { return }
        let client = WatchServerClient(credentials: credentials)
        for action in store.state.pending {
            if let done = store.state.direct[action.id] {
                if done.complete { continue } else { break }
            }
            // Child IDs only mean something on the server the action was made for.
            guard action.server == credentials.server, takeBack(action.id) else { break }
            let target = action.command.target
                .flatMap { store.state.serverRef(for: $0) }
                .map { WatchServerClient.Ref(path: $0.path, id: $0.id) }
            if action.command.target != nil && target == nil { break }
            guard let result = await client.deliver(action, target: target) else { break }
            store.recordDirect(result, for: action.id)
            if !result.complete { break }
        }
    }

    /// Whether `actionID` may still go to the server directly: it hasn't been handed to the iPhone
    /// without a result, or that handover can still be taken back from the system's queue.
    private func takeBack(_ actionID: UUID) -> Bool {
        if store.state.plainMessages.contains(actionID) { return false }
        guard store.state.plainTransfers.contains(actionID) else { return true }
        guard session.activationState == .activated,
              let transfer = session.outstandingUserInfoTransfers.first(where: { Self.actionID($0) == actionID }),
              !transfer.isTransferring else { return false }
        transfer.cancel()
        store.untransfer(actionID)
        return true
    }

    // MARK: Through the iPhone

    private func relay() {
        guard session.activationState == .activated else {
            Self.log.info("Not relaying: session state \(self.session.activationState.rawValue)")
            // An activation that never completed: try again. Its completion flushes.
            if session.activationState == .notActivated { session.activate() }
            return
        }
        if WatchSnapshotRequest.shouldQueue(hasSnapshot: store.hasSnapshot,
                                            queued: session.outstandingUserInfoTransfers.map(\.userInfo)) {
            session.transferUserInfo(WatchSnapshotRequest.userInfo)
            Self.log.info("No snapshot yet: queued a request, iPhone reachable \(self.session.isReachable)")
        }
        let pending = store.state.pending
        let queued = Set(session.outstandingUserInfoTransfers.compactMap(Self.actionID))
        for action in pending where !queued.contains(action.id) && !store.state.transferred.contains(action.id) {
            guard let data = try? WatchCoding.encoder.encode(action) else { continue }
            var info: [String: Any] = [WatchWire.action: data, "id": action.id.uuidString]
            let result = store.state.direct[action.id]
            if let result, let encoded = try? WatchCoding.encoder.encode(result) { info[WatchWire.direct] = encoded }
            session.transferUserInfo(info)
            store.markTransferred(action.id, plain: result == nil)
        }
        guard session.isReachable else { return }
        if pending.isEmpty {
            send([WatchWire.hello: true])
            return
        }
        let results = store.state.direct.filter { id, _ in pending.contains { $0.id == id } }
        guard let actions = try? WatchCoding.encoder.encode(pending),
              let direct = try? WatchCoding.encoder.encode(results) else { return }
        send([WatchWire.actions: actions, WatchWire.direct: direct])
        store.markMessaged(plain: pending.map(\.id).filter { results[$0] == nil })
    }

    /// Drop queued transfers the iPhone has already applied through the message path.
    func cancelTransfers(of processed: Set<UUID>) {
        guard session.activationState == .activated else { return }
        for transfer in session.outstandingUserInfoTransfers {
            if let id = Self.actionID(transfer), processed.contains(id) { transfer.cancel() }
        }
    }

    /// Wait, briefly, for what the system is still delivering in a background launch.
    func waitForPendingContent() async {
        for _ in 0..<20 where session.activationState != .activated || session.hasContentPending {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func send(_ message: [String: Any]) {
        session.sendMessage(message, replyHandler: { @Sendable reply in
            let snapshot = Self.snapshot(from: reply)
            let credentials = Self.credentials(from: reply)
            Task { @MainActor in
                if let credentials { self.take(credentials) }
                if let snapshot { self.store.adopt(snapshot) }
            }
        }, errorHandler: { @Sendable error in
            // Not reachable after all; the queued transfers still go.
            Self.log.error("Message to the iPhone failed: \(error.localizedDescription, privacy: .public)")
        })
    }

    /// New credentials from the iPhone; `.some(nil)` means it signed out.
    private func take(_ credentials: WatchCredentials?) {
        guard WatchKeychain.credentials != credentials else { return }
        WatchKeychain.save(credentials)
        if credentials != nil { flush() }
    }

    nonisolated private static func actionID(_ transfer: WCSessionUserInfoTransfer) -> UUID? {
        (transfer.userInfo["id"] as? String).flatMap(UUID.init(uuidString:))
    }

    nonisolated private static func snapshot(from context: [String: Any]) -> WatchSnapshot? {
        guard let data = context[WatchWire.snapshot] as? Data else { return nil }
        return try? WatchCoding.decoder.decode(WatchSnapshot.self, from: data)
    }

    /// `nil` when the dictionary carries no credentials; `.some(nil)` when it says "signed out".
    nonisolated private static func credentials(from dictionary: [String: Any]) -> WatchCredentials?? {
        guard let data = dictionary[WatchWire.credentials] as? Data else { return nil }
        if data.isEmpty { return .some(nil) }
        guard let credentials = try? WatchCoding.decoder.decode(WatchCredentials.self, from: data) else { return nil }
        return .some(credentials)
    }
}

extension WatchConnector: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Self.log.info("Session activated: state \(activationState.rawValue), iPhone app installed \(session.isCompanionAppInstalled), reachable \(session.isReachable), error \(error?.localizedDescription ?? "none", privacy: .public)")
        let snapshot = Self.snapshot(from: session.receivedApplicationContext)
        Task { @MainActor in
            if let snapshot { self.store.adopt(snapshot) }
            self.flush()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let snapshot = Self.snapshot(from: applicationContext) else { return }
        Self.log.info("Snapshot received: \(snapshot.children.count) children, signed in \(snapshot.signedIn)")
        Task { @MainActor in self.store.adopt(snapshot) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let credentials = Self.credentials(from: userInfo) else { return }
        Task { @MainActor in self.take(credentials) }
    }

    nonisolated func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer,
                             error: Error?) {
        // A failed transfer leaves the system's queue: forget it, so the next flush queues it again.
        guard error != nil, let id = Self.actionID(userInfoTransfer) else { return }
        Task { @MainActor in self.store.untransfer(id) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Self.log.info("iPhone reachable: \(session.isReachable)")
        guard session.isReachable else { return }
        Task { @MainActor in self.flush() }
    }
}
