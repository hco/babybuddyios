import XCTest
@testable import BabyBuddy

/// Reading the minutes per side back out of a both-breasts feeding's notes.
final class SideNotesTests: XCTestCase {
    private let names: [BreastSide: [String]] = [.left: ["Left", "Links"], .right: ["Right", "Rechts"]]

    func testEnglishNotesRead() {
        XCTAssertEqual(SideNotes.minutes(in: "Left 8 min, right 6 min", names: names), [.left: 8, .right: 6])
    }

    func testGermanNotesWithTheRightSideFirstRead() {
        XCTAssertEqual(SideNotes.minutes(in: "Rechts 12 Min., links 3 Min.", names: names), [.left: 3, .right: 12])
    }

    func testNotesNamingOneSideGiveNothing() {
        XCTAssertNil(SideNotes.minutes(in: "Left 8 min", names: names))
    }

    func testNotesNamingASideTwiceGiveNothing() {
        XCTAssertNil(SideNotes.minutes(in: "Left 8 min, left 6 min, right 2 min", names: names))
    }

    func testOtherNotesGiveNothing() {
        XCTAssertNil(SideNotes.minutes(in: "Sleepy, 2 tries", names: names))
        XCTAssertNil(SideNotes.minutes(in: "", names: names))
    }

    func testTextAroundTheSidesIsIgnored() {
        XCTAssertEqual(SideNotes.minutes(in: "Left 8 min, right 6 min. Fussy at the end.", names: names),
                       [.left: 8, .right: 6])
    }

    func testTheAppKnowsTheSideNamesItWritesNotesIn() {
        XCTAssertTrue(WatchSnapshotBuilder.sideNames[.left]?.contains("Left") == true)
        XCTAssertTrue(WatchSnapshotBuilder.sideNames[.right]?.contains("Rechts") == true)
    }
}
