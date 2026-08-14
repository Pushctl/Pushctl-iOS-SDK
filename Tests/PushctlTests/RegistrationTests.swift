import XCTest
@testable import Pushctl

final class RegistrationTests: XCTestCase {
    func testRegistrationStateReportsConfirmedReadiness() {
        let state = PushctlSubscriptionState(
            installationId: "installation-1",
            externalUserId: "user-1",
            permission: .authorized,
            pushToken: "token",
            registrationStatus: .registered,
            registrationError: nil
        )

        XCTAssertTrue(state.isRegistered)
    }

    func testRegistrationTimeoutExplainsAppDelegateForwarding() {
        let message = PushctlRegistrationError.timedOut.localizedDescription

        XCTAssertTrue(message.contains("AppDelegate"))
        XCTAssertTrue(message.contains("APNs token"))
    }
}
