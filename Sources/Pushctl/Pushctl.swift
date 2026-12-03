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

    private let session: URLSession
    private var store: PushctlStore?
    private var client: PushctlAPIClient?
    private var registrationTask: Task<Void, Error>?
    private var registrationGeneration = UUID()
    private var lastRegistrationRequest: UUID?
    private var registrationStatus: PushctlRegistrationStatus = .unregistered
    private var lastRegistrationError: Error?
    private var registrationWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var registrationRetryDelay = PushctlAPIClient.initialRetryDelay
    private var registrationRetryTask: Task<Void, Never>?
    private var pendingOpens: [PushctlNotification] = []
    private var pendingActions: [PushctlNotificationActionEvent] = []
    private var unconfiguredActionURLs: [String: [String: URL]] = [:]
#if os(iOS)
    private let notificationDelegate = PushctlNotificationDelegate()
    private var pendingSettingsOpens: [PushctlNotification?] = []
    private var activationObserver: NSObjectProtocol?
    /// Resets the app icon badge to 0 each time the app becomes active. Defaults to true unless the app's
    /// `Info.plist` sets `PushctlDisableBadgeClearing` to `YES`.
    public var clearsBadgeOnActivation = Bundle.main.object(forInfoDictionaryKey: "PushctlDisableBadgeClearing") as? Bool != true
    public var notificationPresentationOptions: ((PushctlNotification) -> UNNotificationPresentationOptions)?
    public var backgroundNotificationHandler: ((PushctlNotification) async -> UIBackgroundFetchResult)?
    /// Supplies the original APNs payload for host integrations such as Firebase Analytics.
    public var remoteNotificationObserver: (([AnyHashable: Any], PushctlRemoteNotificationPhase) -> Void)?
    /// Handles native responses to notifications without Pushctl delivery metadata. Set it during app launch.
    public var untrackedNotificationResponseHandler: (@MainActor (UNNotificationResponse) async -> Void)?
    /// Opens the app's notification settings. The notification is nil for system Settings and untracked alerts.
    public var notificationSettingsOpened: ((PushctlNotification?) -> Void)? {
        didSet {
            guard let notificationSettingsOpened else { return }
            let pending = pendingSettingsOpens
            pendingSettingsOpens.removeAll()
            pending.forEach(notificationSettingsOpened)
        }
    }
#endif

    init(session: URLSession = .shared) {
        self.session = session
    }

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
        let restoreInstallation = prepareInstallation(configuration)
#if os(iOS)
        notificationDelegate.owner = self
        UNUserNotificationCenter.current().delegate = notificationDelegate
        UIApplication.shared.registerForRemoteNotifications()
        observeActivation()
#endif
        // Nothing here waits for the network: the app launches the same whether or not the API is reachable.
        Task {
            _ = await refreshPermission()
            await restoreInstallation()
        }
    }

    func prepareInstallation(_ configuration: PushctlConfiguration) -> @MainActor () async -> Void {
        let store = PushctlStore(appGroupIdentifier: configuration.appGroupIdentifier)
        store.save(configuration: configuration)
        for (category, urls) in unconfiguredActionURLs {
            store.saveNotificationActionURLs(urls, category: category)
        }
        unconfiguredActionURLs.removeAll()
        let client = PushctlAPIClient(configuration: configuration, store: store, session: session)
        self.store = store
        self.client = client
        registrationStatus = store.isRegistered ? .registered : .unregistered
        lastRegistrationError = nil
        let savedToken = store.pushToken

        return { [weak self] in
            Task { await client.flush() }
            if let self, self.client === client, let savedToken, store.pushToken == savedToken {
                try? await register(token: savedToken)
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
        remoteNotificationObserver?(userInfo, .background)
        guard let notification = PushctlNotificationParser.parse(userInfo), notification.allowsBackgroundDelivery else {
            return .noData
        }
        report(.received, notification: notification)
        notificationBackgroundReceived?(notification)
        return await backgroundNotificationHandler?(notification) ?? .noData
    }

    /// Sets the app icon badge to 0.
    @available(iOSApplicationExtension, unavailable, message: "Clear the badge from the containing app.")
    public func clearBadge() {
        if #available(iOS 16.0, *) {
            UNUserNotificationCenter.current().setBadgeCount(0, withCompletionHandler: nil)
        } else {
            UIApplication.shared.applicationIconBadgeNumber = 0
        }
    }

    /// Removes delivered Pushctl notifications from Notification Center and clears the app icon badge.
    /// Notifications that the app or other SDKs posted stay in Notification Center.
    @available(iOSApplicationExtension, unavailable, message: "Clear notifications from the containing app.")
    public func clearAllNotifications() async {
        let center = UNUserNotificationCenter.current()
        let identifiers = await center.deliveredNotifications()
            .filter { PushctlNotificationParser.parse($0.request.content) != nil }
            .map(\.request.identifier)
        if !identifiers.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: identifiers)
        }
        clearBadge()
    }

    /// Clears the badge now if the app is already active (Capacitor initializes after launch) and on every later activation.
    @available(iOSApplicationExtension, unavailable)
    private func observeActivation() {
        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.clearsBadgeOnActivation else { return }
                    self.clearBadge()
                }
            }
        }
        if clearsBadgeOnActivation, UIApplication.shared.applicationState == .active {
            clearBadge()
        }
    }

    func didOpenNotificationSettings(_ notification: PushctlNotification?) {
        if let notificationSettingsOpened {
            notificationSettingsOpened(notification)
        } else {
            pendingSettingsOpens = Array(pendingSettingsOpens.suffix(15)) + [notification]
        }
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
            registrationGeneration = UUID()
            registrationRetryDelay = PushctlAPIClient.initialRetryDelay
        }
        store.pushToken = token
        try await synchronizeRegistration(store: store, client: client, announcesAPNs: true)
    }

    /// Registers the FCM token supplied by the host application's Firebase Messaging SDK.
    public func registerFCMToken(_ token: String) async throws {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PushctlRegistrationError.invalidFCMIdentifier
        }
        try await changeFCMRegistration(.token(token))
    }

    /// Registers a Firebase installation ID after Firebase Messaging has registered it for delivery.
    public func registerFCMInstallationId(_ identifier: String) async throws {
        guard !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PushctlRegistrationError.invalidFCMIdentifier
        }
        try await changeFCMRegistration(.installationId(identifier))
    }

    /// Removes the installation's Pushctl FCM address while leaving its APNs registration available.
    public func unregisterFCM() async throws {
        try await changeFCMRegistration(.removed)
    }

    private func changeFCMRegistration(_ registration: PushctlFCMRegistration) async throws {
        guard let store, let client else { throw PushctlRegistrationError.notInitialized }
        store.fcmRegistration = registration
        try await synchronizeRegistration(store: store, client: client, announcesAPNs: false)
    }

    private func synchronizeRegistration(store: PushctlStore, client: PushctlAPIClient, announcesAPNs: Bool) async throws {
        guard let token = store.pushToken else { return }
        let fcmRegistration = store.fcmRegistration
        let generation = registrationGeneration
        let request = UUID()
        lastRegistrationRequest = request
        if announcesAPNs || !store.isRegistered {
            registrationStatus = .registering
            lastRegistrationError = nil
        }

        // Installation PUTs must finish in the order that their APNs/FCM pairs were saved.
        let previous = registrationTask
        let registration = Task {
            _ = try? await previous?.value
            let fcmError: PushctlAPIError?
            do {
                do {
                    try await client.register(token: token, fcmRegistration: fcmRegistration)
                    fcmError = nil
                } catch let error as PushctlAPIError where fcmRegistration != nil && error.statusCode == 422 {
                    // A rejected secondary provider must not prevent APNs registration.
                    if !store.isRegistered {
                        try await client.register(token: token)
                    }
                    fcmError = error
                }
            } catch {
                if self.client === client, registrationGeneration == generation, lastRegistrationRequest == request {
                    let refused = PushctlAPIClient.isPermanentFailure(error)
                    if !refused {
                        scheduleRegistrationRetry(store: store, client: client, announcesAPNs: announcesAPNs)
                    }
                    // A confirmed installation stays registered while the API is unavailable.
                    if store.isRegistered && (!refused || !announcesAPNs || fcmRegistration != nil) {
                        registrationStatus = .registered
                    } else {
                        if refused { store.isRegistered = false }
                        registrationStatus = .failed
                        lastRegistrationError = error
                        resumeRegistrationWaiters(throwing: error)
                        registrationFailed?(error)
                    }
                }
                throw error
            }

            if self.client === client, registrationGeneration == generation {
                let newlyRegistered = !store.isRegistered
                store.isRegistered = true
                registrationStatus = .registered
                lastRegistrationError = nil
                registrationRetryDelay = PushctlAPIClient.initialRetryDelay
                resumeRegistrationWaiters()
                if (announcesAPNs || newlyRegistered), let state = subscriptionState {
                    subscriptionRegistered?(state)
                }
            }
            if !announcesAPNs, let fcmError { throw fcmError }
        }
        registrationTask = registration
        try await registration.value
    }

    private func scheduleRegistrationRetry(store: PushctlStore, client: PushctlAPIClient, announcesAPNs: Bool) {
        let delay = registrationRetryDelay
        registrationRetryDelay = min(delay * 2, PushctlAPIClient.maximumRetryDelay)
        let generation = registrationGeneration
        registrationRetryTask?.cancel()
        registrationRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.client === client, self.registrationGeneration == generation else { return }
            try? await self.synchronizeRegistration(store: store, client: client, announcesAPNs: announcesAPNs)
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
        registrationGeneration = UUID()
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
        try await changeExternalUserId(externalUserId, store: store, client: client)
    }

    public func logout() async throws {
        guard let store, let client else {
            throw PushctlRegistrationError.notInitialized
        }
        try await changeExternalUserId(nil, store: store, client: client)
    }

    /// Every registration request carries the saved user, so a change that cannot reach the API now is still
    /// applied at the next successful registration. Only a change the API refuses is discarded.
    private func changeExternalUserId(_ externalUserId: String?, store: PushctlStore, client: PushctlAPIClient) async throws {
        guard store.isRegistered else {
            store.externalUserId = externalUserId
            throw PushctlRegistrationError.notRegistered
        }
        do {
            if let externalUserId {
                try await client.update(["user_id": externalUserId])
            } else {
                try await client.update(["user_id": NSNull()])
            }
        } catch {
            if !PushctlAPIClient.isPermanentFailure(error) { store.externalUserId = externalUserId }
            throw error
        }
        store.externalUserId = externalUserId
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

    /// Saves the current permission and sends it to the API in the background.
    private func syncPermission() async {
        guard await refreshPermission(), let store, let client, store.isRegistered else { return }
        let permission = store.permission
        Task { try? await client.update(["permission": permission.rawValue]) }
    }

    /// Saves the current permission without any network request. Returns whether it changed.
    private func refreshPermission() async -> Bool {
#if os(iOS)
        guard let store else { return false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let permission: PushctlPermission = switch settings.authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .authorized: .authorized
        case .provisional: .provisional
        case .ephemeral: .ephemeral
        @unknown default: .unknown
        }
        guard store.permission != permission else { return false }
        store.permission = permission
        return true
#else
        return false
#endif
    }

    /// A timeout only ends this wait. Registration keeps retrying and the saved state is left intact.
    private func timeOutRegistrationWaiter(_ waiterId: UUID) {
        registrationWaiters.removeValue(forKey: waiterId)?.resume(throwing: PushctlRegistrationError.timedOut)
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

    func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
        let parsed = notification.flatMap { PushctlNotificationParser.parse($0.request.content) }
        Task { @MainActor [weak self] in
            self?.owner?.didOpenNotificationSettings(parsed)
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let content = notification.request.content
        let payload = NotificationPayload(userInfo: content.userInfo)
        let parsed = PushctlNotificationParser.parse(content)
        return await MainActor.run { [weak self] in
            guard let owner = self?.owner else { return [] }
            owner.remoteNotificationObserver?(payload.userInfo, .foreground)
            guard let parsed else { return [] }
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
        let content = response.notification.request.content
        let payload = NotificationPayload(userInfo: content.userInfo)
        let parsed = PushctlNotificationParser.parse(content)
        let nativeResponse = UntrackedResponse(value: response)
        let actionId = response.actionIdentifier
        let input = (response as? UNTextInputNotificationResponse)?.userText
        Task { @MainActor [weak self] in
            // UIKit restores the app's launch state in this completion and requires the main queue.
            defer { completionHandler() }
            guard let owner = self?.owner else { return }
            if actionId != UNNotificationDismissActionIdentifier {
                owner.remoteNotificationObserver?(payload.userInfo, .response)
            }
            guard let parsed else {
                await owner.untrackedNotificationResponseHandler?(nativeResponse.value)
                return
            }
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

    // UNNotificationContent supplies an immutable property list that is handed to the main actor.
    private struct NotificationPayload: @unchecked Sendable {
        let userInfo: [AnyHashable: Any]
    }

    // The response and its immutable notification content are passed to the main actor.
    private struct UntrackedResponse: @unchecked Sendable {
        let value: UNNotificationResponse
    }
}
#endif
