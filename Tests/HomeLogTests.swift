import XCTest
@testable import BabyBuddy

/// Home's one-tap logging: what a diaper or a breastfeeding is saved as, and which side comes next.
@MainActor
final class HomeLogTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: Diapers

    func testDiaperKindsMapToWetAndSolid() {
        let wet = HomeLog.changePayload(childID: 1, time: t0, diaper: .wet)
        XCTAssertEqual(wet["wet"] as? Bool, true)
        XCTAssertEqual(wet["solid"] as? Bool, false)
        let both = HomeLog.changePayload(childID: 1, time: t0, diaper: .both)
        XCTAssertEqual(both["wet"] as? Bool, true)
        XCTAssertEqual(both["solid"] as? Bool, true)
        XCTAssertEqual(both["child"] as? Int, 1)
        XCTAssertEqual(both["time"] as? String, APIDate.isoDateTime.string(from: t0))
    }

    func testColorOnlyGoesWithStool() {
        XCTAssertEqual(HomeLog.changePayload(childID: 1, time: t0, diaper: .solid, color: .green)["color"] as? String,
                       "green")
        XCTAssertEqual(HomeLog.changePayload(childID: 1, time: t0, diaper: .wet, color: .green)["color"] as? String,
                       "", "A wet diaper has no stool color")
    }

    func testCorrectingADiaperKeepsItsNotesAndTags() {
        let base: [String: Any] = ["child": 1, "time": "x", "wet": true, "solid": false,
                                   "notes": "rash", "tags": ["cream"]]
        let payload = HomeLog.changePayload(childID: 1, time: t0, diaper: .solid, color: .yellow, keeping: base)
        XCTAssertEqual(payload["notes"] as? String, "rash")
        XCTAssertEqual(payload["tags"] as? [String], ["cream"])
        XCTAssertEqual(payload["wet"] as? Bool, false)
        XCTAssertEqual(HomeLog.Diaper(payload: payload), .solid)
    }

    func testDiaperKindFromAPayload() {
        XCTAssertEqual(HomeLog.Diaper(payload: ["wet": true, "solid": true]), .both)
        XCTAssertEqual(HomeLog.Diaper(payload: ["wet": true]), .wet)
        XCTAssertNil(HomeLog.Diaper(payload: ["wet": false, "solid": false]))
    }

    // MARK: Breastfeeding

    func testSideIsLoggedAsThatBreastWithoutNotes() {
        let payload = HomeLog.sidePayload(childID: 2, side: .left, start: t0, end: t0.addingTimeInterval(600))
        XCTAssertEqual(payload["child"] as? Int, 2)
        XCTAssertEqual(payload["method"] as? String, "left breast")
        XCTAssertEqual(payload["type"] as? String, "breast milk")
        XCTAssertNil(payload["notes"])
        XCTAssertEqual(payload["start"] as? String, APIDate.isoDateTime.string(from: t0))
        XCTAssertEqual(payload["end"] as? String, APIDate.isoDateTime.string(from: t0.addingTimeInterval(600)))
        XCTAssertEqual(HomeLog.sidePayload(childID: 2, side: .right, start: t0, end: t0.addingTimeInterval(-5))["end"]
                       as? String, APIDate.isoDateTime.string(from: t0), "never ends before it starts")
    }

    // MARK: Breastfeeding plans

    private func minutes(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }

    /// IDs handed out in order, for the sides an older session left unlogged.
    private func ids(_ list: [UUID]) -> () -> UUID {
        var rest = list
        return { rest.removeFirst() }
    }

    /// A session saved by an older version, switched at 8 and 14 minutes with no side logged.
    private func oldSession() -> BreastfeedingSession {
        var s = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        s.switchSide(at: minutes(8))
        s.switchSide(at: minutes(14))
        return s
    }

    func testSwitchLogsTheSideLeftThenStartsTheTimerThere() {
        let s = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        let r = UUID()
        let plan = HomeFeedingPlan.switchSide(s, at: minutes(8), recordID: r)
        XCTAssertEqual(plan.writes, [.logSide(recordID: r, side: .left, start: t0, end: minutes(8)),
                                     .setTimerStart(minutes(8))])
        XCTAssertEqual(plan.session.currentSide, .right)
        XCTAssertEqual(plan.session.loggedRecordIDs, [r])
    }

    func testSwitchLogsOlderUnloggedSidesFirst() {
        let b1 = UUID(), b2 = UUID(), r = UUID()
        let plan = HomeFeedingPlan.switchSide(oldSession(), at: minutes(20), recordID: r, backlogRecordID: ids([b1, b2]))
        XCTAssertEqual(plan.writes, [
            .logSide(recordID: b1, side: .left, start: t0, end: minutes(8)),
            .logSide(recordID: b2, side: .right, start: minutes(8), end: minutes(14)),
            .logSide(recordID: r, side: .left, start: minutes(14), end: minutes(20)),
            .setTimerStart(minutes(20)),
        ])
        XCTAssertEqual(plan.session.loggedRecordIDs, [b1, b2, r])
        XCTAssertEqual(plan.session.currentSide, .right)
    }

    func testUndoDeletesTheSideThenMovesTheTimerBack() {
        let r = UUID()
        let switched = HomeFeedingPlan.switchSide(BreastfeedingSession(timerID: UUID(), side: .left, start: t0),
                                                  at: minutes(8), recordID: r).session
        let plan = HomeFeedingPlan.undoSwitch(switched)
        XCTAssertEqual(plan?.writes, [.deleteRecord(recordID: r), .setTimerStart(t0)])
        XCTAssertEqual(plan?.session.currentSide, .left)
        XCTAssertEqual(plan?.session.loggedRecordIDs, [])
        XCTAssertNil(HomeFeedingPlan.undoSwitch(BreastfeedingSession(timerID: UUID(), side: .left, start: t0)),
                     "nothing to undo before a switch")
    }

    func testChipsMoveTheSideEndThenTheTimer() throws {
        let r = UUID()
        let switched = HomeFeedingPlan.switchSide(BreastfeedingSession(timerID: UUID(), side: .left, start: t0),
                                                  at: minutes(10), recordID: r).session
        let earlier = try XCTUnwrap(HomeFeedingPlan.moveSwitch(switched, to: minutes(5)))
        XCTAssertEqual(earlier.writes, [.setRecordTimes(recordID: r, start: nil, end: minutes(5)),
                                        .setTimerStart(minutes(5))])
        let later = try XCTUnwrap(HomeFeedingPlan.moveSwitch(earlier.session, to: minutes(9)))
        XCTAssertEqual(later.writes, [.setRecordTimes(recordID: r, start: nil, end: minutes(9)),
                                      .setTimerStart(minutes(9))])
        XCTAssertEqual(later.session.loggedRecordIDs, [r])
        XCTAssertNil(HomeFeedingPlan.moveSwitch(BreastfeedingSession(timerID: UUID(), side: .left, start: t0),
                                                to: minutes(1)))
    }

    func testChangingTheStartMovesTheTimerOrTheFirstSide() {
        let before = HomeFeedingPlan.moveStart(BreastfeedingSession(timerID: UUID(), side: .left, start: t0),
                                               to: minutes(-5))
        XCTAssertEqual(before.writes, [.setTimerStart(minutes(-5))])

        let r = UUID()
        let switched = HomeFeedingPlan.switchSide(BreastfeedingSession(timerID: UUID(), side: .left, start: t0),
                                                  at: minutes(8), recordID: r).session
        let after = HomeFeedingPlan.moveStart(switched, to: minutes(-5))
        XCTAssertEqual(after.writes, [.setRecordTimes(recordID: r, start: minutes(-5), end: nil)],
                       "the timer runs from the switch and stays there")
        XCTAssertEqual(after.session.start, minutes(-5))
        XCTAssertEqual(after.session.currentSegmentStart, minutes(8))
    }

    func testRestartMovesOnlyTheTimerAndKeepsLoggedSides() {
        let r = UUID()
        let switched = HomeFeedingPlan.switchSide(BreastfeedingSession(timerID: UUID(), side: .left, start: t0),
                                                  at: minutes(8), recordID: r).session
        let plan = HomeFeedingPlan.restart(switched, at: minutes(12))
        XCTAssertEqual(plan.writes, [.setTimerStart(minutes(12))])
        XCTAssertEqual(plan.session.loggedRecordIDs, [r])
        XCTAssertEqual(plan.session.currentSegmentStart, minutes(12))
    }

    func testDoneLogsTheRunningSideFromTheTimer() {
        let r = UUID(), f = UUID()
        let switched = HomeFeedingPlan.switchSide(BreastfeedingSession(timerID: UUID(), side: .left, start: t0),
                                                  at: minutes(8), recordID: r).session
        let plan = HomeFeedingPlan.finish(switched, end: minutes(14), recordID: f)
        XCTAssertEqual(plan.writes, [.finishTimer(recordID: f, side: .right, start: minutes(8), end: minutes(14))])
        XCTAssertEqual(plan.session.loggedRecordIDs, [r])
    }

    /// A session saved before sides were logged at the switch: Done logs its earlier sides first,
    /// one feeding per side, then the running one.
    func testDoneLogsOlderUnloggedSidesFirst() {
        let b1 = UUID(), b2 = UUID(), f = UUID()
        let plan = HomeFeedingPlan.finish(oldSession(), end: minutes(20), recordID: f, backlogRecordID: ids([b1, b2]))
        XCTAssertEqual(plan.writes, [
            .logSide(recordID: b1, side: .left, start: t0, end: minutes(8)),
            .logSide(recordID: b2, side: .right, start: minutes(8), end: minutes(14)),
            .finishTimer(recordID: f, side: .left, start: minutes(14), end: minutes(20)),
        ])
        XCTAssertEqual(plan.session.loggedRecordIDs, [b1, b2], "the saved sheet's Undo removes them too")
    }

    /// Discarding a stopped breastfeeding outside the hero: the sides logged at the switches go
    /// first, then the timer.
    func testDiscardDeletesLoggedSidesThenTheTimer() {
        let r1 = UUID(), r2 = UUID()
        var s = HomeFeedingPlan.switchSide(BreastfeedingSession(timerID: UUID(), side: .left, start: t0),
                                           at: minutes(8), recordID: r1).session
        s = HomeFeedingPlan.switchSide(s, at: minutes(14), recordID: r2).session
        XCTAssertEqual(HomeFeedingPlan.discard(s).writes, [.deleteRecord(recordID: r1), .deleteRecord(recordID: r2),
                                                           .discardTimer])
        XCTAssertEqual(HomeFeedingPlan.discard(oldSession()).writes, [.discardTimer], "nothing was logged")
    }

    /// Logging a stopped breastfeeding in the editor saves only the side that was running: from
    /// the last switch, which is where the timer starts. Nothing is written for that.
    func testConvertingLogsFromTheRunningSide() {
        let s = HomeFeedingPlan.switchSide(BreastfeedingSession(timerID: UUID(), side: .left, start: t0),
                                           at: minutes(8)).session
        let plan = HomeFeedingPlan.convert(s, timerStart: minutes(8))
        XCTAssertEqual(plan.writes, [])
        XCTAssertEqual(plan.session, s)
        XCTAssertEqual(HomeFeedingPlan.method(s), .rightBreast)
        XCTAssertEqual(HomeFeedingPlan.method(BreastfeedingSession(timerID: UUID(), side: .left, start: t0)), .leftBreast)
    }

    /// An older session never logged its earlier sides, and its timer still runs from the
    /// feeding's start: they are logged first and the timer starts at the running side, so the
    /// editor's feeding doesn't overlap them.
    func testConvertingAnOldSessionLogsItsEarlierSidesFirst() {
        let b1 = UUID(), b2 = UUID()
        let plan = HomeFeedingPlan.convert(oldSession(), timerStart: t0, backlogRecordID: ids([b1, b2]))
        XCTAssertEqual(plan.writes, [
            .logSide(recordID: b1, side: .left, start: t0, end: minutes(8)),
            .logSide(recordID: b2, side: .right, start: minutes(8), end: minutes(14)),
            .setTimerStart(minutes(14)),
        ])
        XCTAssertEqual(plan.session.loggedRecordIDs, [b1, b2], "Discard after this deletes them too")
    }

    func testCorrectingTheSideWritesNothingAndOnlyBeforeASwitch() {
        let s = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        let plan = HomeFeedingPlan.correctSide(s, to: .right)
        XCTAssertEqual(plan?.writes, [])
        XCTAssertEqual(plan?.session.currentSide, .right)
        XCTAssertEqual(plan?.session.start, t0)
        let switched = HomeFeedingPlan.switchSide(s, at: minutes(8)).session
        XCTAssertNil(HomeFeedingPlan.correctSide(switched, to: .left))
    }

    /// The "Switched earlier?" chips: earlier is clamped by the session, and a later choice, up to
    /// where the switch was tapped, moves the same record's end back.
    func testSwitchMovesEarlierAndBackLater() {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        let record = UUID()
        session.closeCurrent(at: t0.addingTimeInterval(10 * 60), recordID: record)

        let early = HomeLog.moveSwitch(&session, to: t0.addingTimeInterval(5 * 60))
        XCTAssertEqual(early, BreastfeedingSession.SwitchMove(recordID: record, end: t0.addingTimeInterval(5 * 60)))
        let later = HomeLog.moveSwitch(&session, to: t0.addingTimeInterval(9 * 60))
        XCTAssertEqual(later, BreastfeedingSession.SwitchMove(recordID: record, end: t0.addingTimeInterval(9 * 60)))
        XCTAssertEqual(session.currentSegmentStart, t0.addingTimeInterval(9 * 60))
        XCTAssertEqual(session.currentSide, .right)
        XCTAssertEqual(session.loggedRecordIDs, [record])
        XCTAssertEqual(session.start, t0)

        let tooEarly = HomeLog.moveSwitch(&session, to: t0.addingTimeInterval(-3 * 60))
        XCTAssertEqual(tooEarly?.end, t0.addingTimeInterval(1), "The first side keeps a second")
    }

    func testMovingASwitchNeedsALoggedSide() {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        XCTAssertNil(HomeLog.moveSwitch(&session, to: t0.addingTimeInterval(60)))
        XCTAssertEqual(session.currentSegmentStart, t0)
    }

    func testSessionDroppedWhenTimerMovedElsewhere() throws {
        let suite = "HomeLogTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mine = UUID(), moved = UUID()
        var switched = BreastfeedingSession(timerID: mine, side: .left, start: t0)
        switched.closeCurrent(at: t0.addingTimeInterval(8 * 60), recordID: UUID())

        let store = BreastfeedingSessions(defaults: defaults)
        store[mine] = switched
        store[moved] = BreastfeedingSession(timerID: moved, side: .right, start: t0)
        // Its own switch moved this timer; another device switched the other one a minute later.
        store.reconcile(timerStarts: [mine: t0.addingTimeInterval(8 * 60), moved: t0.addingTimeInterval(60)])

        XCTAssertEqual(store[mine], switched)
        XCTAssertNil(store[moved])
        XCTAssertNil(BreastfeedingSessions(defaults: defaults)[moved], "The drop is saved")
    }

    func testNextSideIsTheOtherOne() {
        XCTAssertEqual(HomeLog.lastSide(method: "right breast"), .right)
        XCTAssertEqual(HomeLog.nextSide(method: "right breast"), .left)
        XCTAssertEqual(HomeLog.nextSide(method: "left breast"), .right)
        XCTAssertNil(HomeLog.nextSide(method: "both breasts"))
        XCTAssertNil(HomeLog.nextSide(method: "bottle"))
        XCTAssertNil(HomeLog.nextSide(method: nil))
    }

    func testSessionsLoadBesideAnOldRememberedSide() throws {
        let suite = "HomeLogTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let running = UUID()
        let first = BreastfeedingSessions(defaults: defaults)
        first[running] = BreastfeedingSession(timerID: running, side: .left, start: t0)
        // What the previous build kept next to the sessions.
        defaults.set(Data(#"{"3":{"recordID":"\#(UUID().uuidString)","side":"right"}}"#.utf8),
                     forKey: "breastfeedingLastSides")

        XCTAssertEqual(BreastfeedingSessions(defaults: defaults)[running]?.currentSide, .left)
    }

    func testSessionsSurviveARelaunchAndArePrunedWithTheirTimer() throws {
        let suite = "HomeLogTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let running = UUID(), stopped = UUID()

        let store = BreastfeedingSessions(defaults: defaults)
        store[running] = BreastfeedingSession(timerID: running, side: .left, start: t0)
        store[stopped] = BreastfeedingSession(timerID: stopped, side: .right, start: t0)

        let reloaded = BreastfeedingSessions(defaults: defaults)
        XCTAssertEqual(reloaded[running]?.currentSide, .left)

        reloaded.prune(keeping: [running])
        XCTAssertNotNil(reloaded[running])
        XCTAssertNil(BreastfeedingSessions(defaults: defaults)[stopped])
    }
}
