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
    public var subscriptionRegistered: ((PushctlSubscriptionState) -> Void)?
    public var registrationFailed: ((Error) -> Void)?

    private var store: PushctlStore?
    private var client: PushctlAPIClient?
    private var registrationStatus: PushctlRegistrationStatus = .unregistered
    private var lastRegistrationError: Error?
    private var registrationWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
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
        registrationStatus = store.isRegistered ? .registered : .unregistered
        lastRegistrationError = nil
#if os(iOS)
        notificationDelegate.owner = self
        UNUserNotificationCenter.current().delegate = notificationDelegate
        UIApplication.shared.registerForRemoteNotifications()
#endif
        Task {
            await syncPermission()
            await client?.flush()
            if let token = store.pushToken {
                try? await register(token: token)
            }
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
        Task {
            try? await register(token: token)
        }
    }

    public func register(deviceToken: Data) async throws {
        try await register(token: deviceToken.map { String(format: "%02x", $0) }.joined())
    }

    public func register(token: String) async throws {
        guard let store, let client else {
            throw PushctlRegistrationError.notInitialized
        }
        precondition(!token.isEmpty, "token must not be empty")
        if store.pushToken != token {
            store.isRegistered = false
        }
        store.pushToken = token
        registrationStatus = .registering
        lastRegistrationError = nil

        do {
            try await client.register(token: token)
            store.isRegistered = true
            registrationStatus = .registered
            resumeRegistrationWaiters()
            if let state = subscriptionState {
                subscriptionRegistered?(state)
            }
        } catch {
            store.isRegistered = false
            registrationStatus = .failed
            lastRegistrationError = error
            resumeRegistrationWaiters(throwing: error)
            registrationFailed?(error)
            throw error
        }
    }

    public func waitForRegistration(timeout: TimeInterval = 15) async throws {
        guard store != nil else {
            throw PushctlRegistrationError.notInitialized
        }
        if registrationStatus == .registered {
            return
        }
        if registrationStatus == .failed, let lastRegistrationError {
            throw lastRegistrationError
        }

        let waiterId = UUID()
        try await withCheckedThrowingContinuation { continuation in
            registrationWaiters[waiterId] = continuation
            Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(timeout, 0) * 1_000_000_000))
                } catch {
                    return
                }
                self?.timeOutRegistrationWaiter(waiterId)
            }
        }
    }

    public func reportRemoteNotificationRegistrationFailure(_ error: Error) {
        guard let store else { return }
        let registrationError = PushctlRegistrationError.remoteNotifications(error)
        store.isRegistered = false
        registrationStatus = .failed
        lastRegistrationError = registrationError
        resumeRegistrationWaiters(throwing: registrationError)
        registrationFailed?(registrationError)
    }

    public func login(_ externalUserId: String) async throws {
        precondition(!externalUserId.isEmpty, "externalUserId must not be empty")
        guard let store, let client else {
            throw PushctlRegistrationError.notInitialized
        }
        guard store.isRegistered else {
            throw PushctlRegistrationError.notRegistered
        }
        try await client.update(["user_id": externalUserId])
        store.externalUserId = externalUserId
    }

    public func logout() async throws {
        guard let store, let client else {
            throw PushctlRegistrationError.notInitialized
        }
        guard store.isRegistered else {
            throw PushctlRegistrationError.notRegistered
        }
        try await client.update(["user_id": NSNull()])
        store.externalUserId = nil
    }

    public var subscriptionState: PushctlSubscriptionState? {
        guard let store else { return nil }
        return PushctlSubscriptionState(
            installationId: store.installationId,
            externalUserId: store.externalUserId,
            permission: store.permission,
            pushToken: store.pushToken,
            registrationStatus: registrationStatus,
            registrationError: lastRegistrationError?.localizedDescription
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

    private func timeOutRegistrationWaiter(_ waiterId: UUID) {
        guard registrationWaiters[waiterId] != nil else { return }
        let error = PushctlRegistrationError.timedOut
        registrationStatus = .failed
        lastRegistrationError = error
        registrationFailed?(error)
        resumeRegistrationWaiters(throwing: error)
    }

    private func resumeRegistrationWaiters(throwing error: Error? = nil) {
        let waiters = registrationWaiters.values
        registrationWaiters.removeAll()
        for waiter in waiters {
            if let error {
                waiter.resume(throwing: error)
            } else {
                waiter.resume()
            }
        }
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
