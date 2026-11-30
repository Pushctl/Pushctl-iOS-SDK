import Foundation

actor PushctlAPIClient {
    private let configuration: PushctlConfiguration
    private let store: PushctlStore
    private let session: URLSession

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
        await flush()
    }

    func update(_ fields: [String: Any]) async throws {
        try await request(method: "PATCH", path: "installations/\(store.installationId)", body: fields)
    }

    func registerPushTarget(type: PushctlPushTargetType, targetId: String, identifier: String) async throws -> PushctlPushTarget {
        try Self.validatePushTargetId(targetId)
        guard !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PushctlPushTargetError.invalidIdentifier
        }
        let body = ["type": type.rawValue, "identifier": identifier]
        let data = try await request(method: "PUT", path: "installations/\(store.installationId)/push-targets/\(targetId)", body: body)
        return try JSONDecoder().decode(PushTargetResponse.self, from: data).data
    }

    func removePushTarget(targetId: String) async throws {
        try Self.validatePushTargetId(targetId)
        try await request(method: "DELETE", path: "installations/\(store.installationId)/push-targets/\(targetId)")
    }

    private static func validatePushTargetId(_ targetId: String) throws {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._~-")
        guard (1...255).contains(targetId.count), targetId != ".", targetId != "..",
              targetId.allSatisfy(allowed.contains) else {
            throw PushctlPushTargetError.invalidTargetId
        }
    }

    func flush() async {
        for event in store.queuedEvents() {
            guard let eventId = event["event_id"] as? String else { continue }
            do {
                try await request(method: "POST", path: "events", body: event)
                store.removeEvent(id: eventId)
            } catch {
                return
            }
        }
    }

    @discardableResult
    private func request(method: String, path: String, body: [String: Any]? = nil) async throws -> Data {
        var request = URLRequest(url: configuration.apiURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 15
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("Bearer \(configuration.applicationKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Pushctl-iOS/0.4.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw PushctlAPIError(statusCode: status, response: String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    private struct PushTargetResponse: Decodable {
        let data: PushctlPushTarget
    }

    private var operatingSystemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

}
