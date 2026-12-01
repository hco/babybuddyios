import XCTest
import SwiftData
@testable import BabyBuddy

/// What the iPhone does with the watch's actions: each one becomes an ordinary queued write, a
/// repeat delivery changes nothing, and the snapshot sent back reflects it.
@MainActor
final class WatchActionApplierTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var applier: WatchActionApplier!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        container = LocalStore.makeContainer(inMemory: true)
        context = container.mainContext
        applier = WatchActionApplier(context: context)
    }

    private func entities(_ kind: EntityKind) throws -> [LocalEntity] {
        try context.fetch(FetchDescriptor<LocalEntity>()).filter { $0.kind == kind }
    }

    private func mutations() throws -> [PendingMutation] {
        try context.fetch(FetchDescriptor<PendingMutation>())
    }

    private func child(id: Int, name: String) throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "id": id, "first_name": name, "last_name": "", "birth_date": "2024-01-01", "slug": name.lowercased()])
        LocalStore.upsertFromServer(payload, kind: .child, in: context)
    }

    // MARK: Diaper

    func testChangeIsCreatedUnderTheWatchsID() throws {
        let recordID = UUID()
        let action = WatchAction(command: .logChange(recordID: recordID, childID: 1, time: t0, wet: true, solid: false))

        XCTAssertTrue(applier.apply(action))
        XCTAssertFalse(applier.apply(action), "a second delivery must not log a second change")

        let changes = try entities(.change)
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes.first?.localID, recordID)
        XCTAssertEqual(changes.first?.childID, 1)
        XCTAssertEqual(changes.first?.payloadObject["wet"] as? Bool, true)
        XCTAssertEqual(changes.first?.payloadObject["solid"] as? Bool, false)
        XCTAssertEqual(try mutations().map(\.op), [.create])
    }

    func testUndoBeforeSyncDropsTheChange() throws {
        let recordID = UUID()
        applier.apply(WatchAction(command: .logChange(recordID: recordID, childID: 1, time: t0, wet: true, solid: false)))
        XCTAssertTrue(applier.apply(WatchAction(command: .deleteRecord(recordID: recordID))))
        XCTAssertTrue(try entities(.change).isEmpty)
        XCTAssertTrue(try mutations().isEmpty)
    }

    // MARK: Breastfeeding

    func testFeedingStartedAndFinishedOnTheWatch() throws {
        let timerID = UUID(), recordID = UUID()
        applier.apply(WatchAction(command: .startTimer(timerID: timerID, childID: 1, activity: .feeding, start: t0)))

        let timer = try XCTUnwrap(LocalStore.fetch(localID: timerID, in: context))
        XCTAssertTrue(timer.isRunningTimer)
        XCTAssertEqual(timer.timerActivityRaw, EntityKind.feeding.rawValue)
        XCTAssertEqual(timer.payloadObject["name"] as? String, "Feeding")

        let feeding = WatchFeeding(childID: 1, start: t0, end: t0.addingTimeInterval(14 * 60),
                                   type: WatchFeedingType.breastMilk, method: WatchFeedingMethod.bothBreasts.rawValue,
                                   notes: "Left 8 min, Right 6 min")
        XCTAssertTrue(applier.apply(WatchAction(command: .finishTimer(timerID: timerID, recordID: recordID,
                                                                      record: .feeding(feeding)))))

        XCTAssertNil(LocalStore.fetch(localID: timerID, in: context), "the timer is logged, not left running")
        let logged = try XCTUnwrap(LocalStore.fetch(localID: recordID, in: context))
        XCTAssertEqual(logged.kind, .feeding)
        XCTAssertEqual(logged.payloadObject["method"] as? String, "both breasts")
        XCTAssertEqual(logged.payloadObject["type"] as? String, "breast milk")
        XCTAssertEqual(logged.payloadObject["notes"] as? String, "Left 8 min, Right 6 min")
        XCTAssertEqual(logged.startEndDates.end, t0.addingTimeInterval(14 * 60))
        // The timer never reached the server, so only the feeding goes out.
        XCTAssertEqual(try mutations().map(\.kind), [.feeding])
    }

    private func segment(start: Date, minutes: Int) -> WatchFeeding {
        WatchFeeding(childID: 1, start: start, end: start.addingTimeInterval(Double(minutes) * 60),
                     type: WatchFeedingType.breastMilk, method: WatchFeedingMethod.leftBreast.rawValue, notes: nil)
    }

    func testLogRecordCreatesTheFeedingOnce() throws {
        let recordID = UUID()
        let action = WatchAction(command: .logRecord(recordID: recordID, record: .feeding(segment(start: t0, minutes: 8))))
        XCTAssertTrue(applier.apply(action))
        XCTAssertFalse(applier.apply(action), "a repeat delivery changes nothing")

        let feedings = try entities(.feeding)
        XCTAssertEqual(feedings.count, 1)
        XCTAssertEqual(feedings.first?.localID, recordID)
        XCTAssertEqual(feedings.first?.payloadObject["method"] as? String, "left breast")
        XCTAssertEqual(feedings.first?.syncState, .pendingCreate)
        XCTAssertEqual(try mutations().map(\.kind), [.feeding])
    }

    func testLogRecordAlreadyOnTheServerIsStoredSynced() throws {
        let recordID = UUID()
        let action = WatchAction(command: .logRecord(recordID: recordID, record: .feeding(segment(start: t0, minutes: 8))))
        let answer = try serverPayload(["id": 61, "child": 1, "start": "2023-11-14T22:13:20Z",
                                        "end": "2023-11-14T22:21:20Z", "type": "breast milk", "method": "left breast"])
        let direct = WatchDirectResult(records: [recordID: .init(path: WatchAPI.feedings, payload: answer)], complete: true)

        XCTAssertTrue(applier.apply(action, direct: direct))
        let feeding = try XCTUnwrap(LocalStore.fetch(localID: recordID, in: context))
        XCTAssertEqual(feeding.serverID, 61)
        XCTAssertEqual(feeding.syncState, .synced)
        XCTAssertTrue(try mutations().isEmpty, "the server has it: nothing may be sent again")
    }

    func testSetRecordTimesUpdatesTheFeeding() throws {
        let recordID = UUID()
        applier.apply(WatchAction(command: .logRecord(recordID: recordID, record: .feeding(segment(start: t0, minutes: 8)))))
        let newEnd = t0.addingTimeInterval(10 * 60)

        XCTAssertTrue(applier.apply(WatchAction(command: .setRecordTimes(recordID: recordID, start: nil, end: newEnd))))

        let feeding = try XCTUnwrap(LocalStore.fetch(localID: recordID, in: context))
        XCTAssertEqual(feeding.startEndDates.end, newEnd)
        XCTAssertEqual(feeding.startEndDates.start, t0, "an absent start stays as it was")
        XCTAssertEqual(feeding.payloadObject["method"] as? String, "left breast")
        // Still unsynced, so the edit folds into the create.
        XCTAssertEqual(try mutations().map(\.op), [.create])
        XCTAssertEqual(feeding.syncState, .pendingCreate)
    }

    func testSetRecordTimesQueuesAnUpdateForASyncedFeeding() throws {
        let recordID = UUID()
        let action = WatchAction(command: .logRecord(recordID: recordID, record: .feeding(segment(start: t0, minutes: 8))))
        let answer = try serverPayload(["id": 62, "child": 1, "start": "2023-11-14T22:13:20Z",
                                        "end": "2023-11-14T22:21:20Z", "type": "breast milk", "method": "left breast"])
        applier.apply(action, direct: WatchDirectResult(
            records: [recordID: .init(path: WatchAPI.feedings, payload: answer)], complete: true))
        let newStart = t0.addingTimeInterval(-60)

        XCTAssertTrue(applier.apply(WatchAction(command: .setRecordTimes(recordID: recordID, start: newStart, end: nil))))

        let feeding = try XCTUnwrap(LocalStore.fetch(localID: recordID, in: context))
        XCTAssertEqual(feeding.startEndDates.start, newStart)
        XCTAssertEqual(feeding.startEndDates.end, t0.addingTimeInterval(8 * 60))
        XCTAssertEqual(feeding.syncState, .pendingUpdate)
        XCTAssertEqual(try mutations().map(\.op), [.update])
    }

    func testSetRecordTimesForAMissingRecordChangesNothing() throws {
        XCTAssertFalse(applier.apply(WatchAction(command: .setRecordTimes(recordID: UUID(), start: t0, end: t0))))
        XCTAssertTrue(try entities(.feeding).isEmpty)
        XCTAssertTrue(try mutations().isEmpty)
    }

    func testFinishingATimerDeletedHereButNotSyncedParksTheRecord() throws {
        let pulled = try XCTUnwrap(LocalStore.upsertFromServer(
            try JSONSerialization.data(withJSONObject: ["id": 40, "child": 1, "name": "Feeding",
                                                        "start": "2023-11-14T22:13:20Z"]),
            kind: .timer, in: context))
        LocalRepository(context: context).delete(pulled)
        let recordID = UUID()
        let feeding = WatchFeeding(childID: 1, start: t0, end: t0.addingTimeInterval(600),
                                   type: WatchFeedingType.breastMilk, method: "left breast", notes: nil)
        applier.apply(WatchAction(command: .finishTimer(timerID: pulled.localID, recordID: recordID,
                                                        record: .feeding(feeding))))
        let create = try XCTUnwrap(mutations().first { $0.localID == recordID })
        XCTAssertTrue(create.isStaleTimer)
    }

    func testWatchEntriesDontToastOrCountOnTheIPhone() throws {
        let previous = LocalRepository.didLogActivity
        defer { LocalRepository.didLogActivity = previous }
        var logged = 0
        LocalRepository.didLogActivity = { _ in logged += 1 }

        applier.apply(WatchAction(command: .logChange(recordID: UUID(), childID: 1, time: t0, wet: true, solid: false)))
        XCTAssertEqual(logged, 0)
        LocalRepository(context: context).create(kind: .change, payload: [
            "child": 1, "time": "2023-11-14T22:13:20Z", "wet": true, "solid": false])
        XCTAssertEqual(logged, 1)
    }

    func testLatchedLaterMovesTheTimersStart() throws {
        let timerID = UUID()
        applier.apply(WatchAction(command: .startTimer(timerID: timerID, childID: 1, activity: .feeding, start: t0)))
        let latched = t0.addingTimeInterval(30)
        XCTAssertTrue(applier.apply(WatchAction(command: .setTimerStart(timerID: timerID, start: latched))))
        XCTAssertEqual(LocalStore.fetch(localID: timerID, in: context)?.timestamp, latched)
    }

    func testFinishingATimerAlreadyGoneParksTheRecordAsALikelyDuplicate() throws {
        let recordID = UUID()
        let feeding = WatchFeeding(childID: 1, start: t0, end: t0.addingTimeInterval(600),
                                   type: WatchFeedingType.breastMilk, method: "left breast", notes: nil)
        XCTAssertTrue(applier.apply(WatchAction(command: .finishTimer(timerID: UUID(), recordID: recordID,
                                                                      record: .feeding(feeding)))))
        let create = try XCTUnwrap(mutations().first)
        XCTAssertEqual(create.localID, recordID)
        XCTAssertTrue(create.isStaleTimer)
    }

    func testDiscardingARunningTimerLeavesNothing() throws {
        let timerID = UUID()
        applier.apply(WatchAction(command: .startTimer(timerID: timerID, childID: 1, activity: .sleep, start: t0)))
        XCTAssertTrue(applier.apply(WatchAction(command: .discardTimer(timerID: timerID))))
        XCTAssertTrue(try entities(.timer).isEmpty)
        XCTAssertTrue(try mutations().isEmpty)
    }

    func testSleepIsLoggedWithItsStartAndEnd() throws {
        let timerID = UUID(), recordID = UUID()
        applier.apply(WatchAction(command: .startTimer(timerID: timerID, childID: 1, activity: .sleep, start: t0)))
        applier.apply(WatchAction(command: .finishTimer(timerID: timerID, recordID: recordID,
                                                        record: .sleep(childID: 1, start: t0, end: t0.addingTimeInterval(3600)))))
        let sleep = try XCTUnwrap(LocalStore.fetch(localID: recordID, in: context))
        XCTAssertEqual(sleep.kind, .sleep)
        XCTAssertEqual(sleep.startEndDates.start, t0)
    }

    // MARK: Already sent to the server by the watch

    private func serverPayload(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    func testChangeTheServerHasIsStoredSyncedAndNotQueued() throws {
        let recordID = UUID()
        let action = WatchAction(command: .logChange(recordID: recordID, childID: 1, time: t0, wet: true, solid: false))
        let answer = try serverPayload(["id": 31, "child": 1, "time": "2023-11-14T22:13:20Z", "wet": true, "solid": false])
        let direct = WatchDirectResult(records: [recordID: .init(path: WatchAPI.changes, payload: answer)], complete: true)

        XCTAssertTrue(applier.apply(action, direct: direct))
        let change = try XCTUnwrap(LocalStore.fetch(localID: recordID, in: context))
        XCTAssertEqual(change.serverID, 31)
        XCTAssertEqual(change.syncState, .synced)
        XCTAssertEqual(change.childID, 1)
        XCTAssertTrue(try mutations().isEmpty, "the server has it: nothing may be sent again")
    }

    func testAPulledCopyTakesTheWatchsID() throws {
        let pulled = try XCTUnwrap(LocalStore.upsertFromServer(
            try serverPayload(["id": 31, "child": 1, "time": "2023-11-14T22:13:20Z", "wet": true, "solid": false]),
            kind: .change, in: context))
        let recordID = UUID()
        let direct = WatchDirectResult(records: [recordID: .init(path: WatchAPI.changes, payload: pulled.payload)],
                                       complete: true)
        applier.apply(WatchAction(command: .logChange(recordID: recordID, childID: 1, time: t0, wet: true, solid: false)),
                      direct: direct)
        XCTAssertEqual(try entities(.change).map(\.localID), [recordID])
    }

    func testFeedingFinishedOnTheServerRemovesTheTimerHere() throws {
        let timerID = UUID(), recordID = UUID()
        let timerAnswer = try serverPayload(["id": 40, "child": 1, "name": "Feeding", "start": "2023-11-14T22:13:20Z"])
        applier.apply(WatchAction(command: .startTimer(timerID: timerID, childID: 1, activity: .feeding, start: t0)),
                      direct: WatchDirectResult(records: [timerID: .init(path: WatchAPI.timers, payload: timerAnswer)],
                                                complete: true))
        XCTAssertEqual(LocalStore.fetch(localID: timerID, in: context)?.timerActivityRaw, EntityKind.feeding.rawValue)

        let feeding = WatchFeeding(childID: 1, start: t0, end: t0.addingTimeInterval(600),
                                   type: WatchFeedingType.breastMilk, method: "left breast", notes: nil)
        let feedingAnswer = try serverPayload(["id": 50, "child": 1, "start": "2023-11-14T22:13:20Z",
                                               "end": "2023-11-14T22:23:20Z", "type": "breast milk", "method": "left breast"])
        applier.apply(WatchAction(command: .finishTimer(timerID: timerID, recordID: recordID, record: .feeding(feeding))),
                      direct: WatchDirectResult(records: [recordID: .init(path: WatchAPI.feedings, payload: feedingAnswer)],
                                                deleted: [timerID], complete: true))

        XCTAssertNil(LocalStore.fetch(localID: timerID, in: context))
        XCTAssertEqual(LocalStore.fetch(localID: recordID, in: context)?.serverID, 50)
        XCTAssertTrue(try mutations().isEmpty)
    }

    func testTimerStoppedOnTheServerButNotLoggedIsLoggedFromHere() throws {
        let timerID = UUID(), recordID = UUID()
        applier.apply(WatchAction(command: .startTimer(timerID: timerID, childID: 1, activity: .sleep, start: t0)))
        applier.apply(WatchAction(command: .finishTimer(timerID: timerID, recordID: recordID,
                                                        record: .sleep(childID: 1, start: t0, end: t0.addingTimeInterval(60)))),
                      direct: WatchDirectResult(deleted: [timerID], complete: false))

        XCTAssertNil(LocalStore.fetch(localID: timerID, in: context))
        let create = try XCTUnwrap(mutations().first { $0.localID == recordID })
        XCTAssertEqual(create.op, .create)
        XCTAssertFalse(create.isBlocked, "the watch stopped the timer itself; this is no duplicate")
    }

    func testAnUnpushedEditOnTheIPhoneWins() throws {
        let pulled = try XCTUnwrap(LocalStore.upsertFromServer(
            try serverPayload(["id": 40, "child": 1, "name": "Feeding", "start": "2023-11-14T22:13:20Z"]),
            kind: .timer, in: context))
        let edited = t0.addingTimeInterval(-300)
        LocalRepository(context: context).setTimerStart(pulled, to: edited)
        let answer = try serverPayload(["id": 40, "child": 1, "name": "Feeding", "start": "2023-11-14T22:13:50Z"])

        applier.apply(WatchAction(command: .setTimerStart(timerID: pulled.localID, start: t0.addingTimeInterval(30))),
                      direct: WatchDirectResult(records: [pulled.localID: .init(path: WatchAPI.timers, payload: answer)],
                                                complete: true))
        XCTAssertEqual(pulled.timestamp, edited)
        XCTAssertEqual(try mutations().map(\.op), [.update])
    }

    // MARK: Snapshot

    func testSnapshotCarriesTheLatestOfEachAndRunningTimers() throws {
        try child(id: 1, name: "Ada")
        try child(id: 2, name: "Ben")
        let first = UUID(), second = UUID(), timerID = UUID()
        applier.apply(WatchAction(command: .logChange(recordID: first, childID: 1, time: t0, wet: true, solid: false)))
        applier.apply(WatchAction(command: .logChange(recordID: second, childID: 1, time: t0.addingTimeInterval(60),
                                                      wet: false, solid: true)))
        applier.apply(WatchAction(command: .startTimer(timerID: timerID, childID: 1, activity: .feeding, start: t0)))

        let processed = [UUID()]
        let snapshot = WatchSnapshotBuilder.build(context: context, server: "https://a.example", signedIn: true,
                                                  lastServerSync: t0, selectedChildID: 1,
                                                  processed: processed, now: t0)
        XCTAssertEqual(snapshot.server, "https://a.example")
        XCTAssertEqual(snapshot.children.map(\.name), ["Ada", "Ben"])
        XCTAssertEqual(snapshot.processedActionIDs, processed)
        let ada = snapshot.children[0]
        XCTAssertEqual(ada.changes.map(\.recordID), [second, first])
        XCTAssertEqual(ada.timers.map(\.id), [timerID])
        XCTAssertEqual(ada.timers.first?.activity, .feeding)
        XCTAssertTrue(snapshot.children[1].changes.isEmpty)
    }

    func testSnapshotLeavesOutRecordsBeingDeleted() throws {
        try child(id: 1, name: "Ada")
        let payload = try JSONSerialization.data(withJSONObject: [
            "id": 7, "child": 1, "time": "2024-01-15T10:00:00Z", "wet": true, "solid": false])
        let change = try XCTUnwrap(LocalStore.upsertFromServer(payload, kind: .change, in: context))
        LocalRepository(context: context).delete(change)

        let snapshot = WatchSnapshotBuilder.build(context: context, signedIn: true, lastServerSync: nil,
                                                  selectedChildID: nil, processed: [])
        XCTAssertTrue(snapshot.children[0].changes.isEmpty)
    }

    private func feeding(id: Int, start: String, end: String, method: String, notes: String = "") throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "id": id, "child": 1, "start": start, "end": end, "type": "breast milk", "method": method,
            "notes": notes])
        LocalStore.upsertFromServer(payload, kind: .feeding, in: context)
    }

    func testSnapshotCarriesTheMinutesPerSideOfABothSidesFeeding() throws {
        try child(id: 1, name: "Ada")
        try feeding(id: 1, start: "2024-01-15T10:00:00Z", end: "2024-01-15T10:14:00Z", method: "both breasts",
                    notes: "Left 8 min, right 6 min")
        try feeding(id: 2, start: "2024-01-15T07:00:00Z", end: "2024-01-15T07:10:00Z", method: "left breast",
                    notes: "Left 10 min, right 1 min")

        let snapshot = WatchSnapshotBuilder.build(context: context, signedIn: true, lastServerSync: nil,
                                                  selectedChildID: nil, processed: [])
        let feedings = snapshot.children[0].feedings
        XCTAssertEqual(feedings.map(\.leftMinutes), [8, nil])
        XCTAssertEqual(feedings.map(\.rightMinutes), [6, nil])
    }

    func testSnapshotCarriesTheLastTwentyFeedings() throws {
        try child(id: 1, name: "Ada")
        for hour in 0..<22 {
            let start = String(format: "2024-01-15T%02d:00:00Z", hour)
            let end = String(format: "2024-01-15T%02d:10:00Z", hour)
            try feeding(id: hour + 1, start: start, end: end, method: "left breast")
        }

        let snapshot = WatchSnapshotBuilder.build(context: context, signedIn: true, lastServerSync: nil,
                                                  selectedChildID: nil, processed: [])
        let feedings = snapshot.children[0].feedings
        XCTAssertEqual(feedings.count, WatchSnapshotBuilder.feedingLimit)
        XCTAssertEqual(feedings.count, 20)
        XCTAssertEqual(feedings.first?.start, ISO8601DateFormatter().date(from: "2024-01-15T21:00:00Z"))
    }

    // MARK: Processed log

    func testProcessedLogKeepsTheNewestAndSurvivesARelaunch() throws {
        let suite = "WatchActionApplierTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let log = ProcessedLog(defaults: defaults)
        let ids = (0..<(ProcessedLog.capacity + 5)).map { _ in UUID() }
        ids.forEach(log.insert)
        XCTAssertFalse(log.contains(ids[0]))
        XCTAssertTrue(log.contains(ids.last!))
        XCTAssertEqual(log.recent.count, ProcessedLog.capacity)

        let relaunched = ProcessedLog(defaults: defaults)
        XCTAssertEqual(relaunched.recent, log.recent)
    }
}
