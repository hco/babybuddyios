import Foundation

/// One child as the watch shows it: the iPhone's last snapshot with the watch's own unconfirmed
/// actions applied on top, so a tap shows at once, before the iPhone has seen it.
struct WatchChildState: Equatable, Identifiable {
    var id: Int
    var name: String
    var feedings: [FeedingSummary]
    var changes: [ChangeSummary]
    /// Running timers, newest first.
    var timers: [TimerSummary]

    var lastFeeding: FeedingSummary? { feedings.first }
    var lastChange: ChangeSummary? { changes.first }
    /// The running feeding timer, if there is one.
    var feedingTimer: TimerSummary? { timers.first { $0.activity == .feeding } }
}

/// The side a feeding logged on this watch ended on. Baby Buddy only stores "both breasts" for a
/// feeding that switched, so the watch remembers which side came last itself.
struct RememberedSide: Codable, Equatable, Hashable {
    var recordID: UUID
    var side: BreastSide
    /// The time spent on ``side`` in that feeding, for one that switched sides. A one-sided
    /// feeding needs none: its whole length was on that side.
    var duration: TimeInterval? = nil
}

enum WatchState {
    /// The journal entries the snapshot doesn't reflect yet, in the order they were made.
    static func pending(_ journal: [WatchAction], snapshot: WatchSnapshot?) -> [WatchAction] {
        let done = Set(snapshot?.processedActionIDs ?? [])
        return journal.filter { !done.contains($0.id) }
    }

    /// Every child, with the pending journal applied.
    static func children(snapshot: WatchSnapshot?, journal: [WatchAction]) -> [WatchChildState] {
        guard let snapshot else { return [] }
        var children = snapshot.children.map {
            WatchChildState(id: $0.id, name: $0.name, feedings: $0.feedings,
                            changes: $0.changes, timers: $0.timers)
        }

        func update(child id: Int, _ body: (inout WatchChildState) -> Void) {
            guard let index = children.firstIndex(where: { $0.id == id }) else { return }
            body(&children[index])
        }
        func removeTimer(_ timerID: UUID) {
            for index in children.indices { children[index].timers.removeAll { $0.id == timerID } }
        }

        for action in pending(journal, snapshot: snapshot) {
            switch action.command {
            case let .logChange(recordID, childID, time, wet, solid):
                update(child: childID) {
                    guard !$0.changes.contains(where: { $0.recordID == recordID }) else { return }
                    $0.changes.append(ChangeSummary(recordID: recordID, time: time, wet: wet, solid: solid))
                }
            case let .startTimer(timerID, childID, activity, start):
                update(child: childID) {
                    guard !$0.timers.contains(where: { $0.id == timerID }) else { return }
                    $0.timers.append(TimerSummary(id: timerID, childID: childID, activity: activity,
                                                  name: activity.rawValue, start: start))
                }
            case let .setTimerStart(timerID, start):
                for index in children.indices {
                    for t in children[index].timers.indices where children[index].timers[t].id == timerID {
                        children[index].timers[t].start = start
                    }
                }
            case let .finishTimer(timerID, recordID, record):
                removeTimer(timerID)
                if case let .feeding(feeding) = record {
                    update(child: feeding.childID) {
                        guard !$0.feedings.contains(where: { $0.recordID == recordID }) else { return }
                        $0.feedings.append(FeedingSummary(recordID: recordID, start: feeding.start,
                                                          end: feeding.end, method: feeding.method,
                                                          type: feeding.type))
                    }
                }
            case let .logRecord(recordID, record):
                if case let .feeding(feeding) = record {
                    update(child: feeding.childID) {
                        guard !$0.feedings.contains(where: { $0.recordID == recordID }) else { return }
                        $0.feedings.append(FeedingSummary(recordID: recordID, start: feeding.start,
                                                          end: feeding.end, method: feeding.method,
                                                          type: feeding.type))
                    }
                }
            case let .setRecordTimes(recordID, start, end):
                for index in children.indices {
                    for f in children[index].feedings.indices where children[index].feedings[f].recordID == recordID {
                        if let start { children[index].feedings[f].start = start }
                        if let end { children[index].feedings[f].end = end }
                    }
                }
            case let .discardTimer(timerID):
                removeTimer(timerID)
            case let .deleteRecord(recordID):
                for index in children.indices {
                    children[index].feedings.removeAll { $0.recordID == recordID }
                    children[index].changes.removeAll { $0.recordID == recordID }
                }
            }
        }

        for index in children.indices {
            children[index].feedings.sort { $0.start > $1.start }
            children[index].changes.sort { $0.time > $1.time }
            children[index].timers.sort { $0.start > $1.start }
        }
        return children
    }

    /// Pending actions the server doesn't have in full yet.
    static func undelivered(_ pending: [WatchAction], direct: [UUID: WatchDirectResult]) -> [WatchAction] {
        pending.filter { direct[$0.id]?.complete != true }
    }

    /// Where the timer or record `localID` lives on the server: from what this watch sent there
    /// itself, else from the iPhone's snapshot. `nil` when unknown or deleted.
    static func serverRef(for localID: UUID, snapshot: WatchSnapshot?,
                          direct: [UUID: WatchDirectResult]) -> (path: String, id: Int)? {
        if direct.values.contains(where: { $0.deleted.contains(localID) }) { return nil }
        for result in direct.values {
            if let record = result.records[localID], let id = record.serverID { return (record.path, id) }
        }
        for child in snapshot?.children ?? [] {
            if let id = child.timers.first(where: { $0.id == localID })?.serverID { return (WatchAPI.timers, id) }
            if let id = child.feedings.first(where: { $0.recordID == localID })?.serverID { return (WatchAPI.feedings, id) }
            if let id = child.changes.first(where: { $0.recordID == localID })?.serverID { return (WatchAPI.changes, id) }
        }
        return nil
    }

    /// The child to show: the one picked on the watch, else the iPhone's, else the first.
    static func selectedChild(in children: [WatchChildState], watchChoice: Int?,
                              phoneChoice: Int?) -> WatchChildState? {
        if let watchChoice, let child = children.first(where: { $0.id == watchChoice }) { return child }
        if let phoneChoice, let child = children.first(where: { $0.id == phoneChoice }) { return child }
        return children.first
    }

    /// Sessions of timers still running, each followed or dropped as ``BreastfeedingSession/reconciled(timerStart:)``
    /// decides when the timer's start changed elsewhere by more than the second the server rounds to.
    static func reconcile(_ sessions: [UUID: BreastfeedingSession],
                          with timers: [UUID: TimerSummary]) -> [UUID: BreastfeedingSession] {
        var result: [UUID: BreastfeedingSession] = [:]
        for (id, session) in sessions {
            guard let timer = timers[id], let kept = session.reconciled(timerStart: timer.start) else { continue }
            result[id] = kept
        }
        return result
    }

    /// The side the last feeding ended on: what this watch remembers for that very feeding, else
    /// the one side its method names. `nil` for both breasts logged elsewhere, or a bottle.
    static func lastSide(of feeding: FeedingSummary?, remembered: RememberedSide?) -> BreastSide? {
        guard let feeding else { return nil }
        if let remembered, remembered.recordID == feeding.recordID { return remembered.side }
        return feeding.feedingMethod?.side
    }

    /// How long the last feeding spent on its last side: what this watch remembers for that very
    /// feeding, else the whole feeding when its method names one side. `nil` when unknown.
    static func lastSideDuration(of feeding: FeedingSummary?, remembered: RememberedSide?) -> TimeInterval? {
        guard let feeding else { return nil }
        if let remembered, remembered.recordID == feeding.recordID, let duration = remembered.duration {
            return duration
        }
        guard feeding.feedingMethod?.side != nil else { return nil }
        return max(0, feeding.end.timeIntervalSince(feeding.start))
    }
}

/// A breastfeeding in progress on the watch: which side, from when. Lives only on the watch; the
/// server's timer knows nothing of sides. Each side segment that ends in a switch is logged as its
/// own feeding at that moment, so a segment carries the ID of the record it became.
struct BreastfeedingSession: Codable, Equatable {
    struct Segment: Codable, Equatable {
        var side: BreastSide
        var start: Date
        /// The feeding this segment was logged as, `nil` while it is unlogged or the one running.
        var recordID: UUID? = nil

        init(side: BreastSide, start: Date, recordID: UUID? = nil) {
            self.side = side
            self.start = start
            self.recordID = recordID
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            side = try container.decode(BreastSide.self, forKey: .side)
            start = try container.decode(Date.self, forKey: .start)
            recordID = try container.decodeIfPresent(UUID.self, forKey: .recordID)
        }
    }

    /// A segment that was closed and is to be logged as a feeding.
    struct SegmentRecord: Equatable {
        let recordID: UUID
        let side: BreastSide
        let start: Date
        let end: Date
    }

    /// What ``undoLastSwitch()`` took back: the record to delete, and where the timer starts again.
    struct UndoneSwitch: Equatable {
        let recordID: UUID
        let timerStart: Date
    }

    /// What ``moveLastSwitch(to:)`` did: the record that now ends at `end`, which is also the
    /// new start of the timer.
    struct SwitchMove: Equatable {
        let recordID: UUID
        let end: Date
    }

    /// What ``moveStart(to:)`` did. Without logged segments the timer follows `date`; with them
    /// only the first record moves and the timer stays where it is.
    struct StartMove: Equatable {
        let timerStart: Date
        let firstRecordID: UUID?
        let firstRecordStart: Date?
    }

    /// The shortest a logged segment can be made by moving a boundary.
    private static let minimumLength: TimeInterval = 1
    /// The second the server rounds a timer's start to.
    private static let tolerance: TimeInterval = 1

    var timerID: UUID
    /// In order; each segment runs until the next one starts.
    private(set) var segments: [Segment]

    init(timerID: UUID, side: BreastSide, start: Date) {
        self.timerID = timerID
        self.segments = [Segment(side: side, start: start)]
    }

    var start: Date { segments[0].start }
    var currentSide: BreastSide { segments[segments.count - 1].side }
    /// When the running segment began, which is when the server's timer starts once a side was logged.
    var currentSegmentStart: Date { segments[segments.count - 1].start }
    /// The records of the segments logged so far, in order.
    var loggedRecordIDs: [UUID] { segments.compactMap(\.recordID) }
    var hasSwitched: Bool { Set(segments.map(\.side)).count > 1 }

    /// Switch to the other side from `date` on, without logging the side left.
    mutating func switchSide(at date: Date) {
        segments.append(Segment(side: currentSide.other, start: max(date, segments[segments.count - 1].start)))
    }

    /// Log the current segment as `recordID`, from its start to `date`, and open the other side then.
    @discardableResult
    mutating func closeCurrent(at date: Date, recordID: UUID) -> SegmentRecord {
        let last = segments.count - 1
        let end = max(date, segments[last].start)
        let record = SegmentRecord(recordID: recordID, side: segments[last].side,
                                   start: segments[last].start, end: end)
        segments[last].recordID = recordID
        segments.append(Segment(side: segments[last].side.other, start: end))
        return record
    }

    /// Give each closed segment that has no record yet one, and return them as records to log, in
    /// order, each ending where the next segment starts. Only a session saved before sides were
    /// logged as they closed has such segments.
    mutating func logUnloggedClosedSegments(recordID: () -> UUID) -> [SegmentRecord] {
        var records: [SegmentRecord] = []
        for index in segments.indices.dropLast() where segments[index].recordID == nil {
            let id = recordID()
            segments[index].recordID = id
            records.append(SegmentRecord(recordID: id, side: segments[index].side,
                                         start: segments[index].start, end: segments[index + 1].start))
        }
        return records
    }

    /// Take back the last switch: the side switched to goes away and the one before it runs again,
    /// unlogged. `nil` when no segment was logged.
    mutating func undoLastSwitch() -> UndoneSwitch? {
        guard segments.count >= 2, let recordID = segments[segments.count - 2].recordID else { return nil }
        segments.removeLast()
        segments[segments.count - 1].recordID = nil
        return UndoneSwitch(recordID: recordID, timerStart: segments[segments.count - 1].start)
    }

    /// Move the last switch to `date`, kept between a second after the previous segment began and
    /// where the switch was. `nil` when no segment was logged.
    mutating func moveLastSwitch(to date: Date) -> SwitchMove? {
        guard segments.count >= 2, let recordID = segments[segments.count - 2].recordID else { return nil }
        let earliest = segments[segments.count - 2].start.addingTimeInterval(Self.minimumLength)
        let end = min(max(date, earliest), segments[segments.count - 1].start)
        segments[segments.count - 1].start = end
        return SwitchMove(recordID: recordID, end: end)
    }

    /// Start over on the current side from `date`: the baby latched later than the timer started.
    /// Segments already logged stay.
    mutating func restart(at date: Date) {
        if loggedRecordIDs.isEmpty {
            segments = [Segment(side: currentSide, start: date)]
        } else {
            segments[segments.count - 1].start = date
        }
    }

    /// Move the start to `date`. Without logged segments, segments that would now begin before it
    /// begin at it instead. With them only the first segment moves, and ends a second before the
    /// next one starts at the latest.
    @discardableResult
    mutating func moveStart(to date: Date) -> StartMove {
        guard segments[0].recordID != nil, segments.count >= 2 else {
            segments[0].start = date
            for index in segments.indices.dropFirst() where segments[index].start < date {
                segments[index].start = date
            }
            return StartMove(timerStart: date, firstRecordID: nil, firstRecordStart: nil)
        }
        let moved = min(date, segments[1].start.addingTimeInterval(-Self.minimumLength))
        segments[0].start = moved
        return StartMove(timerStart: currentSegmentStart, firstRecordID: segments[0].recordID, firstRecordStart: moved)
    }

    /// This session once the server's timer starts at `timerStart`, or `nil` when it belongs to a
    /// timer that was restarted elsewhere. A start within a second of the running segment is the
    /// same. A later one is a different feeding. An earlier one moves the start, unless segments
    /// were logged, whose records are then the truth.
    func reconciled(timerStart: Date) -> BreastfeedingSession? {
        let offset = timerStart.timeIntervalSince(currentSegmentStart)
        if abs(offset) < Self.tolerance { return self }
        if offset > 0 { return nil }
        guard loggedRecordIDs.isEmpty else { return self }
        var moved = self
        moved.moveStart(to: timerStart)
        return moved
    }

    /// The feeding to log for a closed segment.
    func feeding(_ record: SegmentRecord, childID: Int) -> WatchFeeding {
        WatchFeeding(childID: childID, start: record.start, end: record.end,
                     type: WatchFeedingType.breastMilk, method: WatchFeedingMethod(side: record.side).rawValue,
                     notes: nil)
    }

    /// Time on each side up to `end`.
    func durations(until end: Date) -> [BreastSide: TimeInterval] {
        var result: [BreastSide: TimeInterval] = [:]
        for (index, segment) in segments.enumerated() {
            let segmentEnd = index + 1 < segments.count ? segments[index + 1].start : end
            let length = max(0, min(segmentEnd, end).timeIntervalSince(segment.start))
            result[segment.side, default: 0] += length
        }
        return result
    }

    /// The side in use at `end`.
    func side(at end: Date) -> BreastSide {
        segments.last { $0.start <= end }?.side ?? segments[0].side
    }

    /// The method to log: one side, or both once the feeding switched before `end`.
    func method(until end: Date) -> WatchFeedingMethod {
        let used = Set(durations(until: end).filter { $0.value > 0 }.map(\.key))
        if used.count > 1 { return .bothBreasts }
        return WatchFeedingMethod(side: used.first ?? segments[0].side)
    }

    /// Whole minutes per side up to `end`, rounded to the nearest minute, for the feeding's notes.
    func minutes(until end: Date) -> [BreastSide: Int] {
        durations(until: end).mapValues { Int(($0 / 60).rounded()) }
    }
}
