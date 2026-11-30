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
        let notification = PushctlNotificationParser.parse(request.content)
        let firebaseImageURL = PushctlNotificationParser.firebaseImageURL(in: request.content.userInfo)
        guard notification != nil || firebaseImageURL != nil,
              let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            Completion(content: request.content, handler: contentHandler).deliver()
            return
        }

        let handler: (UNNotificationContent) -> Void
        if let notification {
            customizeNotification(content, notification: notification)
            handler = reportingHandler(for: notification, handler: contentHandler)
        } else {
            handler = contentHandler
        }
        let delivery = Delivery(content: content, handler: handler)
        let previous = lock.withLock {
            let previous = self.delivery
            self.delivery = delivery
            return previous
        }
        previous?.finish(cancelWork: true)
        var attachments = notification?.attachments ?? []
        let fallbackImageURL = attachments.isEmpty && firebaseImageURL != nil
            ? PushctlNotificationParser.remoteAttachmentURL(request.content.userInfo["image_url"])
            : nil
        if let firebaseImageURL, !attachments.contains(where: { $0.url == firebaseImageURL }) {
            attachments.append(PushctlNotificationAttachment(url: firebaseImageURL))
        }
        if attachments.isEmpty, let imageURL = notification?.imageURL {
            attachments = [PushctlNotificationAttachment(url: imageURL)]
        }
        let categoryIsUnset = content.categoryIdentifier.isEmpty
        let buttons = categoryIsUnset ? notification?.buttons ?? [] : []
        guard !buttons.isEmpty || !attachments.isEmpty else {
            delivery.finish()
            return
        }

        delivery.start(buttons: buttons, attachments: attachments, fallbackImageURL: fallbackImageURL)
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

        func start(buttons: [PushctlNotificationButton], attachments: [PushctlNotificationAttachment], fallbackImageURL: URL?) {
            lock.withLock {
                guard handler != nil else { return }
                work = Task {
                    if let category = await PushctlNotificationCategories.registerDynamicCategory(for: buttons) {
                        update { $0.categoryIdentifier = category }
                    }
                    for attachment in attachments {
                        guard !Task.isCancelled else { return }
                        var downloaded = await PushctlAttachmentDownloader.download(attachment)
                        if downloaded == nil, let fallbackImageURL, fallbackImageURL != attachment.url, !Task.isCancelled {
                            downloaded = await PushctlAttachmentDownloader.download(PushctlNotificationAttachment(url: fallbackImageURL))
                        }
                        if let downloaded {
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
