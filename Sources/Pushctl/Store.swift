import Foundation

final class PushctlStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let lock = NSLock()
    static let maximumQueuedEvents = 500

    init(appGroupIdentifier: String? = nil) {
        defaults = appGroupIdentifier.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    init?(sharedAppGroupIdentifier: String) {
        guard !sharedAppGroupIdentifier.isEmpty,
              let defaults = UserDefaults(suiteName: sharedAppGroupIdentifier) else { return nil }
        self.defaults = defaults
    }

    var installationId: String {
        lock.withLock {
            if let value = defaults.string(forKey: Keys.installationId) { return value }
            let value = UUID().uuidString.lowercased()
            defaults.set(value, forKey: Keys.installationId)
            return value
        }
    }

    var externalUserId: String? {
        get { lock.withLock { defaults.string(forKey: Keys.externalUserId) } }
        set { lock.withLock { defaults.set(newValue, forKey: Keys.externalUserId) } }
    }

    var pushToken: String? {
        get { lock.withLock { defaults.string(forKey: Keys.pushToken) } }
        set { lock.withLock { defaults.set(newValue, forKey: Keys.pushToken) } }
    }

    var fcmRegistration: PushctlFCMRegistration? {
        get {
            lock.withLock {
                guard let data = defaults.data(forKey: Keys.fcmRegistration) else { return nil }
                return try? JSONDecoder().decode(PushctlFCMRegistration.self, from: data)
            }
        }
        set {
            lock.withLock {
                defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Keys.fcmRegistration)
            }
        }
    }

    var permission: PushctlPermission {
        get { lock.withLock { PushctlPermission(rawValue: defaults.string(forKey: Keys.permission) ?? "") ?? .unknown } }
        set { lock.withLock { defaults.set(newValue.rawValue, forKey: Keys.permission) } }
    }

    var isRegistered: Bool {
        get { lock.withLock { defaults.bool(forKey: Keys.isRegistered) } }
        set { lock.withLock { defaults.set(newValue, forKey: Keys.isRegistered) } }
    }

    func save(configuration: PushctlConfiguration) {
        lock.withLock {
            defaults.set(configuration.applicationKey, forKey: Keys.applicationKey)
            defaults.set(configuration.apiURL.absoluteString, forKey: Keys.apiURL)
            defaults.set(configuration.appGroupIdentifier, forKey: Keys.appGroupIdentifier)
        }
    }

    func savedConfiguration(appGroupIdentifier: String) -> PushctlConfiguration? {
        lock.withLock {
            guard let key = defaults.string(forKey: Keys.applicationKey),
                  let urlString = defaults.string(forKey: Keys.apiURL),
                  let url = URL(string: urlString) else { return nil }
            return PushctlConfiguration(applicationKey: key, apiURL: url, appGroupIdentifier: appGroupIdentifier)
        }
    }

    func saveNotificationActionURLs(_ urls: [String: URL], category: String) {
        lock.withLock {
            let key = Keys.notificationActionURLs(category: category)
            if urls.isEmpty {
                defaults.removeObject(forKey: key)
            } else {
                defaults.set(urls.mapValues(\.absoluteString), forKey: key)
            }
        }
    }

    func notificationActionURL(category: String, actionId: String) -> URL? {
        lock.withLock {
            let urls = defaults.dictionary(forKey: Keys.notificationActionURLs(category: category)) as? [String: String]
            guard let url = urls?[actionId] else { return nil }
            return URL(string: url)
        }
    }

    func enqueue(_ event: [String: Any]) {
        lock.withLock {
            var events = defaults.array(forKey: Keys.events) as? [[String: Any]] ?? []
            let eventId = event["event_id"] as? String
            if !events.contains(where: { $0["event_id"] as? String == eventId }) {
                events.append(event)
                // Delivery analytics are best effort: keep a bounded backlog when the API is unreachable for long.
                defaults.set(Array(events.suffix(Self.maximumQueuedEvents)), forKey: Keys.events)
            }
        }
    }

    func queuedEvents() -> [[String: Any]] {
        lock.withLock { defaults.array(forKey: Keys.events) as? [[String: Any]] ?? [] }
    }

    func removeEvent(id: String) {
        lock.withLock {
            let events = (defaults.array(forKey: Keys.events) as? [[String: Any]] ?? [])
                .filter { $0["event_id"] as? String != id }
            defaults.set(events, forKey: Keys.events)
        }
    }

    private enum Keys {
        static let installationId = "com.pushctl.installation_id"
        static let externalUserId = "com.pushctl.external_user_id"
        static let pushToken = "com.pushctl.push_token"
        static let fcmRegistration = "com.pushctl.fcm_registration"
        static let permission = "com.pushctl.permission"
        static let isRegistered = "com.pushctl.is_registered"
        static let applicationKey = "com.pushctl.application_key"
        static let apiURL = "com.pushctl.api_url"
        static let appGroupIdentifier = "com.pushctl.app_group_identifier"
        static let events = "com.pushctl.events"

        static func notificationActionURLs(category: String) -> String {
            "com.pushctl.notification_action_urls.\(category)"
        }
    }
}
