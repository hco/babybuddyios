import Foundation

/// Everything the watch keeps between launches, in one JSON file in the App Group so the
/// complications read what the app wrote. Small: one snapshot, the unconfirmed journal, and the
/// breastfeeding sessions in progress.
struct WatchPersistedState: Codable, Equatable {
    var snapshot: WatchSnapshot?
    /// Actions made on this watch that no snapshot has confirmed yet, oldest first.
    var journal: [WatchAction] = []
    /// Sides of each breastfeeding in progress, by timer ID.
    var sessions: [UUID: BreastfeedingSession] = [:]
    /// The child picked on the watch, if someone picked one.
    var selectedChildID: Int?
    /// The side each child's last feeding from this watch ended on, by child ID.
    var lastSides: [Int: RememberedSide] = [:]

    init() {}

    /// Every field optional on the way in, so a file from an older version still loads with its
    /// journal: those entries may be the only copy of what was logged.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        snapshot = try? container.decodeIfPresent(WatchSnapshot.self, forKey: .snapshot)
        journal = (try? container.decodeIfPresent([WatchAction].self, forKey: .journal)) ?? []
        sessions = (try? container.decodeIfPresent([UUID: BreastfeedingSession].self, forKey: .sessions)) ?? [:]
        selectedChildID = try? container.decodeIfPresent(Int.self, forKey: .selectedChildID)
        lastSides = (try? container.decodeIfPresent([Int: RememberedSide].self, forKey: .lastSides)) ?? [:]
    }

    var children: [WatchChildState] { WatchState.children(snapshot: snapshot, journal: journal) }

    var selectedChild: WatchChildState? {
        WatchState.selectedChild(in: children, watchChoice: selectedChildID,
                                 phoneChoice: snapshot?.selectedChildID)
    }

    var pending: [WatchAction] { WatchState.pending(journal, snapshot: snapshot) }
}

enum WatchStateFile {
    static let appGroupID = "group.com.kurtisguy.BabyBuddy"

    /// In the App Group when it's available (signed builds), else the app's own support folder.
    static var url: URL {
        let directory = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
            ?? URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appending(path: "watch-state.json")
    }

    static func load() -> WatchPersistedState {
        guard let data = try? Data(contentsOf: url),
              let state = try? WatchCoding.decoder.decode(WatchPersistedState.self, from: data)
        else { return WatchPersistedState() }
        return state
    }

    static func save(_ state: WatchPersistedState) {
        guard let data = try? WatchCoding.encoder.encode(state) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
