import XCTest
@testable import BabyBuddy

/// The queued request a watch with no snapshot sends, so a silent first install still gets one.
final class WatchSnapshotRequestTests: XCTestCase {
    func testTheRequestIsRecognised() {
        XCTAssertTrue(WatchSnapshotRequest.isRequest(WatchSnapshotRequest.userInfo))
    }

    func testAnActionIsNotARequest() {
        XCTAssertFalse(WatchSnapshotRequest.isRequest([WatchWire.action: Data(), "id": UUID().uuidString]))
    }

    func testCredentialsAreNotARequest() {
        XCTAssertFalse(WatchSnapshotRequest.isRequest([WatchWire.credentials: Data()]))
    }

    func testAWatchWithoutASnapshotQueuesOne() {
        XCTAssertTrue(WatchSnapshotRequest.shouldQueue(hasSnapshot: false, queued: []))
    }

    func testOnlyOneRequestIsQueuedAtATime() {
        XCTAssertFalse(WatchSnapshotRequest.shouldQueue(hasSnapshot: false, queued: [WatchSnapshotRequest.userInfo]))
    }

    func testQueuedActionsDoNotCountAsARequest() {
        let action: [String: Any] = [WatchWire.action: Data(), "id": UUID().uuidString]
        XCTAssertTrue(WatchSnapshotRequest.shouldQueue(hasSnapshot: false, queued: [action]))
    }

    func testAWatchWithASnapshotAsksNothing() {
        XCTAssertFalse(WatchSnapshotRequest.shouldQueue(hasSnapshot: true, queued: []))
    }
}
