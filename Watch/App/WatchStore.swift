import Foundation
import Observation
import WatchKit
import WidgetKit

/// The watch app's state and everything a tap can do. Each action is written to the journal on
/// disk first, so it survives the app being closed with no iPhone in reach, and then handed to
/// ``WatchConnector``. What the screens show is always the last snapshot with the journal on top.
@MainActor
@Observable
final class WatchStore {
    private(set) var state: WatchPersistedState
    /// Set once at launch; `nil` only in previews.
    var connector: WatchConnector?

    init(state: WatchPersistedState = WatchStateFile.load()) {
        self.state = state
    }

    var children: [WatchChildState] { state.children }
    var child: WatchChildState? { state.selectedChild }
    var hasSnapshot: Bool { state.snapshot != nil }
    var isSignedIn: Bool { state.snapshot?.signedIn ?? false }
    /// Entries neither the server nor the iPhone has yet.
    var pendingCount: Int { state.undelivered.count }

    func session(for timerID: UUID) -> BreastfeedingSession? { state.sessions[timerID] }

    func timer(_ id: UUID) -> TimerSummary? {
        children.flatMap { $0.timers }.first { $0.id == id }
    }

    /// The side the selected child's last feeding ended on, if known.
    var lastSide: BreastSide? {
        guard let child else { return nil }
        return WatchState.lastSide(of: child.lastFeeding, remembered: state.lastSides[child.id])
    }

    func select(childID: Int) {
        state.selectedChildID = childID
        persist()
    }

    // MARK: From the iPhone

    /// Take a snapshot from the iPhone, unless one built later is already here, and drop the
    /// journal entries it confirms.
    func adopt(_ snapshot: WatchSnapshot) {
        if let current = state.snapshot, current.generatedAt > snapshot.generatedAt { return }
        state.snapshot = snapshot
        let processed = Set(snapshot.processedActionIDs)
        state.journal.removeAll { processed.contains($0.id) }
        state.pruneDeliveries()
        // A session whose timer is gone everywhere (logged or discarded) is over, and one whose
        // start was corrected elsewhere follows it, so the saved feeding uses that start.
        let timers = Dictionary(state.children.flatMap(\.timers).map { ($0.id, $0) },
                                uniquingKeysWith: { first, _ in first })
        state.sessions = WatchState.reconcile(state.sessions, with: timers)
        persist()
        connector?.cancelTransfers(of: processed)
    }

    // MARK: Diaper

    /// Log a diaper change. Returns its record ID, for undo.
    @discardableResult
    func logChange(wet: Bool, solid: Bool, at time: Date = .now) -> UUID? {
        guard let child else { return nil }
        let recordID = UUID()
        enqueue(.logChange(recordID: recordID, childID: child.id, time: time, wet: wet, solid: solid))
        return recordID
    }

    /// Take back a record logged from the watch.
    func undo(recordID: UUID) {
        enqueue(.deleteRecord(recordID: recordID))
    }

    // MARK: Breastfeeding

    /// Start a breastfeeding on `side` now. Returns the timer ID.
    @discardableResult
    func startFeeding(side: BreastSide, at start: Date = .now) -> UUID? {
        guard let child else { return nil }
        if let running = child.feedingTimer {
            // Started elsewhere while the side picker was open: keep the side that was tapped.
            if state.sessions[running.id] == nil { setSide(side, for: running) }
            return running.id
        }
        let timerID = UUID()
        state.sessions[timerID] = BreastfeedingSession(timerID: timerID, side: side, start: start)
        enqueue(.startTimer(timerID: timerID, childID: child.id, activity: .feeding, start: start))
        return timerID
    }

    /// Say which side a feeding started elsewhere is on. It counts from the timer's start.
    func setSide(_ side: BreastSide, for timer: TimerSummary) {
        state.sessions[timer.id] = BreastfeedingSession(timerID: timer.id, side: side, start: timer.start)
        persist()
    }

    func switchSide(timerID: UUID, at date: Date = .now) {
        guard var session = state.sessions[timerID] else { return }
        session.switchSide(at: date)
        state.sessions[timerID] = session
        persist()
    }

    /// The baby latched only now: count from here.
    func restartFeeding(timerID: UUID, at date: Date = .now) {
        if var session = state.sessions[timerID] {
            session.restart(at: date)
            state.sessions[timerID] = session
        }
        enqueue(.setTimerStart(timerID: timerID, start: date))
    }

    /// Correct when a timer started.
    func moveStart(timerID: UUID, to date: Date) {
        if var session = state.sessions[timerID] {
            session.moveStart(to: date)
            state.sessions[timerID] = session
        }
        enqueue(.setTimerStart(timerID: timerID, start: date))
    }

    /// Log the feeding and end its timer. Returns the record ID.
    @discardableResult
    func finishFeeding(timer: TimerSummary, end: Date, method: WatchFeedingMethod) -> UUID? {
        guard let childID = timer.childID ?? child?.id else { return nil }
        let session = state.sessions[timer.id]
        let start = session?.start ?? timer.start
        let end = max(end, start)
        let notes = method == .bothBreasts ? session.flatMap { WatchFormat.sideNotes($0, until: end) } : nil
        let recordID = UUID()
        let feeding = WatchFeeding(childID: childID, start: start, end: end,
                                   type: WatchFeedingType.breastMilk, method: method.rawValue, notes: notes)
        if let side = method.side ?? session?.side(at: end) {
            let duration = method == .bothBreasts ? session?.durations(until: end)[side] : nil
            state.lastSides[childID] = RememberedSide(recordID: recordID, side: side, duration: duration)
        }
        state.sessions[timer.id] = nil
        enqueue(.finishTimer(timerID: timer.id, recordID: recordID, record: .feeding(feeding)))
        return recordID
    }

    /// Log a sleep or tummy time timer as it stands. Returns the record ID.
    @discardableResult
    func finishTimer(_ timer: TimerSummary, end: Date = .now) -> UUID? {
        guard let childID = timer.childID ?? child?.id else { return nil }
        let record: WatchRecord
        switch timer.activity {
        case .sleep: record = .sleep(childID: childID, start: timer.start, end: max(end, timer.start))
        case .tummyTime: record = .tummyTime(childID: childID, start: timer.start, end: max(end, timer.start))
        default: return nil
        }
        let recordID = UUID()
        enqueue(.finishTimer(timerID: timer.id, recordID: recordID, record: record))
        return recordID
    }

    func discard(timerID: UUID) {
        state.sessions[timerID] = nil
        enqueue(.discardTimer(timerID: timerID))
    }

    // MARK: Delivery bookkeeping (WatchConnector)

    func recordDirect(_ result: WatchDirectResult, for actionID: UUID) {
        state.direct[actionID] = result
        persist()
    }

    func markTransferred(_ actionID: UUID, plain: Bool) {
        state.transferred.insert(actionID)
        if plain { state.plainTransfers.insert(actionID) } else { state.plainTransfers.remove(actionID) }
        persist()
    }

    func markMessaged(plain ids: [UUID]) {
        guard !ids.isEmpty else { return }
        state.plainMessages.formUnion(ids)
        persist()
    }

    /// A plain transfer was taken back from the system's queue.
    func untransfer(_ actionID: UUID) {
        state.transferred.remove(actionID)
        state.plainTransfers.remove(actionID)
        persist()
    }

    // MARK: Plumbing

    private func enqueue(_ command: WatchAction.Command) {
        let action = WatchAction(command: command, server: state.snapshot?.server)
        state.journal.append(action)
        persist()
        connector?.deliver(action)
    }

    private func persist() {
        WatchStateFile.save(state)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// Short haptics, the only feedback a dark room needs.
enum Haptics {
    static func success() { WKInterfaceDevice.current().play(.success) }
    static func start() { WKInterfaceDevice.current().play(.start) }
    static func stop() { WKInterfaceDevice.current().play(.stop) }
    static func click() { WKInterfaceDevice.current().play(.click) }
}
