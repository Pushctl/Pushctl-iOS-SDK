#if os(iOS)
import UIKit
@preconcurrency import UserNotifications
import XCTest
@testable import Pushctl

final class NotificationDeliveryTests: XCTestCase {
    @MainActor
    func testNotificationSettingsOpenIsBufferedWithAndWithoutTrackedNotification() throws {
        let sdk = Pushctl()
        let notification = try XCTUnwrap(PushctlNotificationParser.parse([
            "_push": ["notification_id": "notification-1", "delivery_id": "delivery-1"],
        ]))
        sdk.didOpenNotificationSettings(nil)
        sdk.didOpenNotificationSettings(notification)

        var observed: [PushctlNotification?] = []
        sdk.notificationSettingsOpened = { observed.append($0) }
        sdk.notificationSettingsOpened = { observed.append($0) }
        sdk.didOpenNotificationSettings(nil)

        XCTAssertEqual(observed, [nil, notification, nil])
    }

    @MainActor
    func testBackgroundDelegateDeliversSilentAndMixedNotifications() async {
        let sdk = Pushctl.shared
        defer {
            sdk.notificationBackgroundReceived = nil
            sdk.backgroundNotificationHandler = nil
            sdk.remoteNotificationObserver = nil
        }

        var observed: [PushctlNotification] = []
        var handled: [PushctlNotification] = []
        var firebaseMessageId: String?
        sdk.notificationBackgroundReceived = { observed.append($0) }
        sdk.backgroundNotificationHandler = {
            handled.append($0)
            return .newData
        }
        sdk.remoteNotificationObserver = { userInfo, phase in
            if case .background = phase, let messageId = userInfo["gcm.message_id"] as? String {
                firebaseMessageId = messageId
            }
        }

        let metadata = ["notification_id": "notification-1", "delivery_id": "delivery-1"]
        let alert = await sdk.handleRemoteNotification(["_push": metadata, "aps": ["alert": "Alert"]])
        let silent = await sdk.handleRemoteNotification(["_push": metadata, "aps": ["content-available": 1]])
        let mixed = await sdk.handleRemoteNotification([
            "_push": metadata,
            "aps": ["alert": "Mixed alert", "content-available": 1],
        ])
        let outsidePushctl = await sdk.handleRemoteNotification([
            "gcm.message_id": "firebase-background",
            "aps": ["content-available": 1],
        ])

        XCTAssertEqual(alert, .noData)
        XCTAssertEqual(silent, .newData)
        XCTAssertEqual(mixed, .newData)
        XCTAssertEqual(outsidePushctl, .noData)
        XCTAssertEqual(firebaseMessageId, "firebase-background")
        XCTAssertEqual(observed.map(\.isBackground), [true, false])
        XCTAssertEqual(observed, handled)
    }

    func testServiceExtensionKeepsTheExplicitCategoryWhenButtonsArePresent() {
        let service = ExampleNotificationService()
        let content = UNMutableNotificationContent()
        content.title = "Order ready"
        content.categoryIdentifier = "REGISTERED_ORDERS"
        content.userInfo = [
            "_push": ["notification_id": "notification-1", "delivery_id": "delivery-1"],
            "_push_options": ["buttons": [["id": "reply", "text": "Reply"]]],
        ]
        let request = UNNotificationRequest(identifier: "order-1", content: content, trigger: nil)
        let completion = expectation(description: "Content is returned exactly once")
        completion.assertForOverFulfill = true

        service.didReceive(request) { result in
            XCTAssertEqual(result.categoryIdentifier, "REGISTERED_ORDERS")
            XCTAssertEqual(result.title, "Order ready")
            XCTAssertEqual(result.subtitle, "Customized by the app extension")
            completion.fulfill()
        }
        service.serviceExtensionTimeWillExpire()

        wait(for: [completion], timeout: 1)
    }

    func testExtensionTimeLimitReturnsTheAlertExactlyOnce() async {
        let service = PushctlNotificationServiceExtension()
        let content = UNMutableNotificationContent()
        content.title = "Keep the alert"
        content.userInfo = [
            "_push": ["notification_id": "notification-1", "delivery_id": "delivery-1"],
            "_push_options": ["attachments": [["url": "http://127.0.0.1:9/unavailable.png"]]],
        ]
        let request = UNNotificationRequest(identifier: "fallback-1", content: content, trigger: nil)
        let completion = expectation(description: "The best available alert is returned once")
        completion.assertForOverFulfill = true

        service.didReceive(request) { result in
            XCTAssertEqual(result.title, "Keep the alert")
            XCTAssertTrue(result.attachments.isEmpty)
            completion.fulfill()
        }
        service.serviceExtensionTimeWillExpire()
        service.serviceExtensionTimeWillExpire()

        await fulfillment(of: [completion], timeout: 1)
    }

    func testServiceExtensionReturnsContentOnMainQueueFromAWorker() async {
        let completion = expectation(description: "Content is returned on the main queue")

        DispatchQueue.global().async {
            let service = PushctlNotificationServiceExtension()
            let content = UNMutableNotificationContent()
            content.title = "Order ready"
            content.userInfo = ["_push": ["notification_id": "notification-1", "delivery_id": "delivery-1"]]
            let request = UNNotificationRequest(identifier: "worker-1", content: content, trigger: nil)

            service.didReceive(request) { result in
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertEqual(result.title, "Order ready")
                completion.fulfill()
            }
        }

        await fulfillment(of: [completion], timeout: 1)
    }
}

private final class ExampleNotificationService: PushctlNotificationServiceExtension {
    override func customizeNotification(_ content: UNMutableNotificationContent, notification: PushctlNotification) {
        content.subtitle = "Customized by the app extension"
    }
}
#endif
