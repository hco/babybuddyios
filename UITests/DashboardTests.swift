import XCTest

/// Home's day summary and where it leads.
final class DashboardTests: UITestCase {
    /// On iPhone Duo the + sits in the rail, where it covered the first Latest row's time on the
    /// front display. A phone's + floats over the list, with room below the last row.
    func testAddButtonStaysClearOfLatest() throws {
        try XCTSkipUnless(hasRail, "A phone's + floats over the list")
        launch()
        let row = app.buttons.labeled("Diaper Change, ")
        reveal(row, in: app.scrollViews.firstMatch)
        attachScreen("home-latest")
        let add = expect(app.buttons["Add"])
        XCTAssertFalse(add.frame.intersects(row.frame), "Add should leave the first Latest row clear")
        expectAddButtonInRail()
    }

    func testLatestExplainsSessionEndWhileTimelineRetainsItsStartTime() {
        launch()
        // On an open display, Home also contains start-based rows in its Today pane.
        let sleep = expect(elements("label BEGINSWITH 'Sleep, ' AND label CONTAINS 'Woke'").firstMatch)
        expect(elements("label BEGINSWITH 'Feeding, ' AND label CONTAINS 'Feeding finished'").firstMatch)
        tap(sleep)
        expect(app.navigationBars["Timeline"])
        let rows = elements("label BEGINSWITH 'Sleep, '")
        XCTAssertGreaterThan(rows.count, 0)
        for row in rows.allElementsBoundByIndex {
            XCTAssertFalse(row.label.contains("Woke"), "Timeline rows retain their original start-time meaning")
        }
    }

    /// The seeded note falls between the sleep's start and its end, so the sleep sorts above the
    /// note only by its end, which is the time its row shows.
    func testLatestOrdersSessionsByTheTimeTheyShow() throws {
        launch()
        let sleep = expect(elements("label BEGINSWITH 'Sleep, ' AND label CONTAINS 'Woke'").firstMatch)
        _ = expect(element(labeled: "Note, Looking out at the garden."))
        // On an open display, Home also lists the note in its Today pane.
        let note = elements("label BEGINSWITH 'Note, Looking out at the garden.'").allElementsBoundByIndex
            .first { abs($0.frame.minX - sleep.frame.minX) < 1 }
        XCTAssertLessThan(sleep.frame.minY, try XCTUnwrap(note).frame.minY)
    }

    /// A TODAY tile opens that kind's day (#24), whose own "+" logs into it (#40) — and the status
    /// widget's tile link lands on the same screen (#45).
    func testTodayTileDrillDown() {
        launch(["BB_TOAST_SECONDS": "30"])
        let tile = expect(element(labeled: "Feedings, "))
        let count = Int(tile.label.components(separatedBy: ", ").last ?? "") ?? -1

        tap(tile)
        expect(app.navigationBars["Feeding · Today"])
        let rows = elements("label BEGINSWITH 'Feeding, '")
        XCTAssertEqual(rows.count, count, "The day should list what the tile counted")

        tap(app.buttons["Add Feeding"])
        let editor = expect(app.navigationBars["New Feeding"])
        tap(editor.buttons["Save"])
        let toast = expect(app.otherElements["Logged Feeding"])
        XCTAssertEqual(rows.count, count + 1)
        tap(app.buttons["Undo"])
        expectGone(toast)
        XCTAssertEqual(rows.count, count)

        back(from: "Feeding · Today")
        expect(element(labeled: "Feedings, "))
        app.open(URL(string: "babybuddy://day/feeding")!)
        expect(app.navigationBars["Feeding · Today"])
    }

    /// At the largest text size the Today tiles take a row each: two to a row broke their labels a
    /// syllable per line.
    func testHomeFitsTheLargestText() {
        launch(largestText: true)
        let feedings = app.descendants(matching: .any)["today-feeding"]
        let sleep = app.descendants(matching: .any)["today-sleep"]
        for _ in 0..<12 where !sleep.isHittable { app.scrollViews.firstMatch.swipeUp() }
        expect(sleep)
        XCTAssertEqual(sleep.frame.minX, feedings.frame.minX, accuracy: 1, "Sleep should sit under Feedings")
        XCTAssertGreaterThan(sleep.frame.minY, feedings.frame.maxY - 1, "Sleep should sit under Feedings")
        XCTAssertGreaterThan(feedings.frame.width, app.windows.firstMatch.frame.width * 0.6,
                             "A tile should take the pane's width")
        if hasRail { expectAddButtonInRail() }
    }

    /// Latest shows the newest record of every kind, occasional ones included: the seeded note and
    /// weigh-in, and a dose as soon as it is logged.
    func testLatestShowsEveryKind() {
        launch()
        expect(element(labeled: "Note, Looking out at the garden."))
        expect(element(labeled: "Weight, 5.4"))
        XCTAssertFalse(element(labeled: "Medication, ").exists)

        openEditor("Medication")
        let bar = expect(app.navigationBars["New Medication"])
        let name = app.textFields["Name"]
        name.tap()
        name.typeText("Tylenol")
        tap(bar.buttons["Save"])
        expectGone(bar)
        expect(element(labeled: "Medication, Tylenol"))
    }

    /// A Latest row opens the Timeline filtered to its kind, not the record's editor: every
    /// cached sleep, grouped by day, and nothing else.
    func testLatestRowOpensFilteredTimeline() {
        launch()
        tap(element(labeled: "Sleep, "))
        expect(app.navigationBars["Timeline"])
        XCTAssertFalse(app.navigationBars["Edit Sleep"].exists)
        XCTAssertGreaterThan(elements("label BEGINSWITH 'Sleep, '").count, 1)
        XCTAssertEqual(elements("label BEGINSWITH 'Feeding, '").count, 0, "Only sleep passes the filter")

        tap(app.buttons["Filters"])
        tap(app.buttons["Clear Filters"])
        tap(app.navigationBars["Filters"].buttons["Done"])
        expect(elements("label BEGINSWITH 'Feeding, '").firstMatch)
    }

    /// The three support surfaces, each forced onto the Dashboard by `BB_NUDGE` rather than by
    /// aging an install a week (#59). Every one of them takes no for an answer, and the milestone's
    /// ask opens the supporter sheet.
    func testSupportNudgeSurfaces() {
        let gentle = app.staticTexts["Enjoying Baby\u{00a0}Buddy\u{00a0}Companion?"]
        launch(["BB_NUDGE": "gentle"])
        expect(gentle)
        tap(app.buttons["Maybe later"])
        expectGone(gentle)

        launch(["BB_NUDGE": "milestone"])
        expect(app.staticTexts["MILESTONE"]) // the eyebrow is uppercased in the design system
        expect(elements("label CONTAINS 'activities logged'").firstMatch)
        tap(app.buttons["Become a Supporter"])
        expect(app.staticTexts["Purchases aren't available in this build."])

        launch(["BB_NUDGE": "banner"])
        let banner = element(labeled: "Free for everyone. If the app helps")
        expect(banner)
        tap(app.buttons["Dismiss"])
        expectGone(banner)
    }

    /// At the largest text the nudges' copy scrolls, but their buttons stay in view: the gentle
    /// ask's in its card, the milestone's pinned under the sheet's copy.
    func testSupportNudgeCopyAndButtonsAreReachableAtTheLargestText() {
        launch(["BB_NUDGE": "gentle"], largestText: true)
        allowNotificationsIfAsked()
        let support = expect(app.buttons["Become a Supporter"])
        let later = expect(app.buttons["Maybe later"])
        XCTAssertTrue(support.isHittable)
        XCTAssertTrue(later.isHittable)
        expectReadableText(
            "Every feature is free — no locks, no subscriptions. If the app has earned a place in your routine, you can chip in to keep it growing.",
            above: support, minimumHeight: 150)
        XCTAssertTrue(support.isHittable)
        XCTAssertTrue(later.isHittable)
        tap(later)
        expectGone(later)

        launch(["BB_NUDGE": "milestone"], largestText: true)
        allowNotificationsIfAsked()
        expect(support)
        let notNow = expect(app.buttons["Not now"])
        XCTAssertTrue(support.isHittable)
        XCTAssertTrue(notNow.isHittable)
        expectReadableText(
            "Baby Buddy Companion has been there for every one of them. It's free for everyone — supporters are what keep it that way.",
            above: support, minimumHeight: 110)
        XCTAssertTrue(support.isHittable)
        XCTAssertTrue(notNow.isHittable)
        tap(support)
        expect(app.staticTexts["Support Baby Buddy Companion"])
    }

    // MARK: One-tap logging

    /// The count a Today tile shows, from its label ("Diapers, 3"). The tiles sit in a lazy grid,
    /// which isn't there while a tall card above keeps it off screen: scroll to it, then back.
    private func tileCount(_ prefix: String) -> Int {
        let tile = element(labeled: prefix)
        let scroll = app.scrollViews.firstMatch
        var swipes = 0
        while !tile.waitForExistence(timeout: 1), swipes < 6 {
            scroll.swipeUp()
            swipes += 1
        }
        let count = Int(expect(tile).label.components(separatedBy: ", ").last ?? "") ?? -1
        for _ in 0..<swipes { scroll.swipeDown() }
        return count
    }

    /// One tap on Wet logs a diaper. Another kind while the entry is still open changes that same
    /// entry rather than logging a second, and Undo takes it back.
    func testDiaperLogsInOneTapAndAnotherKindCorrectsIt() {
        launch()
        let before = tileCount("Diapers, ")

        tap(app.buttons["Log wet diaper"])
        expect(element(labeled: "Wet logged"))
        XCTAssertEqual(tileCount("Diapers, "), before + 1)

        tap(app.buttons["Change to solid"])
        let corrected = expect(element(labeled: "Changed to solid"))
        XCTAssertEqual(tileCount("Diapers, "), before + 1, "A correction is no second entry")
        tap(app.buttons["Yellow"])
        tap(app.buttons["10 min ago"])

        tap(app.buttons["Undo diaper"])
        expectGone(corrected)
        XCTAssertEqual(tileCount("Diapers, "), before)
    }

    /// A tap on a side starts a breastfeeding, the other side right after fixes a wrong start, and
    /// Done saves it, with a diaper from the same sheet.
    func testBreastfeedingStartsOnASideAndDoneSavesIt() {
        launch()
        let feedings = tileCount("Feedings, ")
        let diapers = tileCount("Diapers, ")

        tap(app.buttons["Start left"])
        expect(app.staticTexts["Left started"])
        tap(app.buttons["Actually right"])
        expect(app.staticTexts["Corrected to right"])
        expect(app.buttons["Right, running"])

        tap(app.buttons["Finish breastfeeding"])
        expect(element(labeled: "Feeding saved"))
        tap(app.buttons["saved-diaper-wet"])
        expect(element(labeled: "Diaper: Wet"))
        tap(app.buttons["OK"])

        expect(app.buttons["Start left"])
        XCTAssertEqual(tileCount("Feedings, "), feedings + 1)
        XCTAssertEqual(tileCount("Diapers, "), diapers + 1)
    }

    /// Started before the tap: the start moves back and the running time with it.
    func testBreastfeedingStartCanBeMovedEarlier() {
        launch()
        tap(app.buttons["Start right"])
        let start = expect(app.buttons.labeled("Change start time, "))
        let before = start.label
        tap(start)
        tap(app.buttons["5 min earlier"])
        tap(app.buttons["Apply"])
        expect(start, matching: NSPredicate { object, _ in (object as? XCUIElement)?.label != before },
               timeout: 10, describedAs: "to show the earlier start")
    }

    /// A switch logs the side just left as its own feeding at once, Undo takes it back, and Done
    /// logs the side that was running.
    func testBreastfeedingSwitchLogsTheFirstSide() {
        launch()
        let before = tileCount("Feedings, ")

        tap(app.buttons["Start left"])
        // Five minutes in, a tap on the other side is a switch rather than a fix of the start.
        let start = expect(app.buttons.labeled("Change start time, "))
        let label = start.label
        tap(start)
        tap(app.buttons["5 min earlier"])
        tap(app.buttons["Apply"])
        expect(start, matching: NSPredicate { object, _ in (object as? XCUIElement)?.label != label },
               timeout: 10, describedAs: "to show the earlier start")

        // Undo first: reading a tile scrolls past the hero and outlasts the notice's 12 seconds.
        tap(app.buttons["Switch to right"])
        expect(app.staticTexts["Switched to right"])
        tap(app.buttons["Undo side change"])
        expect(app.buttons["Left, running"])
        XCTAssertEqual(tileCount("Feedings, "), before, "Undo takes the logged side back")

        tap(app.buttons["Switch to right"])
        expect(app.buttons["Right, running"])
        XCTAssertEqual(tileCount("Feedings, "), before + 1, "The left side is logged at the switch")
        tap(app.buttons["Finish breastfeeding"])
        expect(element(labeled: "Feeding saved"))
        tap(app.buttons["OK"])

        expect(app.buttons["Start left"])
        XCTAssertEqual(tileCount("Feedings, "), before + 2)
    }

    /// Undo on the saved sheet takes back the whole feeding, the side logged at the switch too.
    /// A restart after the switch closes the switch notice, whose Undo and chips no longer apply.
    func testUndoAfterASwitchedFeedingRemovesEverySide() {
        launch()
        let before = tileCount("Feedings, ")

        tap(app.buttons["Start left"])
        let start = expect(app.buttons.labeled("Change start time, "))
        let label = start.label
        tap(start)
        tap(app.buttons["5 min earlier"])
        tap(app.buttons["Apply"])
        expect(start, matching: NSPredicate { object, _ in (object as? XCUIElement)?.label != label },
               timeout: 10, describedAs: "to show the earlier start")

        tap(app.buttons["Switch to right"])
        expect(app.buttons["Undo side change"])
        tap(app.buttons["Not latched yet? Restart"])
        expectGone(app.buttons["Undo side change"])
        expect(app.buttons["Right, running"])

        tap(app.buttons["Finish breastfeeding"])
        expect(element(labeled: "Feeding saved"))
        tap(app.buttons["Undo feeding"])

        expect(app.buttons["Start left"])
        XCTAssertEqual(tileCount("Feedings, "), before, "both sides are gone")
    }

    /// Stopped outside the hero (sick mode's Home lists every timer with a plain Stop, as the Live
    /// Activity's Stop does), a switched breastfeeding keeps its sides until it is logged or
    /// discarded, and Discard deletes the side logged at the switch too.
    func testDiscardingASwitchedFeedingOutsideTheHeroRemovesEverySide() {
        launch()
        let before = tileCount("Feedings, ")
        switchedFeedingInSickMode()

        tap(app.buttons["Stop Feeding running"])
        tap(app.buttons["Discard timer"])
        expectGone(app.buttons["Discard timer"])
        tap(app.buttons["End sick mode"])

        expect(app.buttons["Start left"])
        XCTAssertEqual(tileCount("Feedings, "), before, "the left side logged at the switch is gone too")
    }

    /// Logged in the editor after a Stop outside the hero, a switched breastfeeding saves the side
    /// that was running, with that side's method. The side logged at the switch stays.
    func testLoggingASwitchedFeedingOutsideTheHeroKeepsTheRunningSide() {
        launch()
        let before = tileCount("Feedings, ")
        switchedFeedingInSickMode()

        tap(app.buttons["Stop Feeding running"])
        tap(app.buttons["Log feeding…"])
        let editor = expect(app.navigationBars["Convert to Feeding"])
        XCTAssertTrue(app.buttons.labeled("Right Breast").exists, "The method is the side that was running")
        tap(editor.buttons["Save"])
        expectGone(editor)
        tap(app.buttons["End sick mode"])

        expect(app.buttons["Start left"])
        XCTAssertEqual(tileCount("Feedings, "), before + 2)
    }

    /// A breastfeeding started on Home five minutes ago on the left, switched to the right, then
    /// sick mode on: its Home lists every timer with a plain Stop, as the Live Activity's Stop
    /// stops it without the hero.
    private func switchedFeedingInSickMode() {
        tap(app.buttons["Start left"])
        let start = expect(app.buttons.labeled("Change start time, "))
        let label = start.label
        tap(start)
        tap(app.buttons["5 min earlier"])
        tap(app.buttons["Apply"])
        expect(start, matching: NSPredicate { object, _ in (object as? XCUIElement)?.label != label },
               timeout: 10, describedAs: "to show the earlier start")
        tap(app.buttons["Switch to right"])
        expect(app.buttons["Right, running"])

        tap(app.buttons["Add"])
        tap(app.buttons.labeled("More…"))
        expect(app.navigationBars["Add Activity"])
        expect(app.staticTexts["MEASURE"]).swipeUp()
        tap(app.buttons.labeled("Start sick mode"))
        expect(app.buttons["End sick mode"])
    }
}
