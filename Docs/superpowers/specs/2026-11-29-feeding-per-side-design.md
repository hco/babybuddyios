# One feeding per breast side

## Why

After a breastfeeding, anyone reading the server should see which side came last and how long it
lasted, without parsing free text. The owner wants to use it in Home Assistant: the Baby Buddy
integration (`jcgoette/baby_buddy_homeassistant`) fetches each child's latest feeding
(`?limit=1`) and exposes its whole JSON as sensor attributes. With one feeding per side, `method`
is the last side and `end - start` its length.

Today a feeding that switched sides is one record with `method: both breasts` and
"Left 8 min, right 6 min" in `notes`. The last side lives only on the device that ended the
feeding (`RememberedSide` on the watch, `BreastfeedingSessions.lastSides` on the iPhone) and is
never shared.

## Goals

- Every side segment of a breastfeeding becomes its own Baby Buddy feeding: `type: breast milk`,
  `method: left breast | right breast`, `start`/`end` of that segment, no side notes.
- A segment is created **at the switch**, not when the feeding ends, so completed segments reach
  the server while the baby is still feeding.
- Works the same from the watch and from the iPhone, offline included.
- The last side, and its length, come from the latest feeding everywhere: watch, iPhone, the
  other parent's device, Home Assistant.

## Non-goals

- Showing the side currently in progress on the server. The running timer carries no side.
  Putting it in the timer's `name` would break `TimerActivity(timerName:)`, which matches the
  name exactly, on other devices and older app versions. Separate topic.
- Merging contiguous segments into one meal in our app's Timeline, Trends or watch history.
  The owner accepts separate entries for now. The forecast is the exception (see Forecast).
- Rewriting existing `both breasts` feedings.

## Anti-goals

- Overlapping feedings. Baby Buddy rejects a feeding that intersects another of the same child
  (`validate_unique_period`: `start < other.end && end > other.start`). Touching segments
  (`end == next.start`) are allowed. Every edit must keep segments touching or apart, never
  overlapping, at every intermediate step the server sees.
- A segment logged twice, or a stop on another device logging a span already logged.

## Constraints

- Builds on PR #4 (`lastSideDuration`) and PR #5 (watch feeding history, `SideNotes`). Both merge
  first; this branch is rebased onto `main` afterwards.
- `Sources/WatchBridge` stays Foundation-only. Watch action IDs and record IDs are minted on the
  watch; applying an action twice changes nothing (existing `WatchActionApplier` contract).
- The watch sends straight to the server when it can, else through the iPhone, oldest first,
  stopping at the first failure (`WatchConnector.sendToServer`). New commands follow that path.
- Baby Buddy's timer model has no side. Feeding has `method`, `start`, `end`, `notes`, `tags`.

## Approaches

1. **Split when the feeding ends.** The session stays local until Done, then one feeding per
   segment. Simplest, all corrections keep working unchanged. Server sees nothing until Done.
2. **Split at every switch** (chosen by the owner). The finished segment is posted at the switch
   and the server timer restarts at the switch time. Completed segments are on the server during
   the feeding and survive a lost watch. Corrections after a switch must edit records that may
   already be on the server.
3. Side in tags or structured notes on one feeding: rejected, because Home Assistant could not
   read the last side's length without parsing.

## Design

### Model

`BreastfeedingSession.Segment` gains `recordID: UUID?`: the ID of the feeding logged for it, set
when the segment is closed by a switch. The current (last) segment has none until Done.
Old persisted sessions decode with `recordID == nil` (`decodeIfPresent`).

Pure functions on `BreastfeedingSession` (unit-tested, used by both devices):

- `closeCurrent(at:recordID:) -> (feeding record, session)`: ends the current segment at `at`,
  stamps its `recordID`, opens a segment on the other side starting at `at`.
- `undoLastSwitch() -> (deletedRecordID, restoredTimerStart, session)`.
- `moveLastSwitch(to:)`: the "switched earlier" chips. Returns the new end for the previous
  segment's record and the new timer start.
- The feeding payload for a segment: child, start, end, `type: breast milk`, `method` of its side.

### At a switch (both devices)

1. Create a feeding for the closed segment, under the segment's new `recordID`.
2. Set the running timer's start to the switch time.
3. Persist the session with the new segment.

Ordering on the server: the feeding is created before the timer is moved; the timer is not a
feeding, so no overlap check applies between them.

A stop on a device without the session (another phone, older app, web) now logs the current
segment from the timer's start, i.e. from the last switch: exactly the unlogged part.

### Corrections

| Action | Before the first switch | After a switch |
|---|---|---|
| Wrong side right after start (iPhone `correctionWindow`, 60 s; watch: a switch within 10 s of the start) | unchanged | n/a |
| Undo a switch (iPhone notice, 12 s) | n/a | delete the last logged segment, timer start back to that segment's start, session back |
| "Switched earlier? 1/3/5 min" (iPhone) | n/a | PATCH the previous segment's `end` earlier, then move the timer start to match. Shortening first never overlaps. |
| "Latched just now" / restart | unchanged | only the current segment: timer start to now. Logged segments stay. On the watch, offer it only before the first switch: its `restartWindow` is measured from `timer.start`, which now moves at every switch. |
| Change start time | unchanged | moves the first segment's start: PATCH the first logged record's `start`. Clamp so it never passes that segment's end. |
| Discard | unchanged | delete the timer and every record the session logged |
| Done | one feeding for the only segment (`method` = its side) | one feeding for the current segment |

Watch, quick double switch: switching back within 10 s of a switch undoes that switch (same as
the iPhone Undo) instead of logging a segment of a few seconds. Builder's call whether the
iPhone gets the same rule; the iPhone already has an explicit Undo.

Watch, wrong side at the start: before any switch, a switch within 10 s of the session start
corrects the side instead (the watch's counterpart of the iPhone's "Wrong side right after
start"). Nothing is logged, the timer stays at the start, and the session becomes one segment on
the other side from the start.

### Finishing

- iPhone `finishBreastfeeding`: converts the timer into the feeding for the current segment.
  `FeedingSavedSheet`: "Undo" deletes every segment of this feeding. The side-fixing editor
  (`sidesEditor`, `HomeLog.session(start:end:sides:first:switchAt:)`) is removed; single records
  are corrected from the Timeline. The per-side totals and "Next time: …" stay.
- Watch `FeedingFinishView`: the method picker offers left/right only, preselected with the
  current side (both breasts is meaningless for one segment). When no session exists (timer
  started elsewhere, side never set) it offers left/right too. The end-time range starts at the
  current segment's start, not the feeding's.
- `notes` are no longer written for breastfeedings. `WatchFormat.sideNotes` and
  `HomeLog.sideNotes` go; `SideNotes` parsing from PR #5 stays, for old `both breasts` records in
  the watch history.

### Last side

The latest feeding's `method` names it; its length is `end - start`.
`RememberedSide` (watch `state.lastSides`, iPhone `BreastfeedingSessions.lastSides`) is no
longer written, and `lastSide` / `lastSideDuration` (PR #4) read only the feeding. Old
`both breasts` feedings show no last side, as they do today on any device that did not log them.

### Two devices, one timer (decided by the owner)

The running timer's start is the shared boundary: everything before it is logged. A session is
device-local. Each device reconciles its session against the timer it sees (watch:
`WatchState.reconcile`; iPhone: a new reconcile step where `BreastfeedingSessions` meets the
timer, e.g. when Home renders or a sync lands).

- The device's own pending `setTimerStart` is not a foreign move: compare against the current
  segment's start, not the session's start. Today's watch reconcile (`session.moveStart(to:
  timer.start)` when `session.start` differs) would flatten the segments and must change.
- **Timer start moved forward past the current segment's start** (another device switched or
  restarted): drop this device's session. The watch asks "Which side?" again; the iPhone shows
  the plain timer card with Stop.
- **Timer start moved backward:** follow it (`moveStart`) only while the session has no logged
  segment. Otherwise ignore it, so nothing this device logs overlaps.
- Not covered, accepted by the owner: both devices switching while offline from each other can
  still produce an overlapping segment. The server rejects it and it waits in Pending Changes.
  A single owner per timer was considered and rejected as too much rework.

### Forecast

`ActivityForecast` (`Sources/Shared/Forecast/ActivityForecast.swift`) uses start-to-start
intervals between feedings. Segments would add intervals of a few minutes and mark the data
irregular (MAD/median > 0.35), hiding the feeding estimate. Merge touching breast-milk feedings
(`end == next.start`, same child) into one before the forecast reads them. Only the forecast;
Timeline and Trends keep separate entries. `Sources/Shared` compiles into the widget, so the
helper stays app-agnostic.

### Watch wire format

New `WatchAction.Command` cases (Codable, in `Sources/WatchBridge/WatchBridge.swift`):

- `logRecord(recordID: UUID, record: WatchRecord)`: create a record, no timer involved.
  Direct: `POST /feedings/`. iPhone: `LocalRepository.create(..., source: .watch, localID:)`,
  skipped when the record exists.
- `setRecordTimes(recordID: UUID, start: Date?, end: Date?)`: PATCH a record the watch logged.
  `target` is the record. iPhone: `LocalRepository.update` on the local record.

A switch on the watch enqueues `logRecord` then `setTimerStart`. Undo enqueues `deleteRecord`
then `setTimerStart`. Discard enqueues `deleteRecord` for each logged segment, then
`discardTimer`. Existing commands are unchanged.

`setRecordTimes` and `deleteRecord` on a segment need its server ID. `serverRef(for:)` already
resolves IDs from direct results and snapshots; the builder confirms it covers records created by
`logRecord` before the next snapshot arrives.

Compatibility: the watch app ships inside the iOS app, so both update together. An iPhone on an
older build fails to decode the new cases; the watch keeps them in its journal until an updated
iPhone or the server takes them.

### Side effects the owner accepted

- The running timer elsewhere (other devices, Live Activity, Home Assistant's timer sensor)
  counts from the last switch, not from the feeding's start. Our breastfeeding screens still
  show the total from the session.
- Baby Buddy's web dashboard and statistics count every segment as a feeding.

Decided: feeding alerts stay measured from the timer start, which moves to the last switch. With
the 2 h default (`ForgottenTimerPolicy.defaultThreshold`) a forgotten feeding alerts later than before by the
time between the feeding's start and its last switch, and the alert copy ("timer has been running for…") stays true of the timer.

## Tests

- Unit: segment closing, undo, moving the last switch, start moves and clamping, payloads, old
  session decoding, never-overlapping intermediate states.
- Unit: reconcile against a timer moved by this device, moved forward elsewhere, moved backward
  with and without logged segments.
- Unit: forecast merges touching feedings and keeps the estimate for a day with switches.
- Unit: `WatchActionApplier` for `logRecord` and `setRecordTimes`, direct and queued, applied
  twice; `WatchServerClient` request shapes.
- UI (`UITests/`, iPhone): start left, switch, Timeline shows a left feeding; Undo the switch
  removes it; Done shows two feedings with the right methods; Discard after a switch leaves none.
  New test classes go into a `ui` and a `duo` shard in `pr.yml`.
- Watch: no CI lane runs it; the PR's manual checklist covers switching, undo by switching back,
  discard and finishing on a watch.

## Left to the builder

- Exact names and where the pure functions live (`BreastfeedingSession` in `WatchState.swift`
  is shared by both targets already).
- Whether the iPhone also undoes a switch reverted within 10 s.
- How the iPhone hero and the watch screen show per-side totals (unchanged look intended).
