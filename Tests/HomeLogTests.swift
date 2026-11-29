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
        XCTAssertEqual(payload["notes"] as? String, "")
        XCTAssertEqual(payload["start"] as? String, APIDate.isoDateTime.string(from: t0))
        XCTAssertEqual(payload["end"] as? String, APIDate.isoDateTime.string(from: t0.addingTimeInterval(600)))
    }

    func testBothSidesAreLoggedAsBothBreastsWithMinutesInTheNotes() {
        var session = BreastfeedingSession(timerID: UUID(), side: .right, start: t0)
        session.switchSide(at: t0.addingTimeInterval(8 * 60))
        let payload = HomeLog.feedingPayload(childID: 2, session: session, end: t0.addingTimeInterval(14 * 60))
        XCTAssertEqual(payload["method"] as? String, "both breasts")
        let notes = try? XCTUnwrap(payload["notes"] as? String)
        XCTAssertTrue(notes?.contains("8") == true && notes?.contains("6") == true, notes ?? "")
    }

    func testSidesFixedAfterwards() {
        let end = t0.addingTimeInterval(14 * 60)
        let both = HomeLog.session(start: t0, end: end, sides: .both, first: .left,
                                   switchAt: t0.addingTimeInterval(6 * 60))
        XCTAssertEqual(both.method(until: end), .bothBreasts)
        XCTAssertEqual(both.minutes(until: end)[.left], 6)
        XCTAssertEqual(both.minutes(until: end)[.right], 8)
        XCTAssertEqual(both.side(at: end), .right)

        let onlyRight = HomeLog.session(start: t0, end: end, sides: .right, first: .left, switchAt: t0)
        XCTAssertEqual(onlyRight.method(until: end), .rightBreast)

        // A switch time outside the feeding is kept inside it.
        let late = HomeLog.session(start: t0, end: end, sides: .both, first: .left,
                                   switchAt: end.addingTimeInterval(600))
        XCTAssertEqual(late.method(until: end), .leftBreast, "Switching at the very end leaves one side")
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
