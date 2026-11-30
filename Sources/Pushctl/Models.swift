import Foundation

public enum PushctlPermission: String, Sendable {
    case unknown
    case notDetermined = "not_determined"
    case authorized
    case provisional
    case ephemeral
    case denied
}

public enum PushctlEventType: String, Sendable {
    case received
    case displayed
    case opened
    case dismissed
    case actioned
}

public enum PushctlRegistrationStatus: String, Sendable {
    case unregistered
    case registering
    case registered
    case failed
}

public enum PushctlRegistrationError: LocalizedError, Sendable {
    case notInitialized
    case notRegistered
    case invalidFCMIdentifier
    case timedOut
    case remoteNotifications(Error)

    public var errorDescription: String? {
        switch self {
        case .notInitialized:
            "Call Pushctl.initialize() first."
        case .notRegistered:
            "The installation has not been registered with Pushctl yet."
        case .invalidFCMIdentifier:
            "Provide the FCM token or Firebase installation ID returned by Firebase Messaging."
        case .timedOut:
            "Timed out waiting for an APNs token and confirmed Pushctl registration. Verify that the AppDelegate forwards the APNs registration callbacks."
        case let .remoteNotifications(error):
            "APNs registration failed: \(error.localizedDescription)"
        }
    }
}

enum PushctlFCMRegistration: Codable, Sendable {
    case token(String)
    case installationId(String)
    case removed

    var requestValue: Any {
        switch self {
        case let .token(identifier): ["type": "fcm_token", "identifier": identifier]
        case let .installationId(identifier): ["type": "fcm_fid", "identifier": identifier]
        case .removed: NSNull()
        }
    }
}

#if os(iOS)
public enum PushctlRemoteNotificationPhase: Sendable {
    case foreground
    case background
    case response
}
#endif

public struct PushctlNotification: Sendable, Equatable {
    public let notificationId: String
    public let deliveryId: String
    public let title: String?
    public let subtitle: String?
    public let body: String?
    public let imageURL: URL?
    public let actionURL: URL?
    public let data: [String: String]
    public let customData: [String: PushctlJSONValue]
    public let apns: [String: PushctlJSONValue]
    public let threadIdentifier: String?
    public let categoryIdentifier: String?
    public let targetContentIdentifier: String?
    public let interruptionLevel: PushctlInterruptionLevel?
    public let relevanceScore: Double?
    public let badge: Int?
    public let buttons: [PushctlNotificationButton]
    public let attachments: [PushctlNotificationAttachment]
    public let isBackground: Bool
    public let allowsBackgroundDelivery: Bool
}

public enum PushctlInterruptionLevel: String, Sendable {
    case passive
    case active
    case timeSensitive = "time-sensitive"
    case critical
}

public enum PushctlNotificationActionBehavior: String, Codable, Sendable {
    case open
    case background
}

public struct PushctlNotificationInput: Codable, Sendable, Equatable {
    public let placeholder: String?
    public let buttonText: String?

    public init(placeholder: String? = nil, buttonText: String? = nil) {
        self.placeholder = placeholder
        self.buttonText = buttonText
    }

    private enum CodingKeys: String, CodingKey {
        case placeholder
        case buttonText = "button_text"
    }
}

public struct PushctlNotificationButton: Sendable, Equatable {
    public let id: String
    public let text: String
    public let icon: String?
    public let url: URL?
    public let behavior: PushctlNotificationActionBehavior
    public let input: PushctlNotificationInput?
    public let destructive: Bool
    public let authenticationRequired: Bool

    public init(
        id: String,
        text: String,
        icon: String? = nil,
        url: URL? = nil,
        behavior: PushctlNotificationActionBehavior = .open,
        input: PushctlNotificationInput? = nil,
        destructive: Bool = false,
        authenticationRequired: Bool = false
    ) {
        self.id = id
        self.text = text
        self.icon = icon
        self.url = url
        self.behavior = behavior
        self.input = input
        self.destructive = destructive
        self.authenticationRequired = authenticationRequired
    }
}

public struct PushctlNotificationAttachment: Sendable, Equatable {
    public let url: URL
    public let id: String?
    public let typeHint: String?
    public let thumbnailHidden: Bool?
    public let thumbnailTime: Double?
    public let thumbnailClippingRect: PushctlAttachmentThumbnailRect?

    public init(
        url: URL,
        id: String? = nil,
        typeHint: String? = nil,
        thumbnailHidden: Bool? = nil,
        thumbnailTime: Double? = nil,
        thumbnailClippingRect: PushctlAttachmentThumbnailRect? = nil
    ) {
        self.url = url
        self.id = id
        self.typeHint = typeHint
        self.thumbnailHidden = thumbnailHidden
        self.thumbnailTime = thumbnailTime
        self.thumbnailClippingRect = thumbnailClippingRect
    }
}

public struct PushctlAttachmentThumbnailRect: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct PushctlNotificationActionEvent: Sendable, Equatable {
    public let notification: PushctlNotification
    public let actionId: String
    public let inputText: String?
    public let actionURL: URL?
    public let opensApp: Bool?
}

public enum PushctlJSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case array([Self])
    case object([String: Self])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([Self].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: Self].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .integer(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }
}

public struct PushctlSubscriptionState: Sendable, Equatable {
    public let installationId: String
    public let externalUserId: String?
    public let permission: PushctlPermission
    public let pushToken: String?
    public let registrationStatus: PushctlRegistrationStatus
    public let registrationError: String?

    public var isRegistered: Bool {
        registrationStatus == .registered
    }
}

public struct PushctlConfiguration: Sendable {
    public let applicationKey: String
    public let apiURL: URL
    public let appGroupIdentifier: String?

    public init(
        applicationKey: String,
        apiURL: URL = URL(string: "https://pushctl.com/api/v1")!,
        appGroupIdentifier: String? = nil
    ) {
        precondition(!applicationKey.isEmpty, "applicationKey must not be empty")
        precondition(apiURL.scheme == "https" || apiURL.host == "localhost" || apiURL.host?.hasSuffix(".test") == true, "apiURL must use HTTPS outside local development")
        self.applicationKey = applicationKey
        self.apiURL = apiURL
        self.appGroupIdentifier = appGroupIdentifier
    }
}

public struct PushctlAPIError: LocalizedError, Sendable {
    public let statusCode: Int
    public let response: String

    public var errorDescription: String? {
        "Pushctl API request failed with HTTP \(statusCode)\(response.isEmpty ? "" : ": \(response)")"
    }
}
