# Pushctl iOS SDK

Native APNs registration, identity, notification callbacks, and delivery analytics for iOS 15+.

Create a **Client** token in Pushctl for the mobile app. Never embed a Full or Server token.

## Install

In Xcode, add `https://github.com/Pushctl/Pushctl-iOS-SDK.git` as a package dependency, select a version from `0.4.0`, and add the `Pushctl` product to your app target.

With CocoaPods, add the public pod and install it:

```ruby
pod 'Pushctl', '~> 0.4.0'
```

```shell
pod install
```

Then initialize once in your app:

```swift
import Pushctl

@main
struct ExampleApp: App {
    init() {
        Pushctl.initialize(applicationKey: "push_live_your_mobile_key")
    }
}
```

Request notification permission at an appropriate point in your UI:

```swift
let granted = try await Pushctl.shared.requestPermission()
```

Forward the APNs device token from your app delegate:

```swift
func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
) {
    Pushctl.shared.setDeviceToken(deviceToken)
}

func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
) {
    Pushctl.shared.reportRemoteNotificationRegistrationFailure(error)
}
```

Wait for the APNs token to be confirmed by the Pushctl API before disabling another notification provider. This throws on APNs/API failure or when no token arrives before the timeout:

```swift
try await Pushctl.shared.waitForRegistration()
```

`subscriptionState.isRegistered` is only `true` after a successful server registration. You can also observe registration changes:

```swift
Pushctl.shared.subscriptionRegistered = { state in
    print("Pushctl ready: \(state.installationId)")
}
Pushctl.shared.registrationFailed = { error in
    logger.error("Pushctl registration failed: \(error)")
}
```

Associate the confirmed installation with your signed-in user and handle opens. Login and logout now finish only after the API accepts the change and propagate errors to the caller:

```swift
try await Pushctl.shared.login(user.id)
Pushctl.shared.notificationOpened = { notification in
    notification.actionURL.map(router.open)
}

try await Pushctl.shared.logout()
```

## Actions and foreground presentation

Register handlers during app launch so iOS can deliver an action while the app is in the background. A tap on the notification body still invokes `notificationOpened`. Buttons invoke `notificationAction` with their stable ID, optional URL, and any inline reply text.

```swift
Pushctl.shared.notificationAction = { event in
    if event.actionId == "view_order", let url = event.actionURL {
        router.open(url)
    }
}

Pushctl.shared.notificationActionHandler = { event in
    if event.actionId == "mark_picked_up" {
        await orders.markPickedUp(from: event.notification.data)
    }
}

await Pushctl.shared.registerNotificationCategory(
    identifier: "ORDER_READY",
    buttons: [
        PushctlNotificationButton(id: "view_order", text: "View order"),
        PushctlNotificationButton(id: "mark_picked_up", text: "Mark picked up", behavior: .background),
        PushctlNotificationButton(id: "reply", text: "Reply", input: .init(placeholder: "Write a reply", buttonText: "Send")),
    ]
)
```

Select `ORDER_READY` as the iOS category when sending. `registerNotificationCategories` also accepts app-defined `UNNotificationCategory` values, including native category options. On iOS 15+, use `sf:cart` for an SF Symbol icon or use a bundled image name. The SDK stores configured button URLs so they are available when a tap launches a terminated app. Open and action events buffer in memory until the corresponding listener is attached. Pushctl reports the action ID in delivery analytics. Reply text is only available to your app callbacks.

Use `notificationPresentationOptions` to choose native foreground presentation options, or return `[]` to suppress foreground presentation. `PushctlNotification` includes the system-resolved title, subtitle, body, badge, and grouping fields. `customData` retains JSON types and `apns` exposes the `aps` dictionary. The existing `data` string map remains available.

## Silent background notifications

Enable **Background Modes → Remote notifications** in the app target. Forward the system callback to Pushctl and use `backgroundNotificationHandler` to perform a native fetch. Pure background delivery is best effort and depends on iOS scheduling.

```swift
func application(
    _ application: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable: Any]
) async -> UIBackgroundFetchResult {
    await Pushctl.shared.handleRemoteNotification(userInfo)
}
```

## Rich media and delivery events

Add a Notification Service Extension target to download image, audio, or video attachments and add per-message buttons before iOS displays an alert:

```swift
import Pushctl

final class NotificationService: PushctlNotificationServiceExtension {}
```

Enable one App Group for both the app and extension. Pass it while initializing and add the same value to the extension's `Info.plist` as `PushctlAppGroupIdentifier`:

```swift
Pushctl.initialize(
    applicationKey: "push_live_your_mobile_key",
    appGroupIdentifier: "group.com.example.app.pushctl"
)
```

The extension runs on mutable alert payloads and returns the alert even if a download fails. An explicit iOS category keeps its app-registered actions. Without a category, the extension registers the per-message actions and leaves the app's other categories in place. A subclass can override `customizeNotification` to make additional native content changes.

The App Group lets the extension share Pushctl registration and report `received` and `displayed` delivery events. The SDK reports when it hands off content for presentation. Lifecycle event IDs are deterministic per installation, delivery, and event type so the API can combine app and extension observations. Separate user action taps have separate event IDs.

## Live Activities and other APNs targets

Configure ActivityKit and a Widget Extension in your app. On iOS 16.1+, start the token observer during app launch, including background launches. Supply a push-to-start target ID to upload that token on iOS 17.2 and later.

```swift
let observation = Pushctl.shared.observeLiveActivities(
    of: PickupAttributes.self,
    pushToStartTargetId: "pickup-start",
    onRegistration: { target in
        print("Registered Pushctl target \(target.id)")
    }
)
```

Keep the task and cancel it when observation should stop. The SDK registers current and rotated activity tokens and removes an update target when its observed activity ends or is dismissed. Use `observeLiveActivity` to associate an individual activity with a custom target ID.

For other supported APNs capabilities, forward tokens from the corresponding native framework using `registerPushTarget(_:targetId:identifier:)`. Forward replacements with the same target ID and call `removePushTarget(targetId:)` when the capability invalidates the token. APNs entitlements, extensions, and app-specific callbacks are still configured in the app.

For self-hosting, pass `apiURL: URL(string: "https://push.example.com/api/v1")!`.

## Now Playing remote sessions

On iOS 27 and later, use `.nowPlayingStart` for the app's push-to-start token and `.nowPlayingUpdate` for each session's update and end token. Build the native app and its remote media extension with the iOS 27 SDK. See [Apple's remote media session guide](https://developer.apple.com/documentation/nowplaying/publishing-remote-media-sessions) for the extension, session attributes, and playback commands.

In the containing app, initialize Pushctl with the App Group shared by the app and the remote media extension. After the app has registered its installation, run this observer with your `RemoteMediaSessionAttributes` type.

```swift
import NowPlaying
import Pushctl

@available(iOS 27, *)
@MainActor
func observeNowPlayingStartTokens<Attributes: RemoteMediaSessionAttributes>(
    for _: Attributes.Type,
    targetId: String,
    onRegistration: (PushctlPushTarget) -> Void
) async throws {
    let pushctl = Pushctl.shared
    try await pushctl.waitForRegistration()
    let updates = RemoteMediaSession<Attributes>.pushToStartTokenUpdates

    if let token = RemoteMediaSession<Attributes>.pushToStartToken {
        onRegistration(try await pushctl.registerPushTarget(.nowPlayingStart, targetId: targetId, identifier: token))
    }
    for await token in updates {
        try Task.checkCancellation()
        onRegistration(try await pushctl.registerPushTarget(.nowPlayingStart, targetId: targetId, identifier: token))
    }
}
```

From the remote media extension, use the shared installation to register the current session token and its replacements. The registrar reads app configuration and registration from the App Group and works in an extension process.

```swift
import NowPlaying
import Pushctl

@available(iOS 27, *)
@MainActor
func observeNowPlayingUpdateTokens<Session: RemoteMediaSessionRepresentable>(
    for session: Session,
    targetId: String,
    onRegistration: (PushctlPushTarget) -> Void
) async throws {
    let registrar = try PushctlPushTargetRegistrar(appGroupIdentifier: "group.com.example.app.pushctl")
    let updates = session.pushTokenUpdates

    if let token = session.pushToken {
        onRegistration(try await registrar.registerPushTarget(.nowPlayingUpdate, targetId: targetId, identifier: token))
    }
    for await token in updates {
        try Task.checkCancellation()
        onRegistration(try await registrar.registerPushTarget(.nowPlayingUpdate, targetId: targetId, identifier: token))
    }
}
```

Keep the observation tasks while they are needed. Handle registration errors so observation can restart and send the latest token. Choose stable URL-safe target IDs for each start stream and each active session. Store the returned `PushctlPushTarget.id` on your server to address the registered target. When a session ends, cancel its observer, await its completion, and call the registrar's `removePushTarget(targetId:)` for that session.

Apple lists an [iOS 27 issue with Now Playing token environments](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes) for which both token types use production APNs even with the development entitlement. Use the production APNs environment when testing on affected versions.

## Releasing

Update `Pushctl.podspec` and the SDK version metadata to the intended version, then push the matching semantic-version tag. The workflow tests SwiftPM, the iOS build, and the podspec; it publishes to CocoaPods when `COCOAPODS_TRUNK_TOKEN` is configured.

```shell
git tag v0.4.0
git push origin v0.4.0
```
