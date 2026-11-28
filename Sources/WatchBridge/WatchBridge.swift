import Foundation

// The vocabulary the iPhone app and the Apple Watch app speak over WatchConnectivity.
//
// This folder compiles into the iOS app, the watch app and the watch complications, so it stays
// Foundation-only: no SwiftData, no SwiftUI, nothing from `Sources/Shared`.
//
// The watch never talks to the Baby Buddy server. It keeps its own journal of what was done on
// the wrist (``WatchAction``), shows that journal on top of the last ``WatchSnapshot`` the iPhone
// sent, and hands each action to the iPhone, which applies it to its store and syncs it like any
// other local write. Every action carries IDs minted on the watch, so delivering one twice (the
// fast message path and the queued transfer both arrive) changes nothing the second time.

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

    var feedingMethod: WatchFeedingMethod? { WatchFeedingMethod(rawValue: method) }
}

struct ChangeSummary: Codable, Equatable, Hashable {
    var recordID: UUID
    var time: Date
    var wet: Bool
    var solid: Bool
}

struct TimerSummary: Codable, Equatable, Hashable, Identifiable {
    var id: UUID
    var childID: Int?
    var activity: WatchTimerActivity?
    var name: String
    var start: Date
}
