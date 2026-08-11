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
}

public struct PushctlNotification: Sendable, Equatable {
    public let notificationId: String
    public let deliveryId: String
    public let title: String?
    public let body: String?
    public let imageURL: URL?
    public let actionURL: URL?
    public let data: [String: String]
}

public struct PushctlSubscriptionState: Sendable, Equatable {
    public let installationId: String
    public let externalUserId: String?
    public let permission: PushctlPermission
    public let pushToken: String?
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
