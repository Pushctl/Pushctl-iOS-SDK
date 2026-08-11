import Foundation

#if os(iOS)
@preconcurrency import UIKit
@preconcurrency import UserNotifications
#endif

@MainActor
public final class Pushctl {
    public static let shared = Pushctl()

    public var notificationOpened: ((PushctlNotification) -> Void)?
    public var notificationWillDisplay: ((PushctlNotification) -> Void)?

    private var store: PushctlStore?
    private var client: PushctlAPIClient?
#if os(iOS)
    private let notificationDelegate = PushctlNotificationDelegate()
#endif

    private init() {}

    public static func initialize(
        applicationKey: String,
        apiURL: URL = URL(string: "https://pushctl.com/api/v1")!,
        appGroupIdentifier: String? = nil
    ) {
        shared.configure(PushctlConfiguration(applicationKey: applicationKey, apiURL: apiURL, appGroupIdentifier: appGroupIdentifier))
    }

    public func configure(_ configuration: PushctlConfiguration) {
        let store = PushctlStore(appGroupIdentifier: configuration.appGroupIdentifier)
        store.save(configuration: configuration)
        self.store = store
        client = PushctlAPIClient(configuration: configuration, store: store)
#if os(iOS)
        notificationDelegate.owner = self
        UNUserNotificationCenter.current().delegate = notificationDelegate
        UIApplication.shared.registerForRemoteNotifications()
#endif
        Task {
            await syncPermission()
            await client?.flush()
        }
    }

    @discardableResult
    public func requestPermission() async throws -> Bool {
#if os(iOS)
        let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
        await syncPermission()
        return granted
#else
        return false
#endif
    }

    public func setDeviceToken(_ deviceToken: Data) {
        setDeviceToken(deviceToken.map { String(format: "%02x", $0) }.joined())
    }

    public func setDeviceToken(_ token: String) {
        guard let store, let client else { return }
        store.pushToken = token
        Task { try? await client.register(token: token) }
    }

    public func login(_ externalUserId: String) {
        precondition(!externalUserId.isEmpty, "externalUserId must not be empty")
        guard let store, let client else { return }
        store.externalUserId = externalUserId
        Task { try? await client.update(["user_id": externalUserId]) }
    }

    public func logout() {
        guard let store, let client else { return }
        store.externalUserId = nil
        Task { try? await client.update(["user_id": NSNull()]) }
    }

    public var subscriptionState: PushctlSubscriptionState? {
        guard let store else { return nil }
        return PushctlSubscriptionState(
            installationId: store.installationId,
            externalUserId: store.externalUserId,
            permission: store.permission,
            pushToken: store.pushToken
        )
    }

    func report(_ type: PushctlEventType, notification: PushctlNotification) {
        guard let client else { return }
        Task { await client.report(type, notification: notification) }
    }

    private func syncPermission() async {
#if os(iOS)
        guard let store, let client else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let permission: PushctlPermission = switch settings.authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .authorized: .authorized
        case .provisional: .provisional
        case .ephemeral: .ephemeral
        @unknown default: .unknown
        }
        store.permission = permission
        try? await client.update(["permission": permission.rawValue])
#endif
    }
}

#if os(iOS)
final class PushctlNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    @MainActor weak var owner: Pushctl?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        guard let parsed = PushctlNotificationParser.parse(notification.request.content.userInfo) else {
            completionHandler([])
            return
        }
        Task { @MainActor [weak self] in
            self?.owner?.report(.received, notification: parsed)
            self?.owner?.report(.displayed, notification: parsed)
            self?.owner?.notificationWillDisplay?(parsed)
        }
        completionHandler([.banner, .list, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        guard let parsed = PushctlNotificationParser.parse(response.notification.request.content.userInfo) else {
            completionHandler()
            return
        }
        let dismissed = response.actionIdentifier == UNNotificationDismissActionIdentifier
        Task { @MainActor [weak self] in
            if dismissed {
                self?.owner?.report(.dismissed, notification: parsed)
            } else {
                self?.owner?.report(.opened, notification: parsed)
                self?.owner?.notificationOpened?(parsed)
            }
        }
        completionHandler()
    }
}
#endif
