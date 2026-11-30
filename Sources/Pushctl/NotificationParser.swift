import Foundation

#if os(iOS)
@preconcurrency import UserNotifications
#endif

enum PushctlNotificationParser {
    static func parse(_ userInfo: [AnyHashable: Any]) -> PushctlNotification? {
        parse(userInfo, presentation: nil)
    }

    static func firebaseImageURL(in userInfo: [AnyHashable: Any]) -> URL? {
        let options = userInfo["fcm_options"] as? [String: Any]
        return remoteAttachmentURL(options?["image"])
    }

#if os(iOS)
    static func parse(_ content: UNNotificationContent) -> PushctlNotification? {
        let interruptionLevel: PushctlInterruptionLevel? = switch content.interruptionLevel {
        case .passive: .passive
        case .active: .active
        case .timeSensitive: .timeSensitive
        case .critical: .critical
        @unknown default: nil
        }
        return parse(content.userInfo, presentation: Presentation(
            title: content.title,
            subtitle: content.subtitle,
            body: content.body,
            threadIdentifier: content.threadIdentifier,
            categoryIdentifier: content.categoryIdentifier,
            targetContentIdentifier: content.targetContentIdentifier,
            interruptionLevel: interruptionLevel,
            relevanceScore: content.relevanceScore,
            badge: content.badge?.intValue
        ))
    }
#endif

    private static func parse(
        _ userInfo: [AnyHashable: Any],
        presentation: Presentation?
    ) -> PushctlNotification? {
        guard let metadata = userInfo["_push"] as? [String: Any],
              let notificationId = nonemptyString(metadata["notification_id"]),
              let deliveryId = nonemptyString(metadata["delivery_id"]) else {
            return nil
        }

        let aps = userInfo["aps"] as? [String: Any] ?? [:]
        let alert = aps["alert"] as? [String: Any] ?? [:]
        let options = userInfo["_push_options"] as? [String: Any] ?? [:]
        let data = customData(in: userInfo)
        let backgroundFlag = options["background"] as? Bool ?? false
        let allowsBackgroundDelivery = aps["content-available"] as? Int == 1 || backgroundFlag
        let hasVisibleContent = ["alert", "sound", "badge"].contains { aps[$0] != nil }

        return PushctlNotification(
            notificationId: notificationId,
            deliveryId: deliveryId,
            title: presentation.map { nonemptyString($0.title) } ?? nonemptyString(alert["title"]),
            subtitle: presentation.map { nonemptyString($0.subtitle) } ?? nonemptyString(alert["subtitle"]),
            body: presentation.map { nonemptyString($0.body) } ?? (nonemptyString(alert["body"]) ?? nonemptyString(aps["alert"])),
            imageURL: firebaseImageURL(in: userInfo) ?? absoluteURL(userInfo["image_url"]),
            actionURL: absoluteURL(userInfo["action_url"]),
            data: data.strings,
            customData: data.json,
            apns: jsonValue(aps).objectValue ?? [:],
            threadIdentifier: presentation.map { nonemptyString($0.threadIdentifier) } ?? nonemptyString(aps["thread-id"]),
            categoryIdentifier: presentation.map { nonemptyString($0.categoryIdentifier) } ?? nonemptyString(aps["category"]),
            targetContentIdentifier: presentation.map { nonemptyString($0.targetContentIdentifier) } ?? nonemptyString(aps["target-content-id"]),
            interruptionLevel: presentation?.interruptionLevel ?? nonemptyString(aps["interruption-level"]).flatMap(PushctlInterruptionLevel.init(rawValue:)),
            relevanceScore: presentation?.relevanceScore ?? (aps["relevance-score"] as? Double),
            badge: presentation.map(\.badge) ?? (aps["badge"] as? Int),
            buttons: buttons(in: options),
            attachments: attachments(in: options),
            isBackground: allowsBackgroundDelivery && !hasVisibleContent,
            allowsBackgroundDelivery: allowsBackgroundDelivery
        )
    }

    private static func customData(in userInfo: [AnyHashable: Any]) -> (strings: [String: String], json: [String: PushctlJSONValue]) {
        let reserved: Set = ["_push", "_push_options", "aps", "image_url", "action_url"]
        var strings: [String: String] = [:]
        var json: [String: PushctlJSONValue] = [:]
        for (key, value) in userInfo {
            guard let key = key as? String, !reserved.contains(key) else { continue }
            if let value = value as? String {
                strings[key] = value
                json[key] = .string(value)
            } else if let encoded = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
                      let decoded = try? JSONDecoder().decode(PushctlJSONValue.self, from: encoded) {
                strings[key] = String(decoding: encoded, as: UTF8.self)
                json[key] = decoded
            }
        }
        return (strings, json)
    }

    private static func jsonValue(_ object: [String: Any]) -> PushctlJSONValue {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let value = try? JSONDecoder().decode(PushctlJSONValue.self, from: data) else { return .null }
        return value
    }

    private static func buttons(in options: [String: Any]) -> [PushctlNotificationButton] {
        var ids: Set<String> = []
        return (options["buttons"] as? [[String: Any]] ?? []).compactMap { button in
            guard let id = nonemptyString(button["id"]),
                  let text = nonemptyString(button["text"]),
                  ids.insert(id).inserted else { return nil }
            let input = (button["input"] as? [String: Any]).map {
                PushctlNotificationInput(placeholder: $0["placeholder"] as? String, buttonText: $0["button_text"] as? String)
            }
            return PushctlNotificationButton(
                id: id,
                text: text,
                icon: nonemptyString(button["icon"]),
                url: absoluteURL(button["url"]),
                behavior: nonemptyString(button["behavior"]).flatMap(PushctlNotificationActionBehavior.init(rawValue:)) ?? .open,
                input: input,
                destructive: button["destructive"] as? Bool ?? false,
                authenticationRequired: button["authentication_required"] as? Bool ?? false
            )
        }
    }

    private static func attachments(in options: [String: Any]) -> [PushctlNotificationAttachment] {
        (options["attachments"] as? [[String: Any]] ?? []).compactMap { attachment in
            guard let url = remoteAttachmentURL(attachment["url"]) else { return nil }
            return PushctlNotificationAttachment(
                url: url,
                id: nonemptyString(attachment["id"]),
                typeHint: nonemptyString(attachment["type_hint"]),
                thumbnailHidden: attachment["thumbnail_hidden"] as? Bool,
                thumbnailTime: (attachment["thumbnail_time"] as? Double).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
                thumbnailClippingRect: clippingRect(attachment["thumbnail_clipping_rect"])
            )
        }
    }

    static func remoteAttachmentURL(_ value: Any?) -> URL? {
        guard let url = absoluteURL(value),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func clippingRect(_ value: Any?) -> PushctlAttachmentThumbnailRect? {
        guard let rect = value as? [String: Double],
              let x = rect["x"], let y = rect["y"], let width = rect["width"], let height = rect["height"],
              (0...1).contains(x), (0...1).contains(y), width > 0, height > 0,
              x + width <= 1, y + height <= 1 else { return nil }
        return PushctlAttachmentThumbnailRect(x: x, y: y, width: width, height: height)
    }

    private static func absoluteURL(_ value: Any?) -> URL? {
        guard let raw = nonemptyString(value), let url = URL(string: raw), url.scheme != nil else { return nil }
        return url
    }

    private static func nonemptyString(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        return value
    }

    private struct Presentation {
        let title: String
        let subtitle: String
        let body: String
        let threadIdentifier: String
        let categoryIdentifier: String
        let targetContentIdentifier: String?
        let interruptionLevel: PushctlInterruptionLevel?
        let relevanceScore: Double
        let badge: Int?
    }
}

private extension PushctlJSONValue {
    var objectValue: [String: Self]? {
        guard case let .object(value) = self else { return nil }
        return value
    }
}
