import XCTest
@testable import BabyBuddy

/// The watch's view of the world: the iPhone's snapshot with the watch's own unconfirmed actions
/// applied on top, and the breastfeeding session that tracks sides.
final class WatchStateTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func snapshot(processed: [UUID] = [], feedings: [FeedingSummary] = [],
                          changes: [ChangeSummary] = [], timers: [TimerSummary] = []) -> WatchSnapshot {
        WatchSnapshot(generatedAt: t0, signedIn: true, lastServerSync: t0, selectedChildID: 1,
                      children: [
                          .init(id: 1, name: "Ada", feedings: feedings, changes: changes, timers: timers),
                          .init(id: 2, name: "Ben", feedings: [], changes: [], timers: []),
                      ],
                      processedActionIDs: processed)
    }

    // MARK: Journal on top of the snapshot

    func testNoSnapshotMeansNoChildren() {
        let action = WatchAction(command: .logChange(recordID: UUID(), childID: 1, time: t0, wet: true, solid: false))
        XCTAssertTrue(WatchState.children(snapshot: nil, journal: [action]).isEmpty)
    }

    func testPendingChangeShowsAsTheLastChange() {
        let older = ChangeSummary(recordID: UUID(), time: t0, wet: true, solid: false)
        let recordID = UUID()
        let action = WatchAction(command: .logChange(recordID: recordID, childID: 1,
                                                     time: t0.addingTimeInterval(600), wet: false, solid: true))
        let child = WatchState.children(snapshot: snapshot(changes: [older]), journal: [action])[0]
        XCTAssertEqual(child.lastChange?.recordID, recordID)
        XCTAssertEqual(child.lastChange?.solid, true)
        XCTAssertEqual(child.changes.count, 2)
    }

    func testProcessedActionsAreNotAppliedTwice() {
        let recordID = UUID()
        let action = WatchAction(command: .logChange(recordID: recordID, childID: 1, time: t0, wet: true, solid: false))
        // The iPhone applied it and its snapshot already carries the record.
        let applied = snapshot(processed: [action.id],
                               changes: [ChangeSummary(recordID: recordID, time: t0, wet: true, solid: false)])
        XCTAssertTrue(WatchState.pending([action], snapshot: applied).isEmpty)
        XCTAssertEqual(WatchState.children(snapshot: applied, journal: [action])[0].changes.count, 1)
    }

    func testStartedFeedingRunsUntilFinished() {
        let timerID = UUID(), recordID = UUID()
        let start = WatchAction(command: .startTimer(timerID: timerID, childID: 1, activity: .feeding, start: t0))
        var child = WatchState.children(snapshot: snapshot(), journal: [start])[0]
        XCTAssertEqual(child.feedingTimer?.id, timerID)

        let feeding = WatchFeeding(childID: 1, start: t0, end: t0.addingTimeInterval(900),
                                   type: WatchFeedingType.breastMilk, method: "left breast", notes: nil)
        let finish = WatchAction(command: .finishTimer(timerID: timerID, recordID: recordID, record: .feeding(feeding)))
        child = WatchState.children(snapshot: snapshot(), journal: [start, finish])[0]
        XCTAssertNil(child.feedingTimer)
        XCTAssertEqual(child.lastFeeding?.recordID, recordID)
        XCTAssertEqual(child.lastFeeding?.feedingMethod, .leftBreast)
    }

    func testPendingLogRecordShowsAsLatestFeeding() {
        let older = FeedingSummary(recordID: UUID(), start: t0.addingTimeInterval(-3600),
                                   end: t0.addingTimeInterval(-3000), method: "left breast", type: "breast milk")
        let recordID = UUID()
        let feeding = WatchFeeding(childID: 1, start: t0, end: t0.addingTimeInterval(480),
                                   type: WatchFeedingType.breastMilk, method: "left breast", notes: nil)
        let log = WatchAction(command: .logRecord(recordID: recordID, record: .feeding(feeding)))
        let child = WatchState.children(snapshot: snapshot(feedings: [older]), journal: [log])[0]
        XCTAssertEqual(child.lastFeeding?.recordID, recordID)
        XCTAssertEqual(child.feedings.count, 2)

        let again = WatchState.children(snapshot: snapshot(feedings: [older]), journal: [log, log])[0]
        XCTAssertEqual(again.feedings.count, 2, "a repeat adds nothing")

        let moved = WatchAction(command: .setRecordTimes(recordID: recordID, start: nil,
                                                         end: t0.addingTimeInterval(600)))
        let updated = WatchState.children(snapshot: snapshot(feedings: [older]), journal: [log, moved])[0]
        XCTAssertEqual(updated.lastFeeding?.end, t0.addingTimeInterval(600))
        XCTAssertEqual(updated.lastFeeding?.start, t0)

        let earlier = WatchAction(command: .setRecordTimes(recordID: recordID, start: t0.addingTimeInterval(-30), end: nil))
        let restarted = WatchState.children(snapshot: snapshot(feedings: [older]), journal: [log, earlier])[0]
        XCTAssertEqual(restarted.lastFeeding?.start, t0.addingTimeInterval(-30))
        XCTAssertEqual(restarted.lastFeeding?.end, t0.addingTimeInterval(480))
    }

    func testPendingSwitchKeepsSegments() {
        let timerID = UUID(), recordID = UUID()
        let switchAt = t0.addingTimeInterval(8 * 60)
        let feeding = WatchFeeding(childID: 1, start: t0, end: switchAt,
                                   type: WatchFeedingType.breastMilk, method: "left breast", notes: nil)
        let journal = [
            WatchAction(command: .startTimer(timerID: timerID, childID: 1, activity: .feeding, start: t0)),
            WatchAction(command: .logRecord(recordID: recordID, record: .feeding(feeding))),
            WatchAction(command: .setTimerStart(timerID: timerID, start: switchAt)),
        ]
        let child = WatchState.children(snapshot: snapshot(), journal: journal)[0]
        XCTAssertEqual(child.lastFeeding?.recordID, recordID)
        XCTAssertEqual(child.feedingTimer?.start, switchAt)
    }

    func testPendingSwitchKeepsSegmentsThroughReconcile() {
        let timerID = UUID(), recordID = UUID()
        let switchAt = t0.addingTimeInterval(8 * 60)
        let feeding = WatchFeeding(childID: 1, start: t0, end: switchAt,
                                   type: WatchFeedingType.breastMilk, method: "left breast", notes: nil)
        let journal = [
            WatchAction(command: .startTimer(timerID: timerID, childID: 1, activity: .feeding, start: t0)),
            WatchAction(command: .logRecord(recordID: recordID, record: .feeding(feeding))),
            WatchAction(command: .setTimerStart(timerID: timerID, start: switchAt)),
        ]
        let child = WatchState.children(snapshot: snapshot(), journal: journal)[0]
        XCTAssertEqual(child.feedingTimer?.start, switchAt)

        var session = BreastfeedingSession(timerID: timerID, side: .left, start: t0)
        session.closeCurrent(at: switchAt, recordID: recordID)
        let reconciled = WatchState.reconcile([timerID: session], with: [timerID: child.feedingTimer!])[timerID]
        XCTAssertEqual(reconciled?.loggedRecordIDs, [recordID])
        XCTAssertEqual(reconciled?.start, t0)
    }

    func testMovedStartAppliesToTheRunningTimer() {
        let timerID = UUID()
        let timer = TimerSummary(id: timerID, childID: 1, activity: .feeding, name: "Feeding", start: t0)
        let later = t0.addingTimeInterval(30)
        let move = WatchAction(command: .setTimerStart(timerID: timerID, start: later))
        let child = WatchState.children(snapshot: snapshot(timers: [timer]), journal: [move])[0]
        XCTAssertEqual(child.feedingTimer?.start, later)
    }

    func testDiscardRemovesATimerFromThePhone() {
        let timerID = UUID()
        let timer = TimerSummary(id: timerID, childID: 1, activity: .sleep, name: "Sleep", start: t0)
        let discard = WatchAction(command: .discardTimer(timerID: timerID))
        XCTAssertTrue(WatchState.children(snapshot: snapshot(timers: [timer]), journal: [discard])[0].timers.isEmpty)
    }

    func testUndoFallsBackToThePreviousChange() {
        let previous = ChangeSummary(recordID: UUID(), time: t0, wet: true, solid: false)
        let undone = ChangeSummary(recordID: UUID(), time: t0.addingTimeInterval(60), wet: false, solid: true)
        let undo = WatchAction(command: .deleteRecord(recordID: undone.recordID))
        let child = WatchState.children(snapshot: snapshot(changes: [undone, previous]), journal: [undo])[0]
        XCTAssertEqual(child.lastChange, previous)
    }

    func testAnActionForAnUnknownChildIsIgnored() {
        let action = WatchAction(command: .logChange(recordID: UUID(), childID: 99, time: t0, wet: true, solid: false))
        let children = WatchState.children(snapshot: snapshot(), journal: [action])
        XCTAssertTrue(children.allSatisfy { $0.changes.isEmpty })
    }

    // MARK: Which child, which side

    func testSelectedChildPrefersTheWatchThenThePhone() {
        let children = WatchState.children(snapshot: snapshot(), journal: [])
        XCTAssertEqual(WatchState.selectedChild(in: children, watchChoice: 2, phoneChoice: 1)?.id, 2)
        XCTAssertEqual(WatchState.selectedChild(in: children, watchChoice: nil, phoneChoice: 2)?.id, 2)
        XCTAssertEqual(WatchState.selectedChild(in: children, watchChoice: 42, phoneChoice: nil)?.id, 1)
    }

    func testLastSideIsTheSideOfTheLastFeeding() {
        let right = FeedingSummary(recordID: UUID(), start: t0, end: t0, method: "right breast", type: "breast milk")
        XCTAssertEqual(WatchState.lastSide(of: right), .right)
        XCTAssertNil(WatchState.lastSide(of: nil))
    }

    func testLastSideDurationIsTheLastFeedingsLength() {
        let left = FeedingSummary(recordID: UUID(), start: t0, end: t0.addingTimeInterval(720),
                                  method: "left breast", type: "breast milk")
        XCTAssertEqual(WatchState.lastSideDuration(of: left), 720)
        XCTAssertNil(WatchState.lastSideDuration(of: nil))
    }

    func testBothBreastsHasNoLastSide() {
        let both = FeedingSummary(recordID: UUID(), start: t0, end: t0.addingTimeInterval(900),
                                  method: "both breasts", type: "breast milk")
        XCTAssertNil(WatchState.lastSide(of: both))
        XCTAssertNil(WatchState.lastSideDuration(of: both))
    }

    func testLastSideIsUnknownForABottle() {
        let bottle = FeedingSummary(recordID: UUID(), start: t0, end: t0.addingTimeInterval(600),
                                    method: "bottle", type: "formula")
        XCTAssertNil(WatchState.lastSide(of: bottle))
        XCTAssertNil(WatchState.lastSideDuration(of: bottle))
    }

    // MARK: Breastfeeding session

    func testOneSideIsThatSide() {
        let session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        XCTAssertEqual(session.method(until: t0.addingTimeInterval(600)), .leftBreast)
        XCTAssertFalse(session.hasSwitched)
    }

    func testSwitchingSidesMakesBothAndSplitsTheTime() {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        session.switchSide(at: t0.addingTimeInterval(8 * 60))
        let end = t0.addingTimeInterval(14 * 60)
        XCTAssertEqual(session.currentSide, .right)
        XCTAssertEqual(session.method(until: end), .bothBreasts)
        XCTAssertEqual(session.durations(until: end), [.left: 8 * 60, .right: 6 * 60])
        XCTAssertEqual(session.side(at: end), .right)
        XCTAssertEqual(session.side(at: t0.addingTimeInterval(60)), .left)
    }

    func testEndingBeforeTheSwitchCountsOnlyTheFirstSide() {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        session.switchSide(at: t0.addingTimeInterval(10 * 60))
        XCTAssertEqual(session.method(until: t0.addingTimeInterval(9 * 60)), .leftBreast)
    }

    func testRestartKeepsTheSideAndStartsOver() {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        session.switchSide(at: t0.addingTimeInterval(10))
        let latched = t0.addingTimeInterval(30)
        session.restart(at: latched)
        XCTAssertEqual(session.start, latched)
        XCTAssertEqual(session.currentSide, .right)
        XCTAssertFalse(session.hasSwitched)
    }

    func testMovingTheStartPastASwitchPullsTheSwitchAlong() {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        session.switchSide(at: t0.addingTimeInterval(60))
        session.moveStart(to: t0.addingTimeInterval(120))
        let end = t0.addingTimeInterval(300)
        XCTAssertEqual(session.durations(until: end)[.left], 0)
        XCTAssertEqual(session.durations(until: end)[.right], 180)
        XCTAssertEqual(session.method(until: end), .rightBreast)
    }

    // MARK: Segments logged as they close

    private var m: TimeInterval { 60 }

    private func switched(at minutes: Double = 8, record: UUID = UUID()) -> (BreastfeedingSession, BreastfeedingSession.SegmentRecord) {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        let logged = session.closeCurrent(at: t0 + minutes * m, recordID: record)
        return (session, logged)
    }

    func testCloseCurrentLogsTheSegmentAndOpensTheOtherSide() {
        let a = UUID()
        let (session, logged) = switched(record: a)
        XCTAssertEqual(logged, .init(recordID: a, side: .left, start: t0, end: t0 + 8 * m))
        XCTAssertEqual(session.currentSide, .right)
        XCTAssertEqual(session.currentSegmentStart, t0 + 8 * m)
        XCTAssertEqual(session.loggedRecordIDs, [a])
        XCTAssertEqual(session.start, t0)
    }

    func testUndoLastSwitchRestoresThePreviousSegment() {
        let a = UUID()
        var (session, _) = switched(record: a)
        XCTAssertEqual(session.undoLastSwitch(), .init(recordID: a, timerStart: t0))
        XCTAssertEqual(session.currentSide, .left)
        XCTAssertEqual(session.currentSegmentStart, t0)
        XCTAssertEqual(session.loggedRecordIDs, [])
        XCTAssertNil(session.undoLastSwitch())
    }

    func testMoveLastSwitchClampsToPreviousSegment() {
        let a = UUID()
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        session.closeCurrent(at: t0 + 2 * m, recordID: a)
        let move = session.moveLastSwitch(to: t0 - 3 * m)
        XCTAssertEqual(move, .init(recordID: a, end: t0 + 1))
        XCTAssertEqual(session.currentSegmentStart, t0 + 1)
        var fresh = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        XCTAssertNil(fresh.moveLastSwitch(to: t0))
    }

    func testMoveStartAfterSwitchClampsToFirstSegmentEnd() {
        let a = UUID()
        var (session, _) = switched(record: a)
        let move = session.moveStart(to: t0 + 20 * m)
        XCTAssertEqual(move.firstRecordID, a)
        XCTAssertEqual(move.firstRecordStart, t0 + 8 * m - 1)
        XCTAssertEqual(move.timerStart, t0 + 8 * m)
        XCTAssertEqual(session.start, t0 + 8 * m - 1)
        XCTAssertEqual(session.currentSegmentStart, t0 + 8 * m)
    }

    func testMoveStartBeforeSwitchMovesTheTimer() {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        let move = session.moveStart(to: t0 - 5 * m)
        XCTAssertEqual(move.timerStart, t0 - 5 * m)
        XCTAssertNil(move.firstRecordID)
        XCTAssertNil(move.firstRecordStart)
        XCTAssertEqual(session.start, t0 - 5 * m)
    }

    func testRestartAfterSwitchKeepsLoggedSegments() {
        let a = UUID()
        var (session, _) = switched(record: a)
        session.restart(at: t0 + 9 * m)
        XCTAssertEqual(session.loggedRecordIDs, [a])
        XCTAssertEqual(session.currentSegmentStart, t0 + 9 * m)
        XCTAssertEqual(session.start, t0)
        XCTAssertEqual(session.currentSide, .right)
    }

    func testSessionFromBeforeSegmentsLoggedDecodes() throws {
        let id = UUID()
        let old = Data(#"{"timerID":"\#(id.uuidString)","segments":[{"side":"left","start":0},{"side":"right","start":60}]}"#.utf8)
        let session = try WatchCoding.decoder.decode(BreastfeedingSession.self, from: old)
        XCTAssertEqual(session.loggedRecordIDs, [])
        XCTAssertEqual(session.currentSide, .right)
    }

    func testSessionWithLoggedSegmentsSurvivesTheTrip() throws {
        let (session, _) = switched()
        let data = try WatchCoding.encoder.encode(session)
        XCTAssertEqual(try WatchCoding.decoder.decode(BreastfeedingSession.self, from: data), session)
    }

    func testFeedingForASegmentHasTheSideAndNoNotes() {
        let (session, logged) = switched()
        let feeding = session.feeding(logged, childID: 2)
        XCTAssertEqual(feeding.childID, 2)
        XCTAssertEqual(feeding.method, "left breast")
        XCTAssertEqual(feeding.type, WatchFeedingType.breastMilk)
        XCTAssertEqual(feeding.start, t0)
        XCTAssertEqual(feeding.end, t0 + 8 * m)
        XCTAssertNil(feeding.notes)
    }

    // MARK: Corrections from elsewhere

    private func timer(_ id: UUID, start: Date) -> TimerSummary {
        TimerSummary(id: id, childID: 1, activity: .feeding, name: "Feeding", start: start)
    }

    func testReconcileKeepsSessionWhenTimerIsAtCurrentSegment() {
        let timerID = UUID()
        var session = BreastfeedingSession(timerID: timerID, side: .left, start: t0)
        session.closeCurrent(at: t0 + 8 * m, recordID: UUID())

        let result = WatchState.reconcile([timerID: session], with: [timerID: timer(timerID, start: t0 + 8 * m)])
        XCTAssertEqual(result[timerID], session)
    }

    func testReconcileDropsSessionWhenTimerMovedForwardElsewhere() {
        let timerID = UUID()
        var session = BreastfeedingSession(timerID: timerID, side: .left, start: t0)
        session.closeCurrent(at: t0 + 8 * m, recordID: UUID())
        let moved = timer(timerID, start: session.currentSegmentStart.addingTimeInterval(60))

        XCTAssertNil(session.reconciled(timerStart: moved.start))
        XCTAssertNil(WatchState.reconcile([timerID: session], with: [timerID: moved])[timerID])
    }

    func testReconcileFollowsEarlierStartOnlyWithoutLoggedSegments() {
        let timerID = UUID()
        let earlier = t0 - 2 * m

        let unlogged = BreastfeedingSession(timerID: timerID, side: .left, start: t0)
        XCTAssertEqual(unlogged.reconciled(timerStart: earlier)?.start, earlier)
        XCTAssertEqual(WatchState.reconcile([timerID: unlogged], with: [timerID: timer(timerID, start: earlier)])[timerID]?.start,
                       earlier)

        var logged = BreastfeedingSession(timerID: timerID, side: .left, start: t0)
        logged.closeCurrent(at: t0 + 8 * m, recordID: UUID())
        XCTAssertEqual(logged.reconciled(timerStart: t0 + 6 * m), logged)
    }

    /// A session saved before sides were logged at the switch: switched, nothing logged, and the
    /// timer still at the feeding's start. That is no move elsewhere, so it stays as it is.
    func testLegacySwitchedSessionReconcilesUnchanged() {
        let timerID = UUID()
        var legacy = BreastfeedingSession(timerID: timerID, side: .left, start: t0)
        legacy.switchSide(at: t0 + 8 * m)
        legacy.switchSide(at: t0 + 14 * m)

        XCTAssertEqual(legacy.reconciled(timerStart: t0), legacy)
        XCTAssertEqual(WatchState.reconcile([timerID: legacy], with: [timerID: timer(timerID, start: t0)])[timerID],
                       legacy)
    }

    /// The running time shown is the feeding's, from the session's start, not the timer's, which
    /// moves to each switch.
    func testRunningTimeCountsFromTheSessionStart() {
        let timerID = UUID()
        var session = BreastfeedingSession(timerID: timerID, side: .left, start: t0)
        session.closeCurrent(at: t0 + 8 * m, recordID: UUID())
        let running = timer(timerID, start: t0 + 8 * m)

        XCTAssertEqual(WatchState.runningSince(running, session: session), t0)
        XCTAssertEqual(WatchState.runningSince(running, session: nil), t0 + 8 * m)
        let other = BreastfeedingSession(timerID: UUID(), side: .left, start: t0 - m)
        XCTAssertEqual(WatchState.runningSince(running, session: other), t0 + 8 * m,
                       "another timer's session says nothing about this one")
    }

    func testSessionIgnoresTheServersRoundingAndDropsEndedTimers() {
        let running = UUID(), ended = UUID()
        let start = t0.addingTimeInterval(0.4)
        let sessions = [running: BreastfeedingSession(timerID: running, side: .right, start: start),
                        ended: BreastfeedingSession(timerID: ended, side: .left, start: t0)]
        let timer = TimerSummary(id: running, childID: 1, activity: .feeding, name: "Feeding", start: t0)

        let result = WatchState.reconcile(sessions, with: [running: timer])
        XCTAssertEqual(result.keys.sorted { $0.uuidString < $1.uuidString }, [running])
        XCTAssertEqual(result[running]?.start, start)
    }

    func testActionsBelongOnlyToTheServerTheyWereMadeFor() {
        let action = WatchAction(command: .discardTimer(timerID: UUID()), server: "https://a.example")
        XCTAssertTrue(action.belongs(toServer: "https://a.example"))
        XCTAssertFalse(action.belongs(toServer: "https://b.example"))
        XCTAssertFalse(action.belongs(toServer: nil))
        XCTAssertTrue(WatchAction(command: .discardTimer(timerID: UUID())).belongs(toServer: nil))
    }

    // MARK: Sent to the server directly

    func testServerRefPrefersWhatTheWatchSentAndForgetsDeletions() throws {
        let timerID = UUID(), changeID = UUID()
        let timer = TimerSummary(id: timerID, childID: 1, activity: .feeding, name: "Feeding", start: t0, serverID: 40)
        let snap = snapshot(changes: [ChangeSummary(recordID: changeID, time: t0, wet: true, solid: false, serverID: 9)],
                            timers: [timer])
        XCTAssertEqual(WatchState.serverRef(for: timerID, snapshot: snap, direct: [:])?.id, 40)
        XCTAssertEqual(WatchState.serverRef(for: changeID, snapshot: snap, direct: [:])?.path, WatchAPI.changes)

        let mine = UUID()
        let payload = try JSONSerialization.data(withJSONObject: ["id": 77, "child": 1])
        let sent = WatchDirectResult(records: [mine: .init(path: WatchAPI.changes, payload: payload)], complete: true)
        XCTAssertEqual(WatchState.serverRef(for: mine, snapshot: snap, direct: [UUID(): sent])?.id, 77)

        let gone = WatchDirectResult(deleted: [timerID], complete: true)
        XCTAssertNil(WatchState.serverRef(for: timerID, snapshot: snap, direct: [UUID(): gone]))
        XCTAssertNil(WatchState.serverRef(for: UUID(), snapshot: snap, direct: [:]))
    }

    func testOnlyFullyDeliveredActionsStopWaiting() {
        let a = WatchAction(command: .discardTimer(timerID: UUID()))
        let b = WatchAction(command: .discardTimer(timerID: UUID()))
        let c = WatchAction(command: .discardTimer(timerID: UUID()))
        let direct = [a.id: WatchDirectResult(complete: true), b.id: WatchDirectResult(complete: false)]
        XCTAssertEqual(WatchState.undelivered([a, b, c], direct: direct).map(\.id), [b.id, c.id])
    }

    func testCredentialsAndResultsSurviveTheTrip() throws {
        let credentials = WatchCredentials(server: "https://a.example", baseURL: URL(string: "https://a.example")!,
                                           token: "t", headers: [.init(name: "X-Gate", value: "v")])
        let data = try WatchCoding.encoder.encode(credentials)
        XCTAssertEqual(try WatchCoding.decoder.decode(WatchCredentials.self, from: data), credentials)

        let result = WatchDirectResult(records: [UUID(): .init(path: WatchAPI.timers, payload: Data("{\"id\":3}".utf8))],
                                       deleted: [UUID()], complete: false)
        let encoded = try WatchCoding.encoder.encode([UUID(): result])
        XCTAssertEqual(try WatchCoding.decoder.decode([UUID: WatchDirectResult].self, from: encoded).values.first, result)
        XCTAssertEqual(result.records.values.first?.serverID, 3)
    }

    func testRequestBodiesMatchWhatTheAppSends() {
        let feeding = WatchFeeding(childID: 1, start: t0, end: t0.addingTimeInterval(60),
                                   type: "breast milk", method: "left breast", notes: "")
        let (path, body) = WatchAPI.record(.feeding(feeding))
        XCTAssertEqual(path, "feedings")
        XCTAssertEqual(body["start"] as? String, APIDate.isoDateTime.string(from: t0))
        XCTAssertNil(body["notes"], "empty notes are left out")
        XCTAssertEqual(WatchAPI.timer(childID: 1, activity: .tummyTime, start: t0)["name"] as? String,
                       TimerActivity.tummyTime.timerName)
        XCTAssertEqual(EntityKind.tummyTime.path, WatchAPI.tummyTimes)
        XCTAssertEqual(EntityKind.change.path, WatchAPI.changes)
        XCTAssertEqual(EntityKind.timer.path, WatchAPI.timers)
        XCTAssertEqual(EntityKind.sleep.path, WatchAPI.sleep)
    }

    // MARK: Wire format

    func testActionsSurviveTheTrip() throws {
        let feeding = WatchFeeding(childID: 1, start: t0, end: t0.addingTimeInterval(60),
                                   type: "breast milk", method: "both breasts", notes: "Left 1 min, Right 0 min")
        let actions = [
            WatchAction(command: .logChange(recordID: UUID(), childID: 1, time: t0, wet: true, solid: true)),
            WatchAction(command: .startTimer(timerID: UUID(), childID: 1, activity: .feeding, start: t0)),
            WatchAction(command: .setTimerStart(timerID: UUID(), start: t0)),
            WatchAction(command: .finishTimer(timerID: UUID(), recordID: UUID(), record: .feeding(feeding))),
            WatchAction(command: .finishTimer(timerID: UUID(), recordID: UUID(), record: .sleep(childID: 1, start: t0, end: t0))),
            WatchAction(command: .discardTimer(timerID: UUID())),
            WatchAction(command: .deleteRecord(recordID: UUID()), server: "https://a.example"),
        ]
        let data = try WatchCoding.encoder.encode(actions)
        XCTAssertEqual(try WatchCoding.decoder.decode([WatchAction].self, from: data), actions)
    }

    func testCommandsDecodeAndRoundTrip() throws {
        let feeding = WatchFeeding(childID: 1, start: t0, end: t0.addingTimeInterval(480),
                                   type: "breast milk", method: "left breast", notes: nil)
        let recordID = UUID()
        let commands: [WatchAction.Command] = [
            .logRecord(recordID: recordID, record: .feeding(feeding)),
            .setRecordTimes(recordID: recordID, start: t0, end: nil),
            .setRecordTimes(recordID: recordID, start: nil, end: t0),
        ]
        for command in commands {
            let action = WatchAction(createdAt: t0, command: command)
            let data = try WatchCoding.encoder.encode(action)
            XCTAssertEqual(try WatchCoding.decoder.decode(WatchAction.self, from: data), action)
        }
        XCTAssertNil(commands[0].target)
        XCTAssertEqual(commands[1].target, recordID)

        let times = WatchAPI.times(start: t0, end: nil)
        XCTAssertEqual(Set(times.keys), ["start"])
        XCTAssertEqual(times["start"] as? String, WatchAPI.iso(t0))
        XCTAssertEqual(Set(WatchAPI.times(start: nil, end: t0).keys), ["end"])
    }

    func testSnapshotContentIgnoresWhenItWasBuilt() {
        var later = snapshot()
        later.generatedAt = t0.addingTimeInterval(60)
        XCTAssertTrue(snapshot().sameContent(as: later))
        later.signedIn = false
        XCTAssertFalse(snapshot().sameContent(as: later))
    }
}
