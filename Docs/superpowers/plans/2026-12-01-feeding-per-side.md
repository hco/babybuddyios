# One Feeding per Breast Side Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every side segment of a breastfeeding becomes its own Baby Buddy feeding, created at the switch, from the watch and the iPhone alike.

**Architecture:** `BreastfeedingSession` (shared by both targets, `Sources/WatchBridge/WatchState.swift`) learns which segments are logged and produces the records and timer moves for each change as pure functions. The watch turns them into journal commands (two new ones), the iPhone into `LocalRepository` calls. Both reconcile their session against the running timer with one shared rule.

**Tech Stack:** Swift 6, SwiftUI, SwiftData, WatchConnectivity, XCTest/XCUITest, xcodegen.

**Spec:** `Docs/superpowers/specs/2026-11-29-feeding-per-side-design.md`

## Global Constraints

- Segment feeding payload: `type: "breast milk"`, `method: "left breast" | "right breast"`, `start`, `end`, no `notes` key written by us.
- Server overlap rule: Baby Buddy rejects `start < other.end && end > other.start` per child. Touching (`end == next.start`) is allowed. Every sequence of writes keeps segments touching or apart at each step.
- Timer start after a switch = switch time. The session's first segment start stays the feeding's start for our own screens.
- `Sources/WatchBridge` stays Foundation-only; `Sources/Shared` compiles into the widget.
- Never `xcrun simctl` by hand: run `scripts/unit-test.sh` / `scripts/ui-test.sh`. Run `mise x xcodegen@2.46.0 -- xcodegen generate` after adding a Swift file. DerivedData outside `~/Documents`.
- Commit messages: no attribution lines, no em dashes, say why.
- Existing `both breasts` feedings are never rewritten; `SideNotes` reading (watch history) stays.
- Forgotten-timer alerts stay measured from the timer's start (spec amended: the iPhone cannot see watch sessions, and "2 h on one side" is still a forgotten timer).

## Review Focus

1. Watch switches offline, then reconnects: `logRecord` before `setTimerStart` in the journal, both reach the server in order, and the next snapshot does not flatten the session. Test: Task 2 `testPendingSwitchKeepsSegments`.
2. Undo right after a switch whose `logRecord` is already on the server: the record is deleted there, the timer start goes back, no overlap. Test: Task 3 `testUndoSwitchCommandsDeleteThenMoveTimerBack`.
3. "Switched earlier" by 5 min when the previous segment is shorter than 5 min: clamp to the previous segment's start, never a negative or zero-length record. Test: Task 1 `testMoveLastSwitchClampsToPreviousSegment`.
4. Change start time after a switch to later than the first segment's end: clamp so the first record keeps at least one second. Test: Task 1 `testMoveStartAfterSwitchClampsToFirstSegmentEnd`.
5. Another device switched (timer start jumps forward): this device drops its session and does not log a second copy at Done. Test: Task 1 `testReconcileDropsSessionWhenTimerMovedForwardElsewhere`, Task 4 `testSessionDroppedWhenTimerMovedElsewhere`.

---

### Task 1: Session segments know what is logged

**Files:**
- Modify: `Sources/WatchBridge/WatchState.swift` (`BreastfeedingSession`, `WatchState.reconcile`)
- Test: `Tests/WatchStateTests.swift`

**Interfaces:**
- Produces:
  - `BreastfeedingSession.Segment.recordID: UUID?` (decoded with `decodeIfPresent`; old data → `nil`)
  - `var currentSegmentStart: Date`; `var loggedRecordIDs: [UUID]` (in order)
  - `struct SegmentRecord: Equatable { let recordID: UUID; let side: BreastSide; let start: Date; let end: Date }`
  - `mutating func closeCurrent(at date: Date, recordID: UUID) -> SegmentRecord`: logs the current segment `[currentSegmentStart, max(date, currentSegmentStart)]`, opens the other side at that date.
  - `struct UndoneSwitch: Equatable { let recordID: UUID; let timerStart: Date }`; `mutating func undoLastSwitch() -> UndoneSwitch?`: removes the current segment, un-logs the previous one, returns its record ID and start. `nil` without a logged segment.
  - `struct SwitchMove: Equatable { let recordID: UUID; let end: Date }`; `mutating func moveLastSwitch(to date: Date) -> SwitchMove?`: clamps `date` to `(previous.start + 1 s)...currentSegmentStart`; the new end of the previous record, which is also the new timer start.
  - `struct StartMove: Equatable { let timerStart: Date; let firstRecordID: UUID?; let firstRecordStart: Date? }`; `mutating func moveStart(to date: Date) -> StartMove`: without logged segments behaves as today and `timerStart == date`. With logged segments it moves only segment 0, clamped to `segments[1].start - 1 s`, returns `firstRecordID`/`firstRecordStart` and `timerStart == currentSegmentStart` (unchanged).
  - `mutating func restart(at:)`: unchanged before the first switch; after a switch it sets only the current segment's start (logged segments kept).
  - `func payload(for record: SegmentRecord) -> WatchFeeding` with `childID` parameter: `func feeding(_ record: SegmentRecord, childID: Int) -> WatchFeeding` (`type: WatchFeedingType.breastMilk`, method of the side, `notes: nil`).
  - `func reconciled(timerStart: Date) -> BreastfeedingSession?`: tolerance 1 s against `currentSegmentStart`: equal → self; later → `nil`; earlier → `moveStart` when nothing is logged, else self.
  - `WatchState.reconcile(_:with:)` uses `reconciled(timerStart:)` and drops `nil`.
  - `method(until:)`, `durations(until:)`, `side(at:)`, `switchSide(at:)` stay for display. `minutes(until:)` goes once Task 3 and Task 4 drop the notes.

- [ ] **Step 1: Write the failing tests** in `Tests/WatchStateTests.swift` (`t0` fixed date, minutes as `m`):
  - `testCloseCurrentLogsTheSegmentAndOpensTheOtherSide`: start left at t0, `closeCurrent(at: t0+8m, recordID: a)` → `SegmentRecord(a, .left, t0, t0+8m)`; `currentSide == .right`; `currentSegmentStart == t0+8m`; `loggedRecordIDs == [a]`; `start == t0`.
  - `testUndoLastSwitchRestoresThePreviousSegment`: after the above, `undoLastSwitch() == UndoneSwitch(a, t0)`; `currentSide == .left`; `loggedRecordIDs == []`; second call → `nil`.
  - `testMoveLastSwitchClampsToPreviousSegment`: left t0, close at t0+2m → `moveLastSwitch(to: t0-3m)` returns end `t0+1s`; `currentSegmentStart == t0+1s`.
  - `testMoveStartAfterSwitchClampsToFirstSegmentEnd`: close at t0+8m, `moveStart(to: t0+20m)` → `firstRecordStart == t0+8m-1s`, `timerStart == t0+8m`.
  - `testMoveStartBeforeSwitchMovesTheTimer`: `moveStart(to: t0-5m).timerStart == t0-5m`, `firstRecordID == nil`.
  - `testRestartAfterSwitchKeepsLoggedSegments`: close at t0+8m, `restart(at: t0+9m)` → `loggedRecordIDs == [a]`, `currentSegmentStart == t0+9m`, `start == t0`.
  - `testReconcileKeepsSessionWhenTimerIsAtCurrentSegment`, `testReconcileDropsSessionWhenTimerMovedForwardElsewhere` (timer at `currentSegmentStart + 60` → `nil`), `testReconcileFollowsEarlierStartOnlyWithoutLoggedSegments` (unlogged: start moves; logged: unchanged).
  - `testSessionFromBeforeSegmentsLoggedDecodes`: JSON of today's session (no `recordID`) decodes with `loggedRecordIDs == []`.
  - `testFeedingForASegmentHasTheSideAndNoNotes`: `feeding(record, childID: 2)` → method `"left breast"`, `notes == nil`.
  - Replace the existing reconcile test that expects `moveStart(to: timer.start)` after a switch.
- [ ] **Step 2: Run** `scripts/unit-test.sh -only-testing:BabyBuddyTests/WatchStateTests`: expect compile failure on the new API.
- [ ] **Step 3: Implement** the interfaces above in `Sources/WatchBridge/WatchState.swift`.
- [ ] **Step 4: Run** the same command: PASS.
- [ ] **Step 5: Commit** `Sources/WatchBridge/WatchState.swift Tests/WatchStateTests.swift`: "Let a breastfeeding session know which side segments are already logged".

### Task 2: Two new watch commands

**Files:**
- Modify: `Sources/WatchBridge/WatchBridge.swift` (`WatchAction.Command`, `WatchAPI`)
- Modify: `Sources/WatchBridge/WatchState.swift` (`WatchState.children`)
- Modify: `Watch/App/WatchServerClient.swift`
- Modify: `Sources/App/Watch/WatchActionApplier.swift`
- Test: `Tests/WatchActionApplierTests.swift`, `Tests/WatchStateTests.swift`

**Interfaces:**
- Consumes: none from Task 1 beyond types.
- Produces:
  - `case logRecord(recordID: UUID, record: WatchRecord)`; `target == nil`.
  - `case setRecordTimes(recordID: UUID, start: Date?, end: Date?)`; `target == recordID`.
  - `WatchAPI.times(start: Date?, end: Date?) -> [String: Any]` (only the given keys, ISO via `WatchAPI.iso`).
  - Direct (`WatchServerClient.deliver`): `logRecord` → `POST` of `WatchAPI.record(record)`, result `records: [recordID: …]`, complete. `setRecordTimes` → `PATCH target` with `times`, result `records: [recordID: …]`; `nil` target → `nil`.
  - Applier queue path: `logRecord` → `repo.create(kind:payload:source: .watch, localID: recordID)` unless it exists. `setRecordTimes` → merge the times into `payloadObject` and `repo.update`; missing or pending-delete record → no change.
  - `WatchState.children`: `logRecord` with a feeding appends a `FeedingSummary` (like `finishTimer`, without removing a timer); `setRecordTimes` updates that feeding's start/end.

- [ ] **Step 1: Failing tests:**
  - `WatchActionApplierTests.testLogRecordCreatesTheFeedingOnce` (apply twice → one entity, method `"left breast"`, pending create).
  - `testLogRecordAlreadyOnTheServerIsStoredSynced` (with a `WatchDirectResult` → synced, no pending mutation).
  - `testSetRecordTimesUpdatesTheFeeding` (end moves, start unchanged, pending update queued).
  - `testSetRecordTimesForAMissingRecordChangesNothing`.
  - `WatchStateTests.testPendingLogRecordShowsAsLatestFeeding` and `testPendingSwitchKeepsSegments`: journal `[startTimer t0, logRecord(a, left t0…t0+8m), setTimerStart(t0+8m)]` → child's newest feeding is `a`; timer start `t0+8m`; `WatchState.reconcile` of a session closed at t0+8m keeps both segments.
  - `testCommandsDecodeAndRoundTrip` for both cases.
- [ ] **Step 2: Run** `scripts/unit-test.sh -only-testing:BabyBuddyTests/WatchActionApplierTests -only-testing:BabyBuddyTests/WatchStateTests`: FAIL.
- [ ] **Step 3: Implement.** The exhaustive `switch` statements in `WatchState.children`, `WatchActionApplier.queue`, `WatchServerClient.deliver`, `Command.target` and `WatchActionApplier.timerActivity(of:)` must all handle the new cases.
- [ ] **Step 4: Run**: PASS. Also build the watch scheme once: `xcodebuild -project BabyBuddy.xcodeproj -scheme BabyBuddy -destination 'generic/platform=iOS Simulator' -derivedDataPath ~/Library/Developer/Xcode/DerivedData/bb-feeding-per-side build CODE_SIGNING_ALLOWED=NO` (the scheme embeds the watch app).
- [ ] **Step 5: Commit**: "Let the watch log and correct a record without a timer".

### Task 3: The watch splits at every switch

**Files:**
- Create: `Sources/WatchBridge/WatchFeedingPlan.swift` (pure command composition, testable from `Tests/`)
- Modify: `Watch/App/WatchStore.swift`, `Watch/App/FeedingViews.swift`, `Watch/Shared/WatchFormat.swift`
- Test: `Tests/WatchFeedingPlanTests.swift`

**Interfaces:**
- Consumes: Task 1 session API, Task 2 commands.
- Produces: `enum WatchFeedingPlan` with
  - `static func switchSide(_ s: inout BreastfeedingSession, childID: Int, at: Date, recordID: UUID = UUID()) -> [WatchAction.Command]` → `[.logRecord(recordID, .feeding(…)), .setTimerStart(timerID, at)]`. If `at - currentSegmentStart < 10 s` and a segment is logged, it is an undo instead (below).
  - `static func undoSwitch(_ s: inout BreastfeedingSession) -> [WatchAction.Command]` → `[.deleteRecord(id), .setTimerStart(timerID, timerStart)]`, or `[]`.
  - `static func moveStart(_ s: inout BreastfeedingSession, to: Date) -> [WatchAction.Command]` → `[.setTimerStart]` before a switch; `[.setRecordTimes(firstRecordID, start: firstRecordStart, end: nil)]` after.
  - `static func restart(_ s: inout BreastfeedingSession, at: Date) -> [WatchAction.Command]` → `[.setTimerStart(timerID, at)]`.
  - `static func discard(_ s: BreastfeedingSession) -> [WatchAction.Command]` → one `.deleteRecord` per logged ID, then `.discardTimer`.
  - `static func finish(_ s: BreastfeedingSession, childID: Int, side: BreastSide, end: Date, recordID: UUID) -> [WatchAction.Command]` → `[.finishTimer(timerID, recordID, .feeding(start: currentSegmentStart, end: max(end, currentSegmentStart), method of side, notes nil))]`.
- `WatchStore` methods keep their names and enqueue the plan's commands in order. `finishFeeding(timer:end:method:)` becomes `finishFeeding(timer:end:side:)`; without a session it logs `[timer.start, end]` on `side`. `state.lastSides` and `RememberedSide` writes are removed (Task 5 removes the type).
- `FeedingView.controls`: "Latched just now" shows only while `!session.hasSwitched` and measured from `session.start`.
- `FeedingFinishView`: `MethodPicker` offers left/right only, preselected `session?.currentSide`; end range `min(currentSegmentStart, .now)...Date.now`; the side-notes line and `WatchFormat.sideNotes` go. Confirmation text: minutes of the current segment and the side name.
- Discard alert message stays "Nothing is saved." before a switch; after a switch: "Sides already saved are deleted too." (add to `Watch/Shared/Localizable.xcstrings` with German "Bereits gespeicherte Seiten werden auch gelöscht.").

- [ ] **Step 1: Failing tests** in `Tests/WatchFeedingPlanTests.swift`: `testSwitchLogsTheSegmentThenMovesTheTimer`, `testSwitchingBackWithinTenSecondsUndoes`, `testUndoSwitchCommandsDeleteThenMoveTimerBack`, `testMoveStartAfterSwitchPatchesTheFirstRecord`, `testDiscardDeletesLoggedSegmentsBeforeTheTimer`, `testFinishLogsOnlyTheCurrentSegment` (start = last switch, method of the given side, notes nil). Assert exact command arrays.
- [ ] **Step 2: Run** `mise x xcodegen@2.46.0 -- xcodegen generate`, then `scripts/unit-test.sh -only-testing:BabyBuddyTests/WatchFeedingPlanTests`: FAIL.
- [ ] **Step 3: Implement** `WatchFeedingPlan`, then wire `WatchStore` and the views.
- [ ] **Step 4: Run** the tests: PASS; build the `BabyBuddy` scheme as in Task 2.
- [ ] **Step 5: Commit**: "Log each side as its own feeding when switching on the watch".

### Task 4: The iPhone splits at every switch

**Files:**
- Modify: `Sources/Features/Dashboard/HomeLog.swift`, `Sources/Features/Dashboard/DashboardView.swift` (`startBreastfeeding`, `finishBreastfeeding`, `restartBreastfeeding`, `moveBreastfeedingStart`, `breastfeedingTimer`, hero `onChange`), `Sources/Features/Dashboard/BreastfeedingViews.swift` (`BreastfeedingHero.tap`, notice actions, `FeedingSavedSheet`)
- Test: `Tests/HomeLogTests.swift`, `UITests/DashboardTests.swift`

**Interfaces:**
- Consumes: Task 1.
- Produces:
  - `HomeLog.segmentPayload(_ record: BreastfeedingSession.SegmentRecord, childID: Int) -> [String: Any]` (Global Constraints payload).
  - `HomeLog.feedingPayload(childID:session:end:keeping:)` logs only `[currentSegmentStart, end]` with `method` of `currentSide` and removes any `notes` it would have written; `sideNotes`, `session(start:end:sides:first:switchAt:)` and `Sides` go.
  - Hero callbacks replace `onChange(BreastfeedingSession)` with intent callbacks: `onCorrectSide(BreastSide)` (early fix, unchanged behaviour), `onSwitch(Date)`, `onUndoSwitch()`, `onMoveSwitch(Date)`. `DashboardView` implements them with `LocalRepository`: switch = `create(kind: .feeding, payload: segmentPayload, localID: record.recordID)` then `setTimerStart`; undo = `delete(record)` then `setTimerStart`; move = `update(previous, payload with new end)` then `setTimerStart`; each followed by `sync.sync()` and `liveActivity.reconcile()` as today.
  - `moveBreastfeedingStart` after a switch updates the first record's `start` and leaves the timer.
  - `breastfeedingTimer` applies `session.reconciled(timerStart: timer.timestamp)` and stores the result (`nil` removes the session, and the plain timer card shows).
  - `FeedingSavedSheet`: `SavedFeeding` gains `recordIDs: [UUID]` (all segments, last one included). Undo deletes them all. `sidesEditor`, `fixing`, `apply()` and the "Fix sides" entry go; totals and "Next time" stay.

- [ ] **Step 1: Failing unit tests** in `Tests/HomeLogTests.swift`: `testSegmentIsLoggedAsItsBreastWithoutNotes`, `testFinishLogsTheCurrentSegmentOnly` (switch at 8 min, end 14 min → start = t0+8m, method `"right breast"`, no `notes` key), `testSessionDroppedWhenTimerMovedElsewhere` (`BreastfeedingSessions` + `reconciled`). Delete `testBothSidesAreLoggedAsBothBreastsWithMinutesInTheNotes` and `testSidesFixedAfterwards`.
- [ ] **Step 2: Failing UI test** in `UITests/DashboardTests.swift`, `testBreastfeedingSwitchLogsTheFirstSide`: Start left; move the start 5 min earlier (as in `testBreastfeedingStartCanBeMovedEarlier`, so the tap is a switch, not a correction); tap `"Switch to right"`; expect `"Switched to right"`; `tileCount("Feedings, ") == before + 1`; tap `"Undo side change"`; tile back to `before`; switch again; Finish; tile `before + 2`. Update `testBreastfeedingStartsOnASideAndDoneSavesIt` only if its labels changed.
- [ ] **Step 3: Run** `scripts/unit-test.sh -only-testing:BabyBuddyTests/HomeLogTests` and `scripts/ui-test.sh -only-testing:BabyBuddyUITests/DashboardTests`: FAIL.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run** both: PASS.
- [ ] **Step 6: Commit**: "Log each side as its own feeding when switching on the iPhone".

### Task 5: The last side comes from the last feeding only

**Files:**
- Modify: `Sources/WatchBridge/WatchState.swift` (`RememberedSide`, `lastSide`, `lastSideDuration`), `Watch/Shared/WatchPersistedState.swift` (`lastSides`), `Watch/App/WatchStore.swift`, `Watch/Complications/BabyBuddyComplications.swift`, `Sources/Features/Dashboard/HomeLog.swift` (`lastSide`, `nextSide`, `BreastfeedingSessions.lastSides`, `remember`), `Sources/Features/Dashboard/DashboardView.swift`
- Test: `Tests/WatchStateTests.swift`, `Tests/HomeLogTests.swift`

**Interfaces:**
- Produces: `WatchState.lastSide(of: FeedingSummary?) -> BreastSide?`, `WatchState.lastSideDuration(of: FeedingSummary?) -> TimeInterval?` (one-sided → `end - start`, else `nil`), `HomeLog.lastSide(method: String?) -> BreastSide?`, `HomeLog.nextSide(method: String?) -> BreastSide?`. `RememberedSide` and both `lastSides` stores are deleted; `WatchPersistedState` keeps decoding old files (ignore the key).

- [ ] **Step 1: Update tests**: PR #4's remembered-duration tests become `testLastSideDurationIsTheLastFeedingsLength` and `testBothBreastsHasNoLastSide`; `testNextSideIsTheOtherOne` loses its remembered cases; add `testPersistedStateWithLastSidesStillDecodes`.
- [ ] **Step 2: Run** `scripts/unit-test.sh -only-testing:BabyBuddyTests/WatchStateTests -only-testing:BabyBuddyTests/HomeLogTests`: FAIL (signatures).
- [ ] **Step 3: Implement**; build the `BabyBuddy` scheme (complications compile there).
- [ ] **Step 4: Run**: PASS.
- [ ] **Step 5: Commit**: "Read the last side from the last feeding, now that each side is one".

### Task 6: The forecast treats touching feedings as one meal

**Files:**
- Modify: `Sources/Shared/Forecast/ActivityForecast.swift`
- Test: `Tests/ActivityForecastTests.swift`

**Interfaces:**
- Produces: `static func mergingTouching(_ feeds: [ForecastRecord]) -> [ForecastRecord]` on `ActivityForecast`: input sorted by start; a record whose `start` equals the previous one's `end` (within 1 s) extends that record's `end`; `conflicted` ORs. `snapshot` applies it to `feeds` after `unique`.

- [ ] **Step 1: Failing tests**: `testTouchingFeedingsMergeIntoOne` (three records t0–8m, 8m–14m, then 3 h later → two records, first ends at 14m); `testFeedingEstimateSurvivesSideSwitches`: the fixture days used by the existing regular-feeding test, with every meal split in two touching records → same `.ready` estimate as unsplit.
- [ ] **Step 2: Run** `scripts/unit-test.sh -only-testing:BabyBuddyTests/ActivityForecastTests`: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run**: PASS.
- [ ] **Step 5: Commit**: "Keep the feeding forecast when meals are logged side by side".

### Task 7: Spec touch-up, full run, PR

- [ ] **Step 1:** Amend the spec's alert paragraph to the Global Constraints decision; check `docs/status.json` (`docs/agents/project-status.md`) and update it only if this moves the phase or next step.
- [ ] **Step 2:** `scripts/unit-test.sh` (all): PASS; `scripts/ui-test.sh -only-testing:BabyBuddyUITests/DashboardTests`: PASS.
- [ ] **Step 3:** Commit, push `feat/feeding-per-side`, open the PR: on-device checklist first (watch: switch, switch back within 10 s, Latched just now before/after a switch, discard after a switch, finish; iPhone: switch, Undo, Switched earlier 3 min, Done, Undo on the saved sheet; Home Assistant: last feeding's `method` and duration), then summary, then `## What to test` in the owner's voice. No milestones exist on this fork: skip the milestone. No attribution line.
