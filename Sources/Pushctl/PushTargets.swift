import Foundation

public enum PushctlPushTargetType: String, Codable, Sendable {
    case liveActivityStart = "live_activity_start"
    case liveActivityUpdate = "live_activity_update"
    case nowPlayingStart = "now_playing_start"
    case nowPlayingUpdate = "now_playing_update"
    case voip
    case pushToTalk = "pushtotalk"
    case fileProvider = "fileprovider"
    case location
    case widgets
    case controls
    case accessory
    case complication
    case mdm
}

public struct PushctlPushTarget: Decodable, Sendable, Equatable {
    public let id: String
    public let targetId: String
    public let type: PushctlPushTargetType

    private enum CodingKeys: String, CodingKey {
        case id
        case targetId = "target_id"
        case type
    }
}

public enum PushctlPushTargetError: LocalizedError, Sendable {
    case invalidTargetId
    case invalidIdentifier
    case appGroupNotConfigured

    public var errorDescription: String? {
        switch self {
        case .invalidTargetId: "Use 1–255 letters, digits, or URL-safe punctuation for a Pushctl target ID."
        case .invalidIdentifier: "A provider token is required to register a Pushctl push target."
        case .appGroupNotConfigured: "Enable the same App Group in both targets and initialize Pushctl in the containing app."
        }
    }
}

/// Registers provider tokens against the containing app's existing Pushctl installation.
public struct PushctlPushTargetRegistrar: Sendable {
    private let store: PushctlStore
    private let client: PushctlAPIClient

    /// Use the App Group passed to `Pushctl.initialize` in the containing app.
    public init(appGroupIdentifier: String) throws {
        try self.init(appGroupIdentifier: appGroupIdentifier, session: .shared)
    }

    init(appGroupIdentifier: String, session: URLSession) throws {
        guard let store = PushctlStore(sharedAppGroupIdentifier: appGroupIdentifier),
              let configuration = store.savedConfiguration(appGroupIdentifier: appGroupIdentifier) else {
            throw PushctlPushTargetError.appGroupNotConfigured
        }
        self.init(store: store, client: PushctlAPIClient(configuration: configuration, store: store, session: session))
    }

    init(store: PushctlStore, client: PushctlAPIClient) {
        self.store = store
        self.client = client
    }

    @discardableResult
    public func registerPushTarget(
        _ type: PushctlPushTargetType,
        targetId: String,
        identifier: Data
    ) async throws -> PushctlPushTarget {
        try await registerPushTarget(type, targetId: targetId, identifier: identifier.map { String(format: "%02x", $0) }.joined())
    }

    @discardableResult
    public func registerPushTarget(
        _ type: PushctlPushTargetType,
        targetId: String,
        identifier: String
    ) async throws -> PushctlPushTarget {
        guard store.isRegistered else { throw PushctlRegistrationError.notRegistered }
        return try await client.registerPushTarget(type: type, targetId: targetId, identifier: identifier)
    }

    public func removePushTarget(targetId: String) async throws {
        guard store.isRegistered else { throw PushctlRegistrationError.notRegistered }
        try await client.removePushTarget(targetId: targetId)
    }
}
