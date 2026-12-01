import Foundation
import Observation

/// One-tap logging from Home: breastfeeding by side and diapers by kind.
///
/// Baby Buddy keeps one feeding `method` per record and no sides, so a breastfeeding started on
/// Home keeps its sides on this device (``BreastfeedingSessions``), as the Apple Watch does. Each
/// side is its own feeding of that breast: the side left is logged at the switch, and the timer
/// starts again then, so Done logs only the side running since.
enum HomeLog {
    /// A tap on the start card counts as the wrong side, not a switch, this long after the start.
    static let correctionWindow: TimeInterval = 60

    // MARK: Diapers

    enum Diaper: String, CaseIterable, Identifiable {
        case wet, solid, both

        var id: String { rawValue }
        var isWet: Bool { self != .solid }
        var isSolid: Bool { self != .wet }

        /// The kind a change record holds, `nil` for one that is neither wet nor solid.
        init?(payload: [String: Any]) {
            switch (payload["wet"] as? Bool ?? false, payload["solid"] as? Bool ?? false) {
            case (true, true): self = .both
            case (true, false): self = .wet
            case (false, true): self = .solid
            case (false, false): return nil
            }
        }

        var label: String {
            switch self {
            case .wet: return String(localized: "Wet")
            case .solid: return String(localized: "Solid")
            case .both: return String(localized: "Both", comment: "A diaper that is wet and solid")
            }
        }

        /// What VoiceOver reads on the button that logs it.
        var logLabel: String {
            switch self {
            case .wet: return String(localized: "Log wet diaper")
            case .solid: return String(localized: "Log solid diaper")
            case .both: return String(localized: "Log wet and solid diaper")
            }
        }
    }

    /// A change record's payload. The color only goes with a solid diaper.
    static func changePayload(childID: Int, time: Date, diaper: Diaper, color: DiaperColor? = nil,
                              keeping base: [String: Any] = [:]) -> [String: Any] {
        var payload = base
        payload["child"] = childID
        payload["time"] = APIDate.isoDateTime.string(from: time)
        payload["wet"] = diaper.isWet
        payload["solid"] = diaper.isSolid
        if diaper.isSolid, let color {
            payload["color"] = color.rawValue
        } else {
            // Baby Buddy's "no color" is an empty string.
            payload["color"] = ""
        }
        return payload
    }

    // MARK: Breastfeeding

    /// The side the last feeding ended on: what this device remembers for that very record, else
    /// the one side its method names. `nil` for both breasts logged elsewhere, or a bottle.
    static func lastSide(method: String?, recordID: UUID?, remembered: RememberedSide?) -> BreastSide? {
        if let remembered, let recordID, remembered.recordID == recordID { return remembered.side }
        return method.flatMap(WatchFeedingMethod.init(rawValue:))?.side
    }

    /// The side to offer next: the other one.
    static func nextSide(method: String?, recordID: UUID?, remembered: RememberedSide?) -> BreastSide? {
        lastSide(method: method, recordID: recordID, remembered: remembered)?.other
    }

    /// The feeding Done logs: the side running since the last switch, from then to `end`. Sides
    /// left earlier were logged at their switch.
    static func feedingPayload(childID: Int, session: BreastfeedingSession, end: Date,
                               keeping base: [String: Any] = [:]) -> [String: Any] {
        var payload = base
        payload["child"] = childID
        payload["start"] = APIDate.isoDateTime.string(from: session.currentSegmentStart)
        payload["end"] = APIDate.isoDateTime.string(from: max(end, session.currentSegmentStart))
        payload["type"] = FeedingType.breastMilk.rawValue
        payload["method"] = WatchFeedingMethod(side: session.currentSide).rawValue
        return payload
    }

    /// The feeding a side closed by a switch is logged as.
    static func segmentPayload(_ record: BreastfeedingSession.SegmentRecord, childID: Int) -> [String: Any] {
        [
            "child": childID,
            "start": APIDate.isoDateTime.string(from: record.start),
            "end": APIDate.isoDateTime.string(from: max(record.end, record.start)),
            "type": FeedingType.breastMilk.rawValue,
            "method": WatchFeedingMethod(side: record.side).rawValue,
        ]
    }

    /// The sides a session saved before sides were logged at the switch closed without a record,
    /// in order, each stamped with a new ID. Log them before the next switch or Done, or they'd be
    /// lost.
    static func unloggedSides(childID: Int, session: inout BreastfeedingSession)
        -> [(recordID: UUID, payload: [String: Any])] {
        session.logUnloggedClosedSegments { UUID() }.map { ($0.recordID, segmentPayload($0, childID: childID)) }
    }

    /// Move the last switch to `date`, for the "Switched earlier?" chips. Earlier is clamped by the
    /// session, so the side left keeps a second. A later time, back towards where the switch was
    /// tapped, lengthens the same record rather than logging another. `nil` without a logged side.
    static func moveSwitch(_ session: inout BreastfeedingSession, to date: Date) -> BreastfeedingSession.SwitchMove? {
        guard date > session.currentSegmentStart else { return session.moveLastSwitch(to: date) }
        var moved = session
        guard let undone = moved.undoLastSwitch() else { return nil }
        let record = moved.closeCurrent(at: date, recordID: undone.recordID)
        session = moved
        return BreastfeedingSession.SwitchMove(recordID: record.recordID, end: record.end)
    }

    static func sideName(_ side: BreastSide) -> String {
        side == .left ? String(localized: "Left") : String(localized: "Right")
    }

    /// "L" / "R".
    static func sideLetter(_ side: BreastSide) -> String {
        side == .left ? String(localized: "L", comment: "Left breast, one letter")
            : String(localized: "R", comment: "Right breast, one letter")
    }

    /// "14 min", rounded to the nearest minute, "<1 min" below one.
    static func minutes(_ interval: TimeInterval) -> String {
        let minutes = Int((interval / 60).rounded())
        if minutes < 1 { return String(localized: "<1 min") }
        return String(localized: "\(minutes) min")
    }

    /// "8:42" (minutes and seconds) for the time on one side.
    static func clock(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// The sides of each breastfeeding started on Home, by timer, and the side each child's last one
/// ended on. Kept in this app's own defaults: only this device knows them.
@MainActor @Observable
final class BreastfeedingSessions {
    static let shared = BreastfeedingSessions()

    private static let sessionsKey = "breastfeedingSessions"
    private static let lastSidesKey = "breastfeedingLastSides"

    private let defaults: UserDefaults
    private(set) var sessions: [UUID: BreastfeedingSession]
    private(set) var lastSides: [Int: RememberedSide]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sessions = Self.load([UUID: BreastfeedingSession].self, key: Self.sessionsKey, from: defaults) ?? [:]
        lastSides = Self.load([Int: RememberedSide].self, key: Self.lastSidesKey, from: defaults) ?? [:]
    }

    subscript(timerID: UUID) -> BreastfeedingSession? {
        get { sessions[timerID] }
        set {
            sessions[timerID] = newValue
            save(sessions, key: Self.sessionsKey)
        }
    }

    /// Forget sessions whose timer is no longer running here.
    func prune(keeping running: Set<UUID>) {
        let kept = sessions.filter { running.contains($0.key) }
        guard kept.count != sessions.count else { return }
        sessions = kept
        save(sessions, key: Self.sessionsKey)
    }

    /// Bring each session in line with where its timer starts now (``BreastfeedingSession/reconciled(timerStart:)``).
    /// One whose timer another device moved on is dropped, so Done here can't log its time twice.
    func reconcile(timerStarts: [UUID: Date]) {
        var changed = false
        for (timerID, session) in sessions {
            guard let start = timerStarts[timerID] else { continue }
            let next = session.reconciled(timerStart: start)
            guard next != session else { continue }
            sessions[timerID] = next
            changed = true
        }
        if changed { save(sessions, key: Self.sessionsKey) }
    }

    func remember(_ side: BreastSide, record: UUID, child: Int) {
        lastSides[child] = RememberedSide(recordID: record, side: side)
        save(lastSides, key: Self.lastSidesKey)
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String, from defaults: UserDefaults) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
