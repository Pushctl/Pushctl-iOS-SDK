import Foundation

/// Talks to the Pushctl API without blocking the host app.
///
/// Installation requests never wait for the delivery-event backlog, and only one pass over the event queue runs
/// at a time. While the API is unreachable, events stay queued and a single retry is scheduled with backoff.
actor PushctlAPIClient {
    static let initialRetryDelay: TimeInterval = 30
    static let maximumRetryDelay: TimeInterval = 15 * 60

    private let configuration: PushctlConfiguration
    private let store: PushctlStore
    private let session: URLSession
    private var isFlushing = false
    private var flushRequested = false
    private var flushRetryDelay = PushctlAPIClient.initialRetryDelay
    private var flushRetryTask: Task<Void, Never>?

    init(configuration: PushctlConfiguration, store: PushctlStore, session: URLSession = .shared) {
        self.configuration = configuration
        self.store = store
        self.session = session
    }

    func register(token: String, fcmRegistration: PushctlFCMRegistration? = nil) async throws {
        let info = Bundle.main.infoDictionary
        var body: [String: Any] = [
            "user_id": store.externalUserId ?? NSNull(),
            "platform": "ios",
            "provider": ["type": "apns_token", "identifier": token],
            "permission": store.permission.rawValue,
            "device": [
                "app_version": (info?["CFBundleShortVersionString"] as? String ?? NSNull()) as Any,
                "os_version": operatingSystemVersion,
                "model": "iOS",
                "locale": Locale.preferredLanguages.first ?? "unknown",
                "timezone": TimeZone.current.identifier,
                "capabilities": ["notification_options_v1"],
            ],
        ]
        body["fcm_provider"] = fcmRegistration?.requestValue
        try await request(method: "PUT", path: "installations/\(store.installationId)", body: body)
        // The backlog is sent separately so that registration is confirmed without waiting for it.
        Task { await self.flush() }
    }

    func update(_ fields: [String: Any]) async throws {
        try await request(method: "PATCH", path: "installations/\(store.installationId)", body: fields)
    }

    /// Sends queued events. Calls made while a pass is running are folded into that pass.
    func flush() async {
        if isFlushing {
            flushRequested = true
            return
        }
        isFlushing = true
        defer { isFlushing = false }
        flushRetryTask?.cancel()
        flushRetryTask = nil
        repeat {
            flushRequested = false
            guard await sendQueuedEvents() else {
                scheduleFlushRetry()
                return
            }
        } while flushRequested
        flushRetryDelay = Self.initialRetryDelay
    }

    /// Returns false when the API could not be reached and the remaining events must wait for a retry.
    private func sendQueuedEvents() async -> Bool {
        for event in store.queuedEvents() {
            guard let eventId = event["event_id"] as? String else { continue }
            do {
                try await request(method: "POST", path: "events", body: event)
            } catch where !Self.isPermanentFailure(error) {
                return false
            } catch {
                // The API refused this event (for example a validation error): sending it again cannot succeed.
            }
            store.removeEvent(id: eventId)
        }
        return true
    }

    private func scheduleFlushRetry() {
        let delay = flushRetryDelay
        flushRetryDelay = min(delay * 2, Self.maximumRetryDelay)
        flushRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    /// A permanent failure is a request the API understood and refused, so repeating it cannot succeed.
    /// Network errors, timeouts, rate limits, server errors and authentication errors are retried.
    nonisolated static func isPermanentFailure(_ error: Error) -> Bool {
        guard let error = error as? PushctlAPIError else { return false }
        return (400..<500).contains(error.statusCode) && ![401, 403, 408, 425, 429].contains(error.statusCode)
    }

    private func request(method: String, path: String, body: [String: Any]) async throws {
        var request = URLRequest(url: configuration.apiURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 10
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(configuration.applicationKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Pushctl-iOS/0.5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw PushctlAPIError(statusCode: status, response: String(data: data, encoding: .utf8) ?? "")
        }
    }

    private var operatingSystemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}
