import Foundation
import Observation

/// One-tap logging from Home: breastfeeding by side and diapers by kind.
///
/// Baby Buddy keeps one feeding `method` per record and no sides, so a breastfeeding started on
/// Home keeps its sides on this device (``BreastfeedingSessions``), as the Apple Watch does: one
/// side is logged as that breast, both as "both breasts" with the minutes per side in the notes.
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

    /// The feeding a session is logged as, from its start to `end`.
    static func feedingPayload(childID: Int, session: BreastfeedingSession, end: Date,
                               keeping base: [String: Any] = [:]) -> [String: Any] {
        var payload = base
        payload["child"] = childID
        payload["start"] = APIDate.isoDateTime.string(from: session.start)
        payload["end"] = APIDate.isoDateTime.string(from: max(end, session.start))
        payload["type"] = FeedingType.breastMilk.rawValue
        payload["method"] = session.method(until: end).rawValue
        payload["notes"] = sideNotes(session, until: end) ?? ""
        return payload
    }

    /// "Left 8 min, right 6 min", first side first, for a feeding that used both sides.
    static func sideNotes(_ session: BreastfeedingSession, until end: Date) -> String? {
        guard session.method(until: end) == .bothBreasts else { return nil }
        let minutes = session.minutes(until: end)
        let first = session.side(at: session.start)
        let second = first.other
        return String(localized: "\(sideName(first)) \(minutes[first] ?? 0) min, \(sideName(second).lowercased()) \(minutes[second] ?? 0) min")
    }

    /// A finished feeding with its sides set again by hand: one side the whole time, or `first`
    /// until `switchAt` and the other side after it.
    static func session(start: Date, end: Date, sides: Sides, first: BreastSide,
                        switchAt: Date) -> BreastfeedingSession {
        switch sides {
        case .left, .right:
            return BreastfeedingSession(timerID: UUID(), side: sides == .left ? .left : .right, start: start)
        case .both:
            var session = BreastfeedingSession(timerID: UUID(), side: first, start: start)
            session.switchSide(at: min(max(switchAt, start), end))
            return session
        }
    }

    enum Sides: String, CaseIterable, Identifiable {
        case both, left, right
        var id: String { rawValue }

        var label: String {
            switch self {
            case .both: return String(localized: "Both sides")
            case .left: return String(localized: "Only left")
            case .right: return String(localized: "Only right")
            }
        }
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
