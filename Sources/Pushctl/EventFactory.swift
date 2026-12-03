import CryptoKit
import Foundation

enum PushctlEventFactory {
    static func make(
        type: PushctlEventType,
        notification: PushctlNotification,
        store: PushctlStore,
        actionId: String? = nil
    ) -> [String: Any] {
        var metadata = ["sdk": "ios", "sdk_version": "0.5.0"]
        if let actionId { metadata["action_id"] = actionId }
        return [
            "event_id": type == .actioned ? UUID().uuidString.lowercased() : deterministicUUID("\(store.installationId):\(notification.deliveryId):\(type.rawValue)"),
            "delivery_id": notification.deliveryId,
            "installation_id": store.installationId,
            "type": type.rawValue,
            "occurred_at": dateFormatter.string(from: Date()),
            "metadata": metadata,
        ]
    }

    private static func deterministicUUID(_ value: String) -> String {
        var bytes = Array(Insecure.MD5.hash(data: Data(value.utf8)))
        bytes[6] = (bytes[6] & 0x0f) | 0x30
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return String(format: "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x", arguments: bytes)
    }

    private static var dateFormatter: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }
}
