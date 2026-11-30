import Foundation

public enum PushctlPushTargetType: String, Codable, Sendable {
    case liveActivityStart = "live_activity_start"
    case liveActivityUpdate = "live_activity_update"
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

    public var errorDescription: String? {
        switch self {
        case .invalidTargetId: "Use 1–255 letters, digits, or URL-safe punctuation for a Pushctl target ID."
        case .invalidIdentifier: "A provider token is required to register a Pushctl push target."
        }
    }
}
