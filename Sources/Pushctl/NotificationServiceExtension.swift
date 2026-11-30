#if os(iOS)
import Foundation
@preconcurrency import UserNotifications

open class PushctlNotificationServiceExtension: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var delivery: Delivery?

    open override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent,
              let notification = PushctlNotificationParser.parse(request.content) else {
            Completion(content: request.content, handler: contentHandler).deliver()
            return
        }

        customizeNotification(content, notification: notification)
        let delivery = Delivery(content: content, handler: reportingHandler(for: notification, handler: contentHandler))
        let previous = lock.withLock {
            let previous = self.delivery
            self.delivery = delivery
            return previous
        }
        previous?.finish(cancelWork: true)
        var attachments = notification.attachments
        if attachments.isEmpty, let imageURL = notification.imageURL {
            attachments = [PushctlNotificationAttachment(url: imageURL)]
        }
        let categoryIsUnset = content.categoryIdentifier.isEmpty
        let buttons = categoryIsUnset ? notification.buttons : []
        guard !buttons.isEmpty || !attachments.isEmpty else {
            delivery.finish()
            return
        }

        delivery.start(buttons: buttons, attachments: attachments)
    }

    open func customizeNotification(_ content: UNMutableNotificationContent, notification: PushctlNotification) {}

    open override func serviceExtensionTimeWillExpire() {
        let delivery = lock.withLock { self.delivery }
        delivery?.finish(cancelWork: true)
    }

    private func reportingHandler(
        for notification: PushctlNotification,
        handler: @escaping (UNNotificationContent) -> Void
    ) -> (UNNotificationContent) -> Void {
        guard let appGroup = Bundle.main.object(forInfoDictionaryKey: "PushctlAppGroupIdentifier") as? String,
              let store = PushctlStore(sharedAppGroupIdentifier: appGroup),
              let configuration = store.savedConfiguration(appGroupIdentifier: appGroup) else { return handler }
        let client = PushctlAPIClient(configuration: configuration, store: store)
        store.enqueue(PushctlEventFactory.make(type: .received, notification: notification, store: store))
        return { content in
            store.enqueue(PushctlEventFactory.make(type: .displayed, notification: notification, store: store))
            Task { await client.flush() }
            handler(content)
        }
    }

    private struct Completion: @unchecked Sendable {
        let content: UNNotificationContent
        let handler: (UNNotificationContent) -> Void

        func deliver() {
            if Thread.isMainThread {
                handler(content)
            } else {
                DispatchQueue.main.async { handler(content) }
            }
        }
    }

    private final class Delivery: @unchecked Sendable {
        private let lock = NSLock()
        private let content: UNMutableNotificationContent
        private var handler: ((UNNotificationContent) -> Void)?
        private var work: Task<Void, Never>?

        init(content: UNMutableNotificationContent, handler: @escaping (UNNotificationContent) -> Void) {
            self.content = content
            self.handler = handler
        }

        func start(buttons: [PushctlNotificationButton], attachments: [PushctlNotificationAttachment]) {
            lock.withLock {
                guard handler != nil else { return }
                work = Task {
                    if let category = await PushctlNotificationCategories.registerDynamicCategory(for: buttons) {
                        update { $0.categoryIdentifier = category }
                    }
                    for attachment in attachments {
                        guard !Task.isCancelled else { return }
                        if let downloaded = await PushctlAttachmentDownloader.download(attachment) {
                            let accepted = update { $0.attachments.append(downloaded) }
                            if !accepted { try? FileManager.default.removeItem(at: downloaded.url) }
                        }
                    }
                    finish()
                }
            }
        }

        @discardableResult
        private func update(_ update: (UNMutableNotificationContent) -> Void) -> Bool {
            lock.withLock {
                guard handler != nil else { return false }
                update(content)
                return true
            }
        }

        func finish(cancelWork: Bool = false) {
            let completion = lock.withLock {
                let completion = handler
                handler = nil
                if cancelWork { work?.cancel() }
                work = nil
                return completion
            }
            if let completion { Completion(content: content, handler: completion).deliver() }
        }
    }
}
#endif
