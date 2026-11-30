#if os(iOS)
import CryptoKit
import Foundation
@preconcurrency import UserNotifications

extension Pushctl {
    public func registerNotificationCategories(_ categories: Set<UNNotificationCategory>) async {
        await PushctlNotificationCategories.register(categories) {
            for category in categories {
                self.rememberNotificationActions(category: category.identifier, buttons: [])
            }
        }
    }

    public func registerNotificationCategory(
        identifier: String,
        buttons: [PushctlNotificationButton],
        customDismissAction: Bool = false
    ) async {
        await registerNotificationCategory(
            identifier: identifier,
            buttons: buttons,
            options: customDismissAction ? .customDismissAction : []
        )
    }

    public func registerNotificationCategory(
        identifier: String,
        buttons: [PushctlNotificationButton],
        options: UNNotificationCategoryOptions,
        intentIdentifiers: [String] = [],
        hiddenPreviewsBodyPlaceholder: String? = nil,
        categorySummaryFormat: String? = nil
    ) async {
        guard !identifier.isEmpty else { return }
        let category = PushctlNotificationCategories.makeCategory(
            identifier: identifier,
            buttons: buttons,
            options: options,
            intentIdentifiers: intentIdentifiers,
            hiddenPreviewsBodyPlaceholder: hiddenPreviewsBodyPlaceholder,
            categorySummaryFormat: categorySummaryFormat
        )
        await PushctlNotificationCategories.register([category]) {
            self.rememberNotificationActions(category: identifier, buttons: buttons)
        }
    }
}

@MainActor
enum PushctlNotificationCategories {
    private static var pendingRegistration: Task<Void, Never>?

    static func register(_ categories: Set<UNNotificationCategory>, onRegistration: (() -> Void)? = nil) async {
        guard !categories.isEmpty else { return }
        let previous = pendingRegistration
        let registration = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            let existing = await center.notificationCategories()
            guard !Task.isCancelled else { return }
            let identifiers = Set(categories.map(\.identifier))
            center.setNotificationCategories(existing.filter { !identifiers.contains($0.identifier) }.union(categories))
            onRegistration?()
        }
        pendingRegistration = registration
        await withTaskCancellationHandler {
            await registration.value
        } onCancel: {
            registration.cancel()
        }
    }

    static func registerDynamicCategory(for buttons: [PushctlNotificationButton]) async -> String? {
        guard !buttons.isEmpty else { return nil }
        let renderingFields = buttons.map { button in
            [button.id, button.text, button.icon, button.behavior.rawValue,
             button.input?.placeholder, button.input?.buttonText, String(button.input != nil),
             String(button.destructive), String(button.authenticationRequired)]
        }
        guard let encoded = try? JSONEncoder().encode(renderingFields) else { return nil }
        let hash = SHA256.hash(data: encoded).prefix(16).map { String(format: "%02x", $0) }.joined()
        let identifier = "pushctl.dynamic.\(hash)"
        let category = makeCategory(identifier: identifier, buttons: buttons, options: .customDismissAction)
        guard !category.actions.isEmpty else { return nil }
        await register([category])
        return identifier
    }

    static func makeCategory(
        identifier: String,
        buttons: [PushctlNotificationButton],
        options: UNNotificationCategoryOptions,
        intentIdentifiers: [String] = [],
        hiddenPreviewsBodyPlaceholder: String? = nil,
        categorySummaryFormat: String? = nil
    ) -> UNNotificationCategory {
        var actionIds: Set<String> = [UNNotificationDefaultActionIdentifier, UNNotificationDismissActionIdentifier]
        let actions = buttons.compactMap { button -> UNNotificationAction? in
            guard !button.id.isEmpty, !button.text.isEmpty, actionIds.insert(button.id).inserted else { return nil }
            var options: UNNotificationActionOptions = []
            if button.behavior == .open { options.insert(.foreground) }
            if button.destructive { options.insert(.destructive) }
            if button.authenticationRequired { options.insert(.authenticationRequired) }
            let icon = button.icon.map { name in
                name.hasPrefix("sf:")
                    ? UNNotificationActionIcon(systemImageName: String(name.dropFirst(3)))
                    : UNNotificationActionIcon(templateImageName: name)
            }
            if let input = button.input {
                return UNTextInputNotificationAction(
                    identifier: button.id,
                    title: button.text,
                    options: options,
                    icon: icon,
                    textInputButtonTitle: input.buttonText ?? button.text,
                    textInputPlaceholder: input.placeholder ?? ""
                )
            }
            return UNNotificationAction(identifier: button.id, title: button.text, options: options, icon: icon)
        }
        return UNNotificationCategory(
            identifier: identifier,
            actions: actions,
            intentIdentifiers: intentIdentifiers,
            hiddenPreviewsBodyPlaceholder: hiddenPreviewsBodyPlaceholder,
            categorySummaryFormat: categorySummaryFormat,
            options: options
        )
    }
}
#endif
