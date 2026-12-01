import Foundation
import SwiftData

/// Builds the ``WatchSnapshot`` the iPhone sends to the watch from the local store: each child,
/// their last feedings and diaper changes, and their running timers.
@MainActor
enum WatchSnapshotBuilder {
    /// How many changes per child. More than one, so a record undone on the watch can fall back to
    /// the one before it until the next snapshot.
    static let recentLimit = 3
    /// How many feedings per child: what the watch's feeding history lists. Each breast side is a
    /// feeding of its own, so this is about ten meals.
    static let feedingLimit = 20

    static func build(context: ModelContext, server: String? = nil, signedIn: Bool, lastServerSync: Date?,
                      selectedChildID: Int?, processed: [UUID], now: Date = .now) -> WatchSnapshot {
        let childKind = EntityKind.child.rawValue
        let childRecords = (try? context.fetch(FetchDescriptor<LocalEntity>(
            predicate: #Predicate { $0.kindRaw == childKind }))) ?? []

        let children: [WatchSnapshot.Child] = childRecords
            .filter { $0.syncState != .pendingDelete }
            .compactMap { record in
                guard let id = record.serverID else { return nil }
                return WatchSnapshot.Child(
                    id: id, name: ChildStatus.firstName(record),
                    feedings: Self.recent(.feeding, childID: id, limit: feedingLimit, in: context)
                        .compactMap { Self.feeding($0) },
                    changes: Self.recent(.change, childID: id, limit: recentLimit, in: context)
                        .compactMap { Self.change($0) },
                    timers: Self.timers(childID: id, in: context))
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        return WatchSnapshot(generatedAt: now, server: server, signedIn: signedIn, lastServerSync: lastServerSync,
                             selectedChildID: selectedChildID, children: children,
                             processedActionIDs: processed)
    }

    private static func recent(_ kind: EntityKind, childID: Int, limit: Int,
                               in context: ModelContext) -> [LocalEntity] {
        let kindRaw = kind.rawValue
        let deleted = SyncState.pendingDelete.rawValue
        var descriptor = FetchDescriptor<LocalEntity>(
            predicate: #Predicate {
                $0.kindRaw == kindRaw && $0.childID == childID && $0.syncStateRaw != deleted
            },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        descriptor.fetchLimit = limit
        return (try? context.fetch(descriptor)) ?? []
    }

    private static func feeding(_ entity: LocalEntity) -> FeedingSummary? {
        let dates = entity.startEndDates
        guard let start = dates.start else { return nil }
        let payload = entity.payloadObject
        let method = payload["method"] as? String ?? ""
        var summary = FeedingSummary(recordID: entity.localID, start: start, end: dates.end ?? start,
                                     method: method, type: payload["type"] as? String ?? "",
                                     serverID: entity.serverID)
        if method == WatchFeedingMethod.bothBreasts.rawValue, let notes = payload["notes"] as? String,
           let minutes = SideNotes.minutes(in: notes, names: sideNames) {
            summary.leftMinutes = minutes[.left]
            summary.rightMinutes = minutes[.right]
        }
        return summary
    }

    /// "Left" and "Right" in every language this app has, so notes the watch or the iPhone wrote
    /// in another language than the current one still read.
    static let sideNames: [BreastSide: [String]] = {
        var names: [BreastSide: [String]] = [.left: ["Left"], .right: ["Right"]]
        for language in Bundle.main.localizations {
            guard let path = Bundle.main.path(forResource: language, ofType: "lproj"),
                  let bundle = Bundle(path: path) else { continue }
            names[.left, default: []].append(bundle.localizedString(forKey: "Left", value: nil, table: nil))
            names[.right, default: []].append(bundle.localizedString(forKey: "Right", value: nil, table: nil))
        }
        return names
    }()

    private static func change(_ entity: LocalEntity) -> ChangeSummary? {
        let payload = entity.payloadObject
        return ChangeSummary(recordID: entity.localID, time: entity.timestamp,
                             wet: payload["wet"] as? Bool ?? false,
                             solid: payload["solid"] as? Bool ?? false, serverID: entity.serverID)
    }

    private static func timers(childID: Int, in context: ModelContext) -> [TimerSummary] {
        let timerKind = EntityKind.timer.rawValue
        let descriptor = FetchDescriptor<LocalEntity>(
            predicate: #Predicate { $0.kindRaw == timerKind && $0.childID == childID })
        return ((try? context.fetch(descriptor)) ?? [])
            .filter(\.isRunningTimer)
            .sorted { $0.timestamp > $1.timestamp }
            .map { timer in
                let activity = TimerActivity(timer: timer)
                let name = (timer.payloadObject["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return TimerSummary(id: timer.localID, childID: timer.childID,
                                    activity: activity.flatMap { WatchTimerActivity(rawValue: $0.rawValue) },
                                    name: name ?? activity?.displayName ?? String(localized: "Timer"),
                                    start: timer.timestamp, serverID: timer.serverID)
            }
    }
}
