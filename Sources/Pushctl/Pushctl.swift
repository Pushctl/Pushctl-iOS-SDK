import Foundation

#if os(iOS)
@preconcurrency import UIKit
@preconcurrency import UserNotifications
#endif

@MainActor
public final class Pushctl {
    public static let shared = Pushctl()

    public var notificationOpened: ((PushctlNotification) -> Void)? {
        didSet {
            guard let notificationOpened else { return }
            let pending = pendingOpens
            pendingOpens.removeAll()
            pending.forEach(notificationOpened)
        }
    }
    public var notificationAction: ((PushctlNotificationActionEvent) -> Void)? {
        didSet {
            guard let notificationAction else { return }
            let pending = pendingActions
            pendingActions.removeAll()
            pending.forEach(notificationAction)
        }
    }
    public var notificationActionHandler: ((PushctlNotificationActionEvent) async -> Void)?
    public var notificationBackgroundReceived: ((PushctlNotification) -> Void)?
    public var notificationWillDisplay: ((PushctlNotification) -> Void)?
    public var subscriptionRegistered: ((PushctlSubscriptionState) -> Void)?
    public var registrationFailed: ((Error) -> Void)?

    private var store: PushctlStore?
    private var client: PushctlAPIClient?
    private var registrationStatus: PushctlRegistrationStatus = .unregistered
    private var lastRegistrationError: Error?
    private var registrationWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var pendingOpens: [PushctlNotification] = []
    private var pendingActions: [PushctlNotificationActionEvent] = []
    private var unconfiguredActionURLs: [String: [String: URL]] = [:]
#if os(iOS)
    private let notificationDelegate = PushctlNotificationDelegate()
    public var notificationPresentationOptions: ((PushctlNotification) -> UNNotificationPresentationOptions)?
    public var backgroundNotificationHandler: ((PushctlNotification) async -> UIBackgroundFetchResult)?
#endif

    private init() {}

    @available(iOSApplicationExtension, unavailable, message: "Initialize Pushctl in the containing app.")
    public static func initialize(
        applicationKey: String,
        apiURL: URL = URL(string: "https://pushctl.com/api/v1")!,
        appGroupIdentifier: String? = nil
    ) {
        shared.configure(PushctlConfiguration(applicationKey: applicationKey, apiURL: apiURL, appGroupIdentifier: appGroupIdentifier))
    }

    @available(iOSApplicationExtension, unavailable, message: "Configure Pushctl in the containing app.")
    public func configure(_ configuration: PushctlConfiguration) {
        let store = PushctlStore(appGroupIdentifier: configuration.appGroupIdentifier)
        store.save(configuration: configuration)
        for (category, urls) in unconfiguredActionURLs {
            store.saveNotificationActionURLs(urls, category: category)
        }
        unconfiguredActionURLs.removeAll()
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
        try await requestPermission(options: [.alert, .badge, .sound])
#else
        false
#endif
    }

#if os(iOS)
    @discardableResult
    public func requestPermission(options: UNAuthorizationOptions) async throws -> Bool {
        let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: options)
        await syncPermission()
        return granted
    }

    public func handleRemoteNotification(_ userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let notification = PushctlNotificationParser.parse(userInfo), notification.allowsBackgroundDelivery else {
            return .noData
        }
        report(.received, notification: notification)
        notificationBackgroundReceived?(notification)
        return await backgroundNotificationHandler?(notification) ?? .noData
    }
#endif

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

    @discardableResult
    public func registerPushTarget(
        _ type: PushctlPushTargetType,
        targetId: String,
        identifier: Data
    ) async throws -> PushctlPushTarget {
        try await pushTargetRegistrar().registerPushTarget(type, targetId: targetId, identifier: identifier)
    }

    @discardableResult
    public func registerPushTarget(
        _ type: PushctlPushTargetType,
        targetId: String,
        identifier: String
    ) async throws -> PushctlPushTarget {
        try await pushTargetRegistrar().registerPushTarget(type, targetId: targetId, identifier: identifier)
    }

    public func removePushTarget(targetId: String) async throws {
        try await pushTargetRegistrar().removePushTarget(targetId: targetId)
    }

    private func pushTargetRegistrar() throws -> PushctlPushTargetRegistrar {
        guard let store, let client else { throw PushctlRegistrationError.notInitialized }
        return PushctlPushTargetRegistrar(store: store, client: client)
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

    func report(_ type: PushctlEventType, notification: PushctlNotification, actionId: String? = nil) {
        guard let store, let client else { return }
        store.enqueue(PushctlEventFactory.make(type: type, notification: notification, store: store, actionId: actionId))
        Task { await client.flush() }
    }

    func didOpenNotification(_ notification: PushctlNotification) {
        report(.opened, notification: notification)
        if let notificationOpened {
            notificationOpened(notification)
        } else {
            let retained = pendingOpens.suffix(15)
            pendingOpens = Array(retained) + [notification]
        }
    }

    func didSelectNotificationAction(_ event: PushctlNotificationActionEvent) async {
        let event = resolveRegisteredNotificationAction(event)
        report(.actioned, notification: event.notification, actionId: event.actionId)
        if let notificationAction {
            notificationAction(event)
        } else {
            let retained = pendingActions.suffix(15)
            pendingActions = Array(retained) + [event]
        }
        await notificationActionHandler?(event)
    }

    func rememberNotificationActions(category: String, buttons: [PushctlNotificationButton]) {
        var urls: [String: URL] = [:]
        var seen: Set<String> = []
        for button in buttons where !button.id.isEmpty && !button.text.isEmpty && seen.insert(button.id).inserted {
            urls[button.id] = button.url
        }
        if let store {
            store.saveNotificationActionURLs(urls, category: category)
        } else {
            unconfiguredActionURLs[category] = urls
        }
    }

    private func resolveRegisteredNotificationAction(_ event: PushctlNotificationActionEvent) -> PushctlNotificationActionEvent {
        guard event.actionURL == nil,
              let category = event.notification.categoryIdentifier,
              let url = store?.notificationActionURL(category: category, actionId: event.actionId)
                ?? unconfiguredActionURLs[category]?[event.actionId] else { return event }
        return PushctlNotificationActionEvent(
            notification: event.notification, actionId: event.actionId, inputText: event.inputText,
            actionURL: url, opensApp: event.opensApp
        )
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
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        guard let parsed = PushctlNotificationParser.parse(notification.request.content) else { return [] }
        return await MainActor.run { [weak self] in
            guard let owner = self?.owner else { return [] }
            owner.report(.received, notification: parsed)
            owner.notificationWillDisplay?(parsed)
            let options = owner.notificationPresentationOptions?(parsed) ?? [.banner, .list, .sound, .badge]
            if !options.intersection([.banner, .list]).isEmpty {
                owner.report(.displayed, notification: parsed)
            }
            return options
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let parsed = PushctlNotificationParser.parse(response.notification.request.content)
        let actionId = response.actionIdentifier
        let input = (response as? UNTextInputNotificationResponse)?.userText
        Task { @MainActor [weak self] in
            // UIKit restores the app's launch state in this completion and requires the main queue.
            defer { completionHandler() }
            guard let parsed, let owner = self?.owner else { return }
            switch actionId {
            case UNNotificationDismissActionIdentifier:
                owner.report(.dismissed, notification: parsed)
            case UNNotificationDefaultActionIdentifier:
                owner.didOpenNotification(parsed)
            default:
                let action = await center.notificationCategories()
                    .first { $0.identifier == parsed.categoryIdentifier }?
                    .actions.first { $0.identifier == actionId }
                let event = PushctlNotificationActionEvent(
                    notification: parsed,
                    actionId: actionId,
                    inputText: input,
                    actionURL: parsed.buttons.first { $0.id == actionId }?.url,
                    opensApp: action.map { $0.options.contains(.foreground) }
                )
                await owner.didSelectNotificationAction(event)
            }
        }
    }
}
#endif
