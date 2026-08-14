# Pushctl iOS SDK

Native APNs registration, identity, notification callbacks, and delivery analytics for iOS 15+.

Create a **Client** token in Pushctl for the mobile app. Never embed a Full or Server token.

## Install

In Xcode, add `https://github.com/Pushctl/Pushctl-iOS-SDK.git` as a package dependency, select a version from `0.3.0`, and add the `Pushctl` product to your app target.

With CocoaPods, add the public pod and install it:

```ruby
pod 'Pushctl', '~> 0.3.0'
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

Update `Pushctl.podspec` and the SDK version metadata to the intended version, then push the matching semantic-version tag. The workflow tests SwiftPM, the iOS build, and the podspec; it publishes to CocoaPods when `COCOAPODS_TRUNK_TOKEN` is configured.

```shell
git tag v0.3.0
git push origin v0.3.0
```
