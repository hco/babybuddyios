import Foundation

/// The commands the watch enqueues for what is done mid-feeding, in the order they must run.
/// Each side segment that ends in a switch is logged as its own feeding right then, and the
/// server's timer then counts the segment that runs. Pure, so it can be tested away from the watch.
enum WatchFeedingPlan {
    /// A switch back within this long of the last one takes it back instead of logging a tiny
    /// segment, and a switch this soon after the start corrects the side.
    static let undoWindow: TimeInterval = 10

    /// Switch to the other side at `at`: log the side left as a feeding and restart the timer there.
    /// A switch back within ``undoWindow`` of the last one is an undo. Within it of the start,
    /// before any switch, the wrong side was tapped: the feeding runs on the other side from its
    /// start, and nothing is written.
    static func switchSide(_ s: inout BreastfeedingSession, childID: Int, at: Date,
                           recordID: UUID = UUID(),
                           backlogRecordID: () -> UUID = UUID.init) -> [WatchAction.Command] {
        if s.segments.count == 1, at.timeIntervalSince(s.start) < undoWindow {
            s = BreastfeedingSession(timerID: s.timerID, side: s.currentSide.other, start: s.start)
            return []
        }
        if at.timeIntervalSince(s.currentSegmentStart) < undoWindow {
            let undone = undoSwitch(&s)
            if !undone.isEmpty { return undone }
        }
        let backlog = logBacklog(&s, childID: childID, recordID: backlogRecordID)
        let record = s.closeCurrent(at: at, recordID: recordID)
        return backlog + [
            .logRecord(recordID: record.recordID, record: .feeding(s.feeding(record, childID: childID))),
            .setTimerStart(timerID: s.timerID, start: s.currentSegmentStart),
        ]
    }

    /// Take back the last switch: delete the record it logged and move the timer back. Empty
    /// when no segment was logged.
    static func undoSwitch(_ s: inout BreastfeedingSession) -> [WatchAction.Command] {
        guard let undone = s.undoLastSwitch() else { return [] }
        return [
            .deleteRecord(recordID: undone.recordID),
            .setTimerStart(timerID: s.timerID, start: undone.timerStart),
        ]
    }

    /// Correct when the feeding started: the timer before a switch, the first record after.
    static func moveStart(_ s: inout BreastfeedingSession, to: Date) -> [WatchAction.Command] {
        let move = s.moveStart(to: to)
        if let recordID = move.firstRecordID {
            return [.setRecordTimes(recordID: recordID, start: move.firstRecordStart, end: nil)]
        }
        return [.setTimerStart(timerID: s.timerID, start: move.timerStart)]
    }

    /// The baby latched only at `at`: count the running segment from there.
    static func restart(_ s: inout BreastfeedingSession, at: Date) -> [WatchAction.Command] {
        s.restart(at: at)
        return [.setTimerStart(timerID: s.timerID, start: at)]
    }

    /// Drop the feeding: the segments already logged go too, then the timer.
    static func discard(_ s: BreastfeedingSession) -> [WatchAction.Command] {
        s.loggedRecordIDs.map { .deleteRecord(recordID: $0) } + [.discardTimer(timerID: s.timerID)]
    }

    /// Log the running segment on `side` and end the timer. Earlier segments are already logged.
    /// Closed segments with no record, from a session saved by an older version, are logged first.
    static func finish(_ s: BreastfeedingSession, childID: Int, side: BreastSide, end: Date,
                       recordID: UUID, backlogRecordID: () -> UUID = UUID.init) -> [WatchAction.Command] {
        var s = s
        let backlog = logBacklog(&s, childID: childID, recordID: backlogRecordID)
        let start = s.currentSegmentStart
        let feeding = WatchFeeding(childID: childID, start: start, end: max(end, start),
                                   type: WatchFeedingType.breastMilk,
                                   method: WatchFeedingMethod(side: side).rawValue, notes: nil)
        return backlog + [.finishTimer(timerID: s.timerID, recordID: recordID, record: .feeding(feeding))]
    }

    /// One `logRecord` per closed segment that was never logged, so none is left behind.
    private static func logBacklog(_ s: inout BreastfeedingSession, childID: Int,
                                   recordID: () -> UUID) -> [WatchAction.Command] {
        s.logUnloggedClosedSegments(recordID: recordID).map {
            .logRecord(recordID: $0.recordID, record: .feeding(s.feeding($0, childID: childID)))
        }
    }
}
