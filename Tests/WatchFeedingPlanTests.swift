import XCTest
@testable import BabyBuddy

/// The commands the watch enqueues for each thing done mid-feeding, in order.
final class WatchFeedingPlanTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let m: TimeInterval = 60
    private let timerID = UUID()

    private func session(side: BreastSide = .left) -> BreastfeedingSession {
        BreastfeedingSession(timerID: timerID, side: side, start: t0)
    }

    private func feeding(_ side: BreastSide, from start: Date, to end: Date) -> WatchRecord {
        .feeding(WatchFeeding(childID: 7, start: start, end: end, type: WatchFeedingType.breastMilk,
                              method: WatchFeedingMethod(side: side).rawValue, notes: nil))
    }

    func testSwitchLogsTheSegmentThenMovesTheTimer() {
        var s = session()
        let record = UUID()
        let commands = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 8 * m, recordID: record)
        XCTAssertEqual(commands, [
            .logRecord(recordID: record, record: feeding(.left, from: t0, to: t0 + 8 * m)),
            .setTimerStart(timerID: timerID, start: t0 + 8 * m),
        ])
        XCTAssertEqual(s.currentSide, .right)
        XCTAssertEqual(s.currentSegmentStart, t0 + 8 * m)
        XCTAssertEqual(s.loggedRecordIDs, [record])
    }

    func testSwitchingBackWithinTenSecondsUndoes() {
        var s = session()
        let record = UUID()
        _ = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 8 * m, recordID: record)
        let commands = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 8 * m + 9)
        XCTAssertEqual(commands, [
            .deleteRecord(recordID: record),
            .setTimerStart(timerID: timerID, start: t0),
        ])
        XCTAssertEqual(s.currentSide, .left)
        XCTAssertEqual(s.loggedRecordIDs, [])
    }

    func testSwitchingBackAfterTenSecondsLogsAgain() {
        var s = session()
        _ = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 8 * m, recordID: UUID())
        let second = UUID()
        let commands = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 8 * m + 10, recordID: second)
        XCTAssertEqual(commands, [
            .logRecord(recordID: second, record: feeding(.right, from: t0 + 8 * m, to: t0 + 8 * m + 10)),
            .setTimerStart(timerID: timerID, start: t0 + 8 * m + 10),
        ])
    }

    /// The wrong side was tapped at the start: a switch within ten seconds corrects it. Nothing is
    /// logged and the timer stays where it started.
    func testAQuickSwitchRightAfterTheStartCorrectsTheSide() {
        var s = session()
        let commands = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 4, recordID: UUID())
        XCTAssertEqual(commands, [])
        XCTAssertEqual(s, session(side: .right))
        XCTAssertEqual(s.loggedRecordIDs, [])
    }

    func testASwitchTenSecondsAfterTheStartLogsTheFirstSegment() {
        var s = session()
        let record = UUID()
        let commands = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 10, recordID: record)
        XCTAssertEqual(commands, [
            .logRecord(recordID: record, record: feeding(.left, from: t0, to: t0 + 10)),
            .setTimerStart(timerID: timerID, start: t0 + 10),
        ])
    }

    /// A session saved before sides were logged has switched already: a quick tap there is a
    /// switch, and its closed sides are logged first.
    func testAQuickSwitchInAnOldSwitchedSessionIsNoCorrection() {
        var s = session()
        s.switchSide(at: t0 + 2)
        let backlog = UUID(), record = UUID()
        let commands = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 5, recordID: record,
                                                   backlogRecordID: { backlog })
        XCTAssertEqual(commands, [
            .logRecord(recordID: backlog, record: feeding(.left, from: t0, to: t0 + 2)),
            .logRecord(recordID: record, record: feeding(.right, from: t0 + 2, to: t0 + 5)),
            .setTimerStart(timerID: timerID, start: t0 + 5),
        ])
    }

    func testUndoSwitchCommandsDeleteThenMoveTimerBack() {
        var s = session()
        let record = UUID()
        _ = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 8 * m, recordID: record)
        XCTAssertEqual(WatchFeedingPlan.undoSwitch(&s), [
            .deleteRecord(recordID: record),
            .setTimerStart(timerID: timerID, start: t0),
        ])
        XCTAssertEqual(WatchFeedingPlan.undoSwitch(&s), [])
    }

    func testMoveStartBeforeASwitchMovesTheTimer() {
        var s = session()
        XCTAssertEqual(WatchFeedingPlan.moveStart(&s, to: t0 - 2 * m), [
            .setTimerStart(timerID: timerID, start: t0 - 2 * m),
        ])
        XCTAssertEqual(s.start, t0 - 2 * m)
    }

    func testMoveStartAfterSwitchPatchesTheFirstRecord() {
        var s = session()
        let record = UUID()
        _ = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 8 * m, recordID: record)
        XCTAssertEqual(WatchFeedingPlan.moveStart(&s, to: t0 - 3 * m), [
            .setRecordTimes(recordID: record, start: t0 - 3 * m, end: nil),
        ])
        XCTAssertEqual(s.currentSegmentStart, t0 + 8 * m)
    }

    func testRestartMovesTheTimerToNow() {
        var s = session()
        XCTAssertEqual(WatchFeedingPlan.restart(&s, at: t0 + 30), [
            .setTimerStart(timerID: timerID, start: t0 + 30),
        ])
        XCTAssertEqual(s.start, t0 + 30)
    }

    func testRestartAfterASwitchKeepsTheLoggedSegment() {
        var s = session()
        let record = UUID()
        _ = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 8 * m, recordID: record)
        XCTAssertEqual(WatchFeedingPlan.restart(&s, at: t0 + 9 * m), [
            .setTimerStart(timerID: timerID, start: t0 + 9 * m),
        ])
        XCTAssertEqual(s.start, t0)
        XCTAssertEqual(s.loggedRecordIDs, [record])
    }

    func testDiscardDeletesLoggedSegmentsBeforeTheTimer() {
        var s = session()
        let first = UUID(), second = UUID()
        _ = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 8 * m, recordID: first)
        _ = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 14 * m, recordID: second)
        XCTAssertEqual(WatchFeedingPlan.discard(s), [
            .deleteRecord(recordID: first),
            .deleteRecord(recordID: second),
            .discardTimer(timerID: timerID),
        ])
    }

    func testDiscardWithNothingLoggedOnlyDiscardsTheTimer() {
        XCTAssertEqual(WatchFeedingPlan.discard(session()), [.discardTimer(timerID: timerID)])
    }

    func testFinishLogsOnlyTheCurrentSegment() {
        var s = session()
        _ = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 8 * m, recordID: UUID())
        let record = UUID()
        let commands = WatchFeedingPlan.finish(s, childID: 7, side: .right, end: t0 + 14 * m, recordID: record)
        XCTAssertEqual(commands, [
            .finishTimer(timerID: timerID, recordID: record, record: feeding(.right, from: t0 + 8 * m, to: t0 + 14 * m)),
        ])
    }

    func testFinishUsesTheGivenSideAndNeverEndsBeforeTheStart() {
        let record = UUID()
        let commands = WatchFeedingPlan.finish(session(), childID: 7, side: .right, end: t0 - m, recordID: record)
        XCTAssertEqual(commands, [
            .finishTimer(timerID: timerID, recordID: record, record: feeding(.right, from: t0, to: t0)),
        ])
    }

    // MARK: A session saved before sides were logged as they closed

    /// Left 0-8 min, right 8-14 min, left from 14 min, none of the closed ones logged.
    private func oldSession() -> BreastfeedingSession {
        var s = session()
        s.switchSide(at: t0 + 8 * m)
        s.switchSide(at: t0 + 14 * m)
        return s
    }

    func testFinishLogsUnloggedSegmentsOfAnOldSession() {
        let ids = [UUID(), UUID()], record = UUID()
        var next = ids.makeIterator()
        let commands = WatchFeedingPlan.finish(oldSession(), childID: 7, side: .left, end: t0 + 20 * m,
                                               recordID: record, backlogRecordID: { next.next()! })
        XCTAssertEqual(commands, [
            .logRecord(recordID: ids[0], record: feeding(.left, from: t0, to: t0 + 8 * m)),
            .logRecord(recordID: ids[1], record: feeding(.right, from: t0 + 8 * m, to: t0 + 14 * m)),
            .finishTimer(timerID: timerID, recordID: record, record: feeding(.left, from: t0 + 14 * m, to: t0 + 20 * m)),
        ])
    }

    func testSwitchThenFinishLogsEveryUnloggedSegment() {
        var s = session()
        s.switchSide(at: t0 + 8 * m)
        let backlog = UUID(), closed = UUID(), record = UUID()
        let switched = WatchFeedingPlan.switchSide(&s, childID: 7, at: t0 + 14 * m, recordID: closed,
                                                   backlogRecordID: { backlog })
        XCTAssertEqual(switched, [
            .logRecord(recordID: backlog, record: feeding(.left, from: t0, to: t0 + 8 * m)),
            .logRecord(recordID: closed, record: feeding(.right, from: t0 + 8 * m, to: t0 + 14 * m)),
            .setTimerStart(timerID: timerID, start: t0 + 14 * m),
        ])
        XCTAssertEqual(s.loggedRecordIDs, [backlog, closed])
        let finished = WatchFeedingPlan.finish(s, childID: 7, side: .left, end: t0 + 20 * m, recordID: record)
        XCTAssertEqual(finished, [
            .finishTimer(timerID: timerID, recordID: record, record: feeding(.left, from: t0 + 14 * m, to: t0 + 20 * m)),
        ])
    }

    func testDiscardOfAnOldSessionOnlyDeletesWhatWasLogged() {
        XCTAssertEqual(WatchFeedingPlan.discard(oldSession()), [.discardTimer(timerID: timerID)])
    }
}
