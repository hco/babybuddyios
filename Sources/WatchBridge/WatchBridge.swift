import Foundation

// The vocabulary the iPhone app and the Apple Watch app speak over WatchConnectivity.
//
// This folder compiles into the iOS app, the watch app and the watch complications, so it stays
// Foundation-only: no SwiftData, no SwiftUI, nothing from `Sources/Shared`.
//
// The watch keeps its own journal of what was done on the wrist (``WatchAction``) and shows it on
// top of the last ``WatchSnapshot`` the iPhone sent. It sends each action straight to the Baby
// Buddy server when it can reach it, with credentials the iPhone handed over
// (``WatchCredentials``), and hands every action to the iPhone either way: one the server already
// has travels with its ``WatchDirectResult``, so the iPhone only records it, and any other one the
// iPhone applies and syncs like a local write. Every action carries IDs minted on the watch, so
// delivering one twice (the message path and the queued transfer both arrive) changes nothing.

/// Keys of the WatchConnectivity dictionaries. Values are JSON `Data` from ``WatchCoding``.
enum WatchWire {
    /// One ``WatchAction``, in a queued `transferUserInfo`.
    static let action = "action"
    /// Every unconfirmed ``WatchAction`` in order, in a `sendMessage` while the iPhone is reachable.
    static let actions = "actions"
    /// A `sendMessage` asking for the current ``WatchSnapshot`` (value: `true`).
    static let hello = "hello"
    /// A ``WatchSnapshot``, in the application context and in message replies.
    static let snapshot = "snapshot"
    /// ``WatchDirectResult``s by action ID, beside ``actions`` (a dictionary) or ``action`` (one).
    static let direct = "direct"
    /// ``WatchCredentials``, or empty `Data` once the iPhone is signed out.
    static let credentials = "credentials"
    /// A message asking the iPhone to pull now: the watch just wrote to the server itself.
    static let pull = "pull"
}

enum WatchCoding {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

// MARK: - Values

enum BreastSide: String, Codable, CaseIterable, Hashable {
    case left, right

    var other: BreastSide { self == .left ? .right : .left }
}

/// Baby Buddy's feeding `method` values the watch can log, raw values as the server spells them.
enum WatchFeedingMethod: String, Codable, CaseIterable, Hashable {
    case leftBreast = "left breast"
    case rightBreast = "right breast"
    case bothBreasts = "both breasts"
    case bottle = "bottle"

    init(side: BreastSide) {
        self = side == .left ? .leftBreast : .rightBreast
    }

    /// The single side this method names, `nil` for both or a bottle.
    var side: BreastSide? {
        switch self {
        case .leftBreast: return .left
        case .rightBreast: return .right
        case .bothBreasts, .bottle: return nil
        }
    }
}

/// Baby Buddy's feeding `type` for breastfeeding.
enum WatchFeedingType {
    static let breastMilk = "breast milk"
}

/// Matches `TimerActivity`'s raw values in the iOS app.
enum WatchTimerActivity: String, Codable, CaseIterable, Hashable {
    case feeding, sleep, tummyTime, pumping

    /// Whether the watch can log this timer from its start and end alone. Pumping needs an amount.
    var isLoggableFromWatch: Bool { self != .pumping }
}

struct WatchFeeding: Codable, Equatable, Hashable {
    var childID: Int
    var start: Date
    var end: Date
    var type: String
    var method: String
    var notes: String?
}

/// The record a finished timer is logged as.
enum WatchRecord: Codable, Equatable, Hashable {
    case feeding(WatchFeeding)
    case sleep(childID: Int, start: Date, end: Date)
    case tummyTime(childID: Int, start: Date, end: Date)
}

// MARK: - Actions (watch → iPhone)

/// Something done on the watch, for the iPhone to apply. `id` dedupes deliveries; the IDs inside
/// `command` become the `localID`s of the records the iPhone creates, so a later action (finish,
/// undo) can find them again.
struct WatchAction: Codable, Equatable, Identifiable, Hashable {
    let id: UUID
    let createdAt: Date
    let command: Command
    /// ``WatchSnapshot/server`` of the snapshot the action was made against. Child IDs only mean
    /// something on that server, so the iPhone drops an action meant for a server it has left.
    let server: String?

    init(id: UUID = UUID(), createdAt: Date = .now, command: Command, server: String? = nil) {
        self.id = id
        self.createdAt = createdAt
        self.command = command
        self.server = server
    }

    /// Whether the action was made for the server the iPhone's store belongs to now.
    func belongs(toServer current: String?) -> Bool { server == current }

    enum Command: Codable, Equatable, Hashable {
        case logChange(recordID: UUID, childID: Int, time: Date, wet: Bool, solid: Bool)
        case startTimer(timerID: UUID, childID: Int, activity: WatchTimerActivity, start: Date)
        case setTimerStart(timerID: UUID, start: Date)
        case finishTimer(timerID: UUID, recordID: UUID, record: WatchRecord)
        case discardTimer(timerID: UUID)
        case deleteRecord(recordID: UUID)
        /// Logs a finished record with no timer behind it, e.g. one side of a feeding when the
        /// baby switches breasts while the timer keeps running.
        case logRecord(recordID: UUID, record: WatchRecord)
        /// Moves a logged record's start and/or end. `nil` leaves that time as it is.
        case setRecordTimes(recordID: UUID, start: Date?, end: Date?)

        /// The timer or record this command acts on, which must already exist.
        var target: UUID? {
            switch self {
            case .logChange, .startTimer, .logRecord: return nil
            case let .setTimerStart(timerID, _), let .finishTimer(timerID, _, _), let .discardTimer(timerID):
                return timerID
            case let .deleteRecord(recordID), let .setRecordTimes(recordID, _, _): return recordID
            }
        }
    }
}

// MARK: - Snapshot (iPhone → watch)

/// What the iPhone knows, cut down to what the watch shows.
struct WatchSnapshot: Codable, Equatable {
    var generatedAt: Date
    /// Which server the iPhone's store belongs to (`AppSession.serverKey`), `nil` when none does.
    var server: String?
    /// Whether the iPhone is signed in to a server. Signed out, actions still queue on the iPhone.
    var signedIn: Bool
    var lastServerSync: Date?
    /// The child the iPhone's Home is on; the watch starts there until someone picks another.
    var selectedChildID: Int?
    var children: [Child]
    /// The most recent actions the iPhone has applied, so the watch can drop them from its journal.
    var processedActionIDs: [UUID]

    struct Child: Codable, Equatable, Identifiable {
        var id: Int
        var name: String
        /// Newest first, a few of each, so an undone record can fall back to the one before it.
        var feedings: [FeedingSummary]
        var changes: [ChangeSummary]
        var timers: [TimerSummary]
    }

    /// The same content, ignoring when it was built: the iPhone sends again only when this differs.
    func sameContent(as other: WatchSnapshot) -> Bool {
        var a = self, b = other
        a.generatedAt = .distantPast
        b.generatedAt = .distantPast
        return a == b
    }
}

struct FeedingSummary: Codable, Equatable, Hashable {
    var recordID: UUID
    var start: Date
    var end: Date
    var method: String
    var type: String
    /// The record's ID on the server, once it has one.
    var serverID: Int? = nil
    /// Whole minutes on each breast, for a feeding that used both and whose notes say how long
    /// (``SideNotes``). `nil` otherwise, and from an iPhone that doesn't send them yet.
    var leftMinutes: Int? = nil
    var rightMinutes: Int? = nil

    var feedingMethod: WatchFeedingMethod? { WatchFeedingMethod(rawValue: method) }
}

/// Reads the minutes per side back out of a feeding's notes. Baby Buddy stores one method, so
/// earlier versions logged a feeding that switched sides as both breasts with "Left 8 min, right
/// 6 min" in its notes, in the language of the device that logged it. Each side is its own
/// feeding now; this reads those older records.
enum SideNotes {
    private static let pattern = try! Regex(#"(\p{L}+)\s+(\d+)"#)

    /// The minutes for both sides, or `nil` unless the notes name each side once with a number.
    /// `names` holds what each side is called in every language the notes may be written in.
    static func minutes(in notes: String, names: [BreastSide: [String]]) -> [BreastSide: Int]? {
        var result: [BreastSide: Int] = [:]
        for match in notes.matches(of: pattern) {
            guard let word = match.output[1].substring.map(String.init),
                  let number = match.output[2].substring.flatMap({ Int($0) }),
                  let side = side(named: word, in: names) else { continue }
            if result[side] != nil { return nil }
            result[side] = number
        }
        return result.count == 2 ? result : nil
    }

    private static func side(named word: String, in names: [BreastSide: [String]]) -> BreastSide? {
        names.first { $0.value.contains { $0.caseInsensitiveCompare(word) == .orderedSame } }?.key
    }
}

struct ChangeSummary: Codable, Equatable, Hashable {
    var recordID: UUID
    var time: Date
    var wet: Bool
    var solid: Bool
    var serverID: Int? = nil
}

struct TimerSummary: Codable, Equatable, Hashable, Identifiable {
    var id: UUID
    var childID: Int?
    var activity: WatchTimerActivity?
    var name: String
    var start: Date
    var serverID: Int? = nil
}

// MARK: - Talking to the server

/// What the watch needs to reach the server itself. Sent by the iPhone over WatchConnectivity,
/// kept in the watch's keychain, and only used for actions made against the same `server`.
struct WatchCredentials: Codable, Equatable {
    struct Header: Codable, Equatable {
        var name: String
        var value: String
    }

    /// ``WatchSnapshot/server`` of the server these are for.
    var server: String
    var baseURL: URL
    var token: String
    var headers: [Header]
}

/// What an action did on the server when the watch sent it there itself.
struct WatchDirectResult: Codable, Equatable {
    /// A record the server now has, as it answered, under the local ID the watch gave it.
    struct Record: Codable, Equatable {
        /// The collection, e.g. `changes` (``WatchAPI``).
        var path: String
        var payload: Data

        var serverID: Int? {
            (try? JSONSerialization.jsonObject(with: payload) as? [String: Any])?["id"] as? Int
        }
    }

    var records: [UUID: Record] = [:]
    /// Local IDs whose server copy is gone (deleted, or already missing).
    var deleted: [UUID] = []
    /// Whether the whole action reached the server. A finish can stop after its timer's DELETE.
    var complete: Bool
}

/// Request bodies for Baby Buddy, shared by the watch (sending them) and the iPhone (queueing
/// them), so both send exactly the same thing.
enum WatchAPI {
    static let changes = "changes"
    static let timers = "timers"
    static let feedings = "feedings"
    static let sleep = "sleep"
    static let tummyTimes = "tummy-times"

    /// Full datetime with timezone and no fractional seconds, as `APIDate.isoDateTime` writes it.
    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func change(childID: Int, time: Date, wet: Bool, solid: Bool) -> [String: Any] {
        ["child": childID, "time": iso(time), "wet": wet, "solid": solid]
    }

    static func timer(childID: Int, activity: WatchTimerActivity, start: Date) -> [String: Any] {
        ["child": childID, "start": iso(start), "name": activity.timerName]
    }

    /// The body that moves a record's times; only the given ones.
    static func times(start: Date?, end: Date?) -> [String: Any] {
        var body: [String: Any] = [:]
        if let start { body["start"] = iso(start) }
        if let end { body["end"] = iso(end) }
        return body
    }

    /// The collection and body a finished timer is logged as.
    static func record(_ record: WatchRecord) -> (path: String, body: [String: Any]) {
        switch record {
        case let .feeding(feeding):
            var body: [String: Any] = [
                "child": feeding.childID, "start": iso(feeding.start), "end": iso(feeding.end),
                "type": feeding.type, "method": feeding.method,
            ]
            if let notes = feeding.notes, !notes.isEmpty { body["notes"] = notes }
            return (feedings, body)
        case let .sleep(childID, start, end):
            return (sleep, ["child": childID, "start": iso(start), "end": iso(end)])
        case let .tummyTime(childID, start, end):
            return (tummyTimes, ["child": childID, "start": iso(start), "end": iso(end)])
        }
    }
}

extension WatchTimerActivity {
    /// The name the server timer gets, as `TimerActivity.timerName` names it in the iOS app.
    var timerName: String {
        switch self {
        case .feeding: return "Feeding"
        case .sleep: return "Sleep"
        case .tummyTime: return "Tummy time"
        case .pumping: return "Pumping"
        }
    }
}
