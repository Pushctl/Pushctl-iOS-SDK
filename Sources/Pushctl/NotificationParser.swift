import Foundation

enum PushctlNotificationParser {
    static func parse(_ userInfo: [AnyHashable: Any]) -> PushctlNotification? {
        guard let metadata = userInfo["_push"] as? [String: Any],
              let notificationId = metadata["notification_id"] as? String,
              let deliveryId = metadata["delivery_id"] as? String,
              !notificationId.isEmpty,
              !deliveryId.isEmpty else {
            return nil
        }

        let aps = userInfo["aps"] as? [String: Any]
        let alert = aps?["alert"] as? [String: Any]
        var data: [String: String] = [:]
        let reserved = Set(["_push", "aps", "image_url", "action_url"])

        for (key, value) in userInfo where !reserved.contains(String(describing: key)) {
            if let string = value as? String {
                data[String(describing: key)] = string
            } else if JSONSerialization.isValidJSONObject(["value": value]),
                      let encoded = try? JSONSerialization.data(withJSONObject: value),
                      let string = String(data: encoded, encoding: .utf8) {
                data[String(describing: key)] = string
            }
        }

        return PushctlNotification(
            notificationId: notificationId,
            deliveryId: deliveryId,
            title: alert?["title"] as? String,
            body: alert?["body"] as? String,
            imageURL: (userInfo["image_url"] as? String).flatMap(URL.init(string:)),
            actionURL: (userInfo["action_url"] as? String).flatMap(URL.init(string:)),
            data: data
        )
    }
}
