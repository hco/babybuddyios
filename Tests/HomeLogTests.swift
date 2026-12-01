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

    func testOneSideIsLoggedAsThatBreastWithoutNotes() {
        let session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        let payload = HomeLog.feedingPayload(childID: 2, session: session, end: t0.addingTimeInterval(600))
        XCTAssertEqual(payload["method"] as? String, "left breast")
        XCTAssertEqual(payload["type"] as? String, "breast milk")
        XCTAssertNil(payload["notes"])
        XCTAssertEqual(payload["start"] as? String, APIDate.isoDateTime.string(from: t0))
        XCTAssertEqual(payload["end"] as? String, APIDate.isoDateTime.string(from: t0.addingTimeInterval(600)))
    }

    func testSegmentIsLoggedAsItsBreastWithoutNotes() {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        let record = session.closeCurrent(at: t0.addingTimeInterval(8 * 60), recordID: UUID())
        let payload = HomeLog.segmentPayload(record, childID: 2)
        XCTAssertEqual(payload["child"] as? Int, 2)
        XCTAssertEqual(payload["type"] as? String, "breast milk")
        XCTAssertEqual(payload["method"] as? String, "left breast")
        XCTAssertEqual(payload["start"] as? String, APIDate.isoDateTime.string(from: t0))
        XCTAssertEqual(payload["end"] as? String, APIDate.isoDateTime.string(from: t0.addingTimeInterval(8 * 60)))
        XCTAssertNil(payload["notes"])
    }

    func testFinishLogsTheCurrentSegmentOnly() {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        session.closeCurrent(at: t0.addingTimeInterval(8 * 60), recordID: UUID())
        let payload = HomeLog.feedingPayload(childID: 2, session: session, end: t0.addingTimeInterval(14 * 60))
        XCTAssertEqual(payload["start"] as? String, APIDate.isoDateTime.string(from: t0.addingTimeInterval(8 * 60)))
        XCTAssertEqual(payload["end"] as? String, APIDate.isoDateTime.string(from: t0.addingTimeInterval(14 * 60)))
        XCTAssertEqual(payload["method"] as? String, "right breast")
        XCTAssertNil(payload["notes"])
    }

    /// A session saved before sides were logged at the switch has its earlier sides unlogged: Done
    /// logs them first, one feeding per side, then the running one.
    func testOldSwitchedSessionFinishesAsOneFeedingPerSide() {
        var session = BreastfeedingSession(timerID: UUID(), side: .left, start: t0)
        session.switchSide(at: t0.addingTimeInterval(8 * 60))
        session.switchSide(at: t0.addingTimeInterval(14 * 60))
        let end = t0.addingTimeInterval(20 * 60)

        let earlier = HomeLog.unloggedSides(childID: 2, session: &session)
        let last = HomeLog.feedingPayload(childID: 2, session: session, end: end)
        let feedings = earlier.map(\.payload) + [last]
        XCTAssertEqual(feedings.map { $0["method"] as? String }, ["left breast", "right breast", "left breast"])
        XCTAssertEqual(feedings.map { $0["start"] as? String },
                       [0, 8, 14].map { APIDate.isoDateTime.string(from: t0.addingTimeInterval($0 * 60)) })
        XCTAssertEqual(feedings.map { $0["end"] as? String },
                       [8, 14, 20].map { APIDate.isoDateTime.string(from: t0.addingTimeInterval($0 * 60)) })
        XCTAssertTrue(feedings.allSatisfy { $0["notes"] == nil })
        XCTAssertEqual(session.loggedRecordIDs, earlier.map(\.recordID))
        XCTAssertTrue(HomeLog.unloggedSides(childID: 2, session: &session).isEmpty, "Each side is logged once")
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
        let record = UUID()
        XCTAssertEqual(HomeLog.nextSide(method: "right breast", recordID: record, remembered: nil), .left)
        XCTAssertNil(HomeLog.nextSide(method: "both breasts", recordID: record, remembered: nil))
        XCTAssertNil(HomeLog.nextSide(method: "bottle", recordID: record, remembered: nil))
        // This device remembers where a both-sides feeding it logged ended.
        let remembered = RememberedSide(recordID: record, side: .right)
        XCTAssertEqual(HomeLog.nextSide(method: "both breasts", recordID: record, remembered: remembered), .left)
        // A newer feeding logged elsewhere wins over what's remembered for an older one.
        XCTAssertEqual(HomeLog.nextSide(method: "left breast", recordID: UUID(), remembered: remembered), .right)
    }

    func testSessionsSurviveARelaunchAndArePrunedWithTheirTimer() throws {
        let suite = "HomeLogTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let running = UUID(), stopped = UUID()

        let store = BreastfeedingSessions(defaults: defaults)
        store[running] = BreastfeedingSession(timerID: running, side: .left, start: t0)
        store[stopped] = BreastfeedingSession(timerID: stopped, side: .right, start: t0)
        store.remember(.right, record: UUID(), child: 3)

        let reloaded = BreastfeedingSessions(defaults: defaults)
        XCTAssertEqual(reloaded[running]?.currentSide, .left)
        XCTAssertEqual(reloaded.lastSides[3]?.side, .right)

        reloaded.prune(keeping: [running])
        XCTAssertNotNil(reloaded[running])
        XCTAssertNil(BreastfeedingSessions(defaults: defaults)[stopped])
    }
}
