import XCTest
@testable import Pushctl
#if os(iOS)
@preconcurrency import UserNotifications
#endif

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

    func testParsesAppleFieldsAndCustomPayloadWithoutLeakingSDKKeys() throws {
        let notification = try XCTUnwrap(PushctlNotificationParser.parse([
            "_push": ["notification_id": "notification-1", "delivery_id": "delivery-1"],
            "aps": [
                "alert": ["title": "Ready", "subtitle": "Front desk", "body": "Your order is ready"],
                "badge": 0,
                "content-available": 1,
                "thread-id": "order-3",
                "category": "ORDERS",
                "target-content-id": "scene",
                "interruption-level": "time-sensitive",
                "relevance-score": 0.7,
            ],
            "_push_options": [
                "buttons": [[
                    "id": "reply", "text": "Reply", "behavior": "background",
                    "input": ["placeholder": "Type a reply", "button_text": "Send"],
                ]],
                "attachments": [[
                    "id": "photo", "url": "https://example.com/order.jpg", "thumbnail_hidden": false,
                    "thumbnail_clipping_rect": ["x": 0.25, "y": 0.25, "width": 0.5, "height": 0.5],
                ]],
            ],
            "unread": 3,
            "with_tracking": false,
            "tracking": ["url": NSNull()],
        ]))

        XCTAssertEqual(notification.subtitle, "Front desk")
        XCTAssertEqual(notification.badge, 0)
        XCTAssertEqual(notification.threadIdentifier, "order-3")
        XCTAssertEqual(notification.categoryIdentifier, "ORDERS")
        XCTAssertEqual(notification.targetContentIdentifier, "scene")
        XCTAssertEqual(notification.interruptionLevel, .timeSensitive)
        XCTAssertEqual(notification.relevanceScore, 0.7)
        XCTAssertFalse(notification.isBackground)
        XCTAssertTrue(notification.allowsBackgroundDelivery)
        XCTAssertEqual(notification.buttons.first?.input?.buttonText, "Send")
        XCTAssertEqual(notification.buttons.first?.behavior, .background)
        XCTAssertEqual(notification.attachments.first?.id, "photo")
        XCTAssertEqual(notification.attachments.first?.thumbnailHidden, false)
        XCTAssertEqual(notification.attachments.first?.thumbnailClippingRect?.width, 0.5)
        XCTAssertEqual(notification.apns["badge"], .integer(0))
        XCTAssertEqual(notification.data["unread"], "3")
        XCTAssertEqual(notification.customData["with_tracking"], .bool(false))
        XCTAssertEqual(notification.customData["tracking"], .object(["url": .null]))
        XCTAssertNil(notification.data["_push_options"])
    }

    func testUsesNativeFirebaseImageAndPreservesTypedApplePayload() throws {
        let payload: [AnyHashable: Any] = [
            "_push": ["notification_id": "notification-1", "delivery_id": "delivery-1"],
            "gcm.message_id": "firebase-message",
            "image_url": "https://example.com/default.png",
            "fcm_options": ["image": "https://example.com/override.png", "analytics_label": "receipt"],
            "aps": [
                "alert": ["title-loc-key": "ORDER_READY", "title-loc-args": ["123"]],
                "mutable-content": 1,
                "sound": ["critical": 1, "name": "urgent.caf", "volume": 0.5],
            ],
            "order": ["id": Int64(9_007_199_254_740_993), "ready": true, "tags": ["pickup", "complete"]],
        ]
        let notification = try XCTUnwrap(PushctlNotificationParser.parse(payload))

        XCTAssertEqual(notification.imageURL?.absoluteString, "https://example.com/override.png")
        XCTAssertEqual(notification.apns["alert"], .object(["title-loc-key": .string("ORDER_READY"), "title-loc-args": .array([.string("123")])]))
        XCTAssertEqual(notification.apns["sound"], .object(["critical": .integer(1), "name": .string("urgent.caf"), "volume": .number(0.5)]))
        XCTAssertEqual(notification.customData["gcm.message_id"], .string("firebase-message"))
        XCTAssertEqual(notification.customData["fcm_options"], .object([
            "image": .string("https://example.com/override.png"), "analytics_label": .string("receipt"),
        ]))
        XCTAssertEqual(notification.customData["order"], .object([
            "id": .integer(9_007_199_254_740_993), "ready": .bool(true), "tags": .array([.string("pickup"), .string("complete")]),
        ]))
    }

    func testRejectsInvalidFirebaseImagesAndPreservesLegacyImage() throws {
        let payload: [AnyHashable: Any] = [
            "_push": ["notification_id": "notification-1", "delivery_id": "delivery-1"],
            "image_url": "https://example.com/default.png",
        ]
        let invalidOptions: [Any] = ["", ["image": 42], ["image": "file:///image.png"], ["image": "https://user:secret@example.com/image.png"]]

        for options in invalidOptions {
            var fixture = payload
            fixture["fcm_options"] = options
            let notification = try XCTUnwrap(PushctlNotificationParser.parse(fixture))
            XCTAssertEqual(notification.imageURL?.absoluteString, "https://example.com/default.png")
        }
    }

    func testRecognizesAPNsStringAlertAndSilentUpdates() throws {
        let metadata = ["notification_id": "notification-1", "delivery_id": "delivery-1"]
        let alert = try XCTUnwrap(PushctlNotificationParser.parse(["_push": metadata, "aps": ["alert": "Body text"]]))
        XCTAssertEqual(alert.body, "Body text")
        XCTAssertFalse(alert.allowsBackgroundDelivery)

        let silent = try XCTUnwrap(PushctlNotificationParser.parse(["_push": metadata, "aps": ["content-available": 1]]))
        XCTAssertTrue(silent.isBackground)
        XCTAssertTrue(silent.allowsBackgroundDelivery)
    }

    func testActionEventsUseDistinctIdsAndReportOnlyActionIdentifier() throws {
        let notification = try XCTUnwrap(PushctlNotificationParser.parse([
            "_push": ["notification_id": "notification-1", "delivery_id": "delivery-1"],
        ]))
        let store = PushctlStore(appGroupIdentifier: "com.pushctl.tests.\(UUID().uuidString)")
        let firstTap = PushctlEventFactory.make(type: .actioned, notification: notification, store: store, actionId: "reply")
        let secondTap = PushctlEventFactory.make(type: .actioned, notification: notification, store: store, actionId: "reply")
        XCTAssertNotEqual(firstTap["event_id"] as? String, secondTap["event_id"] as? String)
        XCTAssertEqual(firstTap["type"] as? String, "actioned")
        XCTAssertEqual((firstTap["metadata"] as? [String: String])?["action_id"], "reply")
        XCTAssertNil((firstTap["metadata"] as? [String: String])?["input_text"])
    }

    func testRegisteredActionURLsSurviveRestartAndRespectReplacements() throws {
        let suite = "com.pushctl.tests.\(UUID().uuidString)"
        let otherSuite = "com.pushctl.tests.\(UUID().uuidString)"
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            UserDefaults(suiteName: otherSuite)?.removePersistentDomain(forName: otherSuite)
        }
        let firstStore = PushctlStore(appGroupIdentifier: suite)
        let open = try XCTUnwrap(URL(string: "myapp://order"))
        let reply = try XCTUnwrap(URL(string: "myapp://reply"))
        firstStore.saveNotificationActionURLs(["open": open, "reply": reply], category: "ORDERS")
        firstStore.saveNotificationActionURLs(["open": reply], category: "MESSAGES")

        let reopenedStore = PushctlStore(appGroupIdentifier: suite)
        XCTAssertEqual(reopenedStore.notificationActionURL(category: "ORDERS", actionId: "open"), open)
        XCTAssertEqual(reopenedStore.notificationActionURL(category: "ORDERS", actionId: "reply"), reply)
        XCTAssertNil(PushctlStore(appGroupIdentifier: otherSuite).notificationActionURL(category: "ORDERS", actionId: "open"))

        reopenedStore.saveNotificationActionURLs(["open": reply], category: "ORDERS")
        XCTAssertEqual(firstStore.notificationActionURL(category: "ORDERS", actionId: "open"), reply)
        XCTAssertNil(firstStore.notificationActionURL(category: "ORDERS", actionId: "reply"))

        reopenedStore.saveNotificationActionURLs([:], category: "ORDERS")
        XCTAssertNil(firstStore.notificationActionURL(category: "ORDERS", actionId: "open"))
        XCTAssertEqual(firstStore.notificationActionURL(category: "MESSAGES", actionId: "open"), reply)
    }

    @MainActor
    func testRetainsOpenAndActionEventsUntilListenerRegistration() async throws {
        let notification = try XCTUnwrap(PushctlNotificationParser.parse([
            "_push": ["notification_id": "notification-1", "delivery_id": "delivery-1"],
            "aps": ["category": "ORDERS"],
        ]))
        let sdk = Pushctl.shared
        defer {
            sdk.notificationOpened = nil
            sdk.notificationAction = nil
            sdk.rememberNotificationActions(category: "ORDERS", buttons: [])
        }
        let url = URL(string: "myapp://order")!
        sdk.rememberNotificationActions(category: "ORDERS", buttons: [.init(id: "reply", text: "Reply", url: url)])
        sdk.didOpenNotification(notification)
        await sdk.didSelectNotificationAction(.init(
            notification: notification, actionId: "reply", inputText: "Reply body", actionURL: nil, opensApp: false
        ))

        var opened: [PushctlNotification] = []
        var actioned: [PushctlNotificationActionEvent] = []
        sdk.notificationOpened = { opened.append($0) }
        sdk.notificationAction = { actioned.append($0) }
        sdk.notificationAction = { actioned.append($0) }

        XCTAssertEqual(opened, [notification])
        XCTAssertEqual(actioned.count, 1)
        XCTAssertEqual(actioned.first?.actionURL, url)
        XCTAssertEqual(actioned.first?.inputText, "Reply body")
    }

#if os(iOS)
    func testPrefersSystemResolvedContentOverLiteralPayload() throws {
        let content = UNMutableNotificationContent()
        content.title = "Resolved title"
        content.subtitle = "Resolved subtitle"
        content.categoryIdentifier = "updated-category"
        content.userInfo = [
            "_push": ["notification_id": "notification-1", "delivery_id": "delivery-1"],
            "aps": ["alert": ["title-loc-key": "ORDER_READY"], "category": "original-category"],
        ]
        let notification = try XCTUnwrap(PushctlNotificationParser.parse(content))
        XCTAssertEqual(notification.title, "Resolved title")
        XCTAssertEqual(notification.subtitle, "Resolved subtitle")
        XCTAssertEqual(notification.categoryIdentifier, "updated-category")
    }

    @MainActor
    func testNativeCategoryBuildsOptionsAndActions() throws {
        let options: UNNotificationCategoryOptions = [
            .customDismissAction, .allowInCarPlay, .hiddenPreviewsShowTitle, .hiddenPreviewsShowSubtitle,
        ]
        let category = PushctlNotificationCategories.makeCategory(
            identifier: "ORDERS",
            buttons: [
                .init(id: "view", text: "View"),
                .init(id: "reply", text: "Reply", behavior: .background, input: .init(buttonText: "Send"), authenticationRequired: true),
                .init(id: "reply", text: "Duplicate"),
            ],
            options: options,
            intentIdentifiers: ["INSendMessageIntent"],
            hiddenPreviewsBodyPlaceholder: "%u order updates",
            categorySummaryFormat: "%u updates from %@"
        )

        XCTAssertEqual(category.actions.count, 2)
        XCTAssertEqual(category.options, options)
        XCTAssertEqual(category.intentIdentifiers, ["INSendMessageIntent"])
        XCTAssertEqual(category.hiddenPreviewsBodyPlaceholder, "%u order updates")
        XCTAssertEqual(category.categorySummaryFormat, "%u updates from %@")
        XCTAssertTrue(category.actions[0].options.contains(.foreground))
        let reply = try XCTUnwrap(category.actions.last as? UNTextInputNotificationAction)
        XCTAssertEqual(reply.identifier, "reply")
        XCTAssertEqual(reply.textInputButtonTitle, "Send")
        XCTAssertFalse(reply.options.contains(.foreground))
        XCTAssertTrue(reply.options.contains(.authenticationRequired))
    }
#endif
}
