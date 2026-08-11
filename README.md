# Pushctl iOS SDK

Native APNs registration, identity, notification callbacks, and delivery analytics for iOS 15+.

Create a **Client** token in Pushctl for the mobile app. Never embed a Full or Server token.

## Install

GitHub does not provide a Swift package registry in GitHub Packages. The private GitHub repository and its semantic-version tags are the SwiftPM distribution channel.

In Xcode, add `https://github.com/Flowgistics/Pushctl-iOS-SDK.git` as a package dependency and select the `Pushctl` product. Xcode uses your configured GitHub account or SSH credentials to access the private repository.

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
```

Associate the installation with your signed-in user and handle opens:

```swift
Pushctl.shared.login(user.id)
Pushctl.shared.notificationOpened = { notification in
    notification.actionURL.map(router.open)
}

Pushctl.shared.logout()
```

## Confirmed delivery

For background `received` and `displayed` events, add a Notification Service Extension target:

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

Pushctl delivery event IDs are deterministic per installation, delivery, and event type. If the extension and app observe the same lifecycle transition, the API safely treats it as the same event.

For self-hosting, pass `apiURL: URL(string: "https://push.example.com/api/v1")!`.

## Releasing

Update `Pushctl.podspec` to the intended version, then push the matching semantic-version tag. The workflow tests both SwiftPM and the iOS build before creating a GitHub release:

```shell
git tag v0.1.0
git push origin v0.1.0
```
