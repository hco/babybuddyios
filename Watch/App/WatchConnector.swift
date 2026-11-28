import Foundation
import WatchConnectivity

/// The watch end of the iPhone link.
///
/// Every action goes out twice: as a queued `transferUserInfo`, which the system keeps on the
/// watch and delivers whenever the iPhone is next in reach (even after this app was closed), and,
/// when the iPhone is reachable now, as a message carrying the whole unconfirmed journal, whose
/// reply brings back a fresh snapshot within a second. The iPhone ignores what it has already
/// applied, so the two never double up.
@MainActor
final class WatchConnector: NSObject {
    private let store: WatchStore
    /// Actions handed to `transferUserInfo` since launch. After a relaunch the system's own
    /// outstanding list says what is still queued.
    private var transferred: Set<UUID> = []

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

    /// Queue every unconfirmed action that isn't queued yet, and send the journal if the iPhone is
    /// reachable. Safe to call often.
    func flush() {
        guard session.activationState == .activated else { return }
        let pending = store.state.pending
        let queued = Set(session.outstandingUserInfoTransfers.compactMap(Self.actionID))
        for action in pending where !queued.contains(action.id) && !transferred.contains(action.id) {
            guard let data = try? WatchCoding.encoder.encode(action) else { continue }
            session.transferUserInfo([WatchWire.action: data, "id": action.id.uuidString])
            transferred.insert(action.id)
        }
        guard session.isReachable else { return }
        if pending.isEmpty {
            send([WatchWire.hello: true])
        } else if let data = try? WatchCoding.encoder.encode(pending) {
            send([WatchWire.actions: data])
        }
    }

    /// Drop queued transfers the iPhone has already applied through the fast path.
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
            guard let data = reply[WatchWire.snapshot] as? Data,
                  let snapshot = try? WatchCoding.decoder.decode(WatchSnapshot.self, from: data) else { return }
            Task { @MainActor in self.store.adopt(snapshot) }
        }, errorHandler: { @Sendable _ in
            // Not reachable after all; the queued transfers still go.
        })
    }

    nonisolated private static func actionID(_ transfer: WCSessionUserInfoTransfer) -> UUID? {
        (transfer.userInfo["id"] as? String).flatMap(UUID.init(uuidString:))
    }

    nonisolated private static func snapshot(from context: [String: Any]) -> WatchSnapshot? {
        guard let data = context[WatchWire.snapshot] as? Data else { return nil }
        return try? WatchCoding.decoder.decode(WatchSnapshot.self, from: data)
    }
}

extension WatchConnector: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        let snapshot = Self.snapshot(from: session.receivedApplicationContext)
        Task { @MainActor in
            if let snapshot { self.store.adopt(snapshot) }
            self.flush()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let snapshot = Self.snapshot(from: applicationContext) else { return }
        Task { @MainActor in self.store.adopt(snapshot) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in self.flush() }
    }
}
