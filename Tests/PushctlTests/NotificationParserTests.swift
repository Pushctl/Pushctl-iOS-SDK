import XCTest
@testable import Pushctl

final class NotificationParserTests: XCTestCase {
    func testParsesBackendEnvelopeAndPreservesCustomData() throws {
        let notification = try XCTUnwrap(PushctlNotificationParser.parse([
            "_push": ["notification_id": "notification-1", "delivery_id": "01K2DELIVERY"],
            "aps": ["alert": ["title": "Hello", "body": "World"]],
            "action_url": "myapp://inbox",
            "account_id": "42",
        ]))

        XCTAssertEqual(notification.notificationId, "notification-1")
        XCTAssertEqual(notification.deliveryId, "01K2DELIVERY")
        XCTAssertEqual(notification.title, "Hello")
        XCTAssertEqual(notification.data["account_id"], "42")
        XCTAssertNil(notification.data["_push"])
    }

    func testIgnoresPushesWithoutDeliveryMetadata() {
        XCTAssertNil(PushctlNotificationParser.parse(["title": "Not Pushctl"]))
    }
}
