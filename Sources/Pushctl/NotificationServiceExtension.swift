#if os(iOS)
import Foundation
@preconcurrency import UserNotifications

open class PushctlNotificationServiceExtension: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?

    open override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        self.contentHandler = contentHandler
        content = request.content.mutableCopy() as? UNMutableNotificationContent
        guard let content,
              let notification = PushctlNotificationParser.parse(request.content.userInfo),
              let appGroup = Bundle.main.object(forInfoDictionaryKey: "PushctlAppGroupIdentifier") as? String,
              let configuration = PushctlStore.savedConfiguration(appGroupIdentifier: appGroup) else {
            contentHandler(request.content)
            return
        }

        let store = PushctlStore(appGroupIdentifier: appGroup)
        let client = PushctlAPIClient(configuration: configuration, store: store)
        store.enqueue(PushctlEventFactory.make(type: .received, notification: notification, store: store))
        store.enqueue(PushctlEventFactory.make(type: .displayed, notification: notification, store: store))
        Task { await client.flush() }
        contentHandler(content)
    }

    open override func serviceExtensionTimeWillExpire() {
        if let content, let contentHandler {
            contentHandler(content)
        }
    }
}
#endif
