import Foundation

/// The writes each action on Home's breastfeeding card makes, in the order they must run, and the
/// session after them. Each side left at a switch is logged as its own feeding right then, and the
/// timer starts again at the switch, so whatever stops it elsewhere logs only the side running
/// since. Pure, like ``WatchFeedingPlan``, so the order can be tested away from the view.
enum HomeFeedingPlan {
    enum Write: Equatable {
        /// Log a side as a feeding of that breast.
        case logSide(recordID: UUID, side: BreastSide, start: Date, end: Date)
        /// Move a logged side's start or end. `nil` leaves that time alone.
        case setRecordTimes(recordID: UUID, start: Date?, end: Date?)
        case deleteRecord(recordID: UUID)
        case setTimerStart(Date)
        /// Log the running side as `recordID` from the timer, which ends it.
        case finishTimer(recordID: UUID, side: BreastSide, start: Date, end: Date)
        /// Drop the stopped timer without logging it.
        case discardTimer
    }

    struct Plan: Equatable {
        var session: BreastfeedingSession
        var writes: [Write]
    }

    /// The other side was tapped right after the start: the wrong side. Nothing is written.
    /// `nil` once a side was logged.
    static func correctSide(_ s: BreastfeedingSession, to side: BreastSide) -> Plan? {
        guard s.loggedRecordIDs.isEmpty else { return nil }
        return Plan(session: BreastfeedingSession(timerID: s.timerID, side: side, start: s.start), writes: [])
    }

    /// Switched sides at `at`: log the side left and start the timer there.
    static func switchSide(_ s: BreastfeedingSession, at: Date, recordID: UUID = UUID(),
                           backlogRecordID: () -> UUID = UUID.init) -> Plan {
        var s = s
        let backlog = logBacklog(&s, recordID: backlogRecordID)
        let record = s.closeCurrent(at: at, recordID: recordID)
        return Plan(session: s, writes: backlog + [log(record), .setTimerStart(record.end)])
    }

    /// Take the last switch back: its record goes, and the timer starts where the side before it
    /// did. `nil` when no side was logged.
    static func undoSwitch(_ s: BreastfeedingSession) -> Plan? {
        var s = s
        guard let undone = s.undoLastSwitch() else { return nil }
        return Plan(session: s, writes: [.deleteRecord(recordID: undone.recordID), .setTimerStart(undone.timerStart)])
    }

    /// "Switched earlier?": the side left ends at `to`, and the timer starts then. `nil` when no
    /// side was logged.
    static func moveSwitch(_ s: BreastfeedingSession, to: Date) -> Plan? {
        var s = s
        guard let move = HomeLog.moveSwitch(&s, to: to) else { return nil }
        return Plan(session: s, writes: [.setRecordTimes(recordID: move.recordID, start: nil, end: move.end),
                                         .setTimerStart(move.end)])
    }

    /// Correct when the feeding started: the timer before a switch, the first record after.
    static func moveStart(_ s: BreastfeedingSession, to: Date) -> Plan {
        var s = s
        let move = s.moveStart(to: to)
        if let recordID = move.firstRecordID {
            return Plan(session: s, writes: [.setRecordTimes(recordID: recordID, start: move.firstRecordStart, end: nil)])
        }
        return Plan(session: s, writes: [.setTimerStart(move.timerStart)])
    }

    /// Not latched yet: the running side counts from `at`. Sides already logged stay.
    static func restart(_ s: BreastfeedingSession, at: Date) -> Plan {
        var s = s
        s.restart(at: at)
        return Plan(session: s, writes: [.setTimerStart(at)])
    }

    /// Done: log the running side from the timer. Closed sides without a record, from a session
    /// saved by an older version, are logged first. The session returned holds every record.
    static func finish(_ s: BreastfeedingSession, end: Date, recordID: UUID = UUID(),
                       backlogRecordID: () -> UUID = UUID.init) -> Plan {
        var s = s
        let backlog = logBacklog(&s, recordID: backlogRecordID)
        let start = s.currentSegmentStart
        return Plan(session: s, writes: backlog + [
            .finishTimer(recordID: recordID, side: s.currentSide, start: start, end: max(end, start)),
        ])
    }

    /// Discard a stopped breastfeeding: every side it logged goes, then the timer.
    static func discard(_ s: BreastfeedingSession) -> Plan {
        Plan(session: s, writes: s.loggedRecordIDs.map { .deleteRecord(recordID: $0) } + [.discardTimer])
    }

    /// Before a stopped breastfeeding is logged in the editor, which logs the timer from its start
    /// to the Stop: closed sides an older version never logged are logged first, and the timer
    /// then starts at the running side, as ``finish(_:end:recordID:backlogRecordID:)`` would log it.
    static func convert(_ s: BreastfeedingSession, timerStart: Date,
                        backlogRecordID: () -> UUID = UUID.init) -> Plan {
        var s = s
        let backlog = logBacklog(&s, recordID: backlogRecordID)
        let start = s.currentSegmentStart
        return Plan(session: s, writes: backlog + (timerStart == start ? [] : [.setTimerStart(start)]))
    }

    /// The method the editor offers for the running side.
    static func method(_ s: BreastfeedingSession) -> FeedingMethod {
        s.currentSide == .left ? .leftBreast : .rightBreast
    }

    /// One ``Write/logSide(recordID:side:start:end:)`` per closed side that was never logged.
    private static func logBacklog(_ s: inout BreastfeedingSession, recordID: () -> UUID) -> [Write] {
        s.logUnloggedClosedSegments(recordID: recordID).map(log)
    }

    private static func log(_ record: BreastfeedingSession.SegmentRecord) -> Write {
        .logSide(recordID: record.recordID, side: record.side, start: record.start, end: record.end)
    }
}
