import Foundation
import XCTest
@testable import Pushctl

final class APIClientRegistrationTests: XCTestCase {
    override func tearDown() {
        URLProtocolStub.handler = nil
        super.tearDown()
    }

    func testRegistrationSendsInstallationToAPI() async throws {
        let requestExpectation = expectation(description: "registration request")
        URLProtocolStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertTrue(request.url?.path.contains("/installations/") == true)
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Pushctl-iOS/0.4.0")
            let body = try Self.jsonBody(request)
            let device = body["device"] as? [String: Any]
            XCTAssertEqual(device?["capabilities"] as? [String], ["notification_options_v1"])
            XCTAssertEqual(body["provider"] as? [String: String], ["type": "apns_token", "identifier": "apns-token"])
            XCTAssertNil(body["fcm_provider"])
            requestExpectation.fulfill()
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
        }

        try await makeClient().register(token: "apns-token")

        await fulfillment(of: [requestExpectation], timeout: 1)
    }

    @MainActor
    func testFCMTokenWaitsForAPNsAndTheProviderSurvivesRestartAndRemoval() async throws {
        let suite = "com.pushctl.tests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let token = expectation(description: "FCM token registered and restored")
        token.expectedFulfillmentCount = 2
        let removed = expectation(description: "explicit FCM removal registered and restored")
        removed.expectedFulfillmentCount = 2
        URLProtocolStub.handler = { request in
            if request.httpMethod == "PUT" {
                let body = try Self.jsonBody(request)
                XCTAssertEqual(body["provider"] as? [String: String], ["type": "apns_token", "identifier": "apns-token"])
                if body["fcm_provider"] is NSNull {
                    removed.fulfill()
                } else {
                    XCTAssertEqual(body["fcm_provider"] as? [String: String], ["type": "fcm_token", "identifier": "fcm-token"])
                    token.fulfill()
                }
            }
            return Self.respond(to: request)
        }

        let sdk = makeSDK(suite: suite)
        try await sdk.registerFCMToken("fcm-token")
        XCTAssertEqual(sdk.subscriptionState?.registrationStatus, .unregistered)
        try await sdk.register(token: "apns-token")

        let restarted = makeSDK(suite: suite)
        await fulfillment(of: [token], timeout: 3)
        try await restarted.unregisterFCM()
        XCTAssertEqual(restarted.subscriptionState?.isRegistered, true)
        let restartedAfterRemoval = makeSDK(suite: suite)
        await fulfillment(of: [removed], timeout: 3)
        XCTAssertEqual(restartedAfterRemoval.subscriptionState?.pushToken, "apns-token")
    }

    @MainActor
    func testOverlappingAPNsAndFCMChangesSynchronizeTheLatestPairInOrder() async throws {
        let suite = "com.pushctl.tests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let first = expectation(description: "first APNs and FCM identifiers are submitted")
        let mid = expectation(description: "new FID is submitted with the first APNs identifier")
        let last = expectation(description: "new FID is submitted with the new APNs identifier")
        let allowFirstCompletion = DispatchSemaphore(value: 0)
        URLProtocolStub.handler = { request in
            if request.httpMethod == "PUT" {
                let body = try Self.jsonBody(request)
                let apns = body["provider"] as? [String: String]
                let fcm = body["fcm_provider"] as? [String: String]
                switch (apns?["identifier"], fcm?["type"], fcm?["identifier"]) {
                case ("apns-first", "fcm_token", "fcm-first"):
                    first.fulfill()
                    XCTAssertEqual(allowFirstCompletion.wait(timeout: .now() + 3), .success)
                case ("apns-first", "fcm_fid", "fcm-fid"):
                    mid.fulfill()
                case ("apns-latest", "fcm_fid", "fcm-fid"):
                    last.fulfill()
                default:
                    XCTFail("Unexpected APNs and FCM registration body")
                }
            }
            return Self.respond(to: request)
        }

        let sdk = makeSDK(suite: suite)
        let store = PushctlStore(appGroupIdentifier: suite)
        try await sdk.registerFCMToken("fcm-first")
        let firstRegistration = Task { try await sdk.register(token: "apns-first") }
        await fulfillment(of: [first], timeout: 2)
        let fidRegistration = Task { try await sdk.registerFCMInstallationId("fcm-fid") }
        for _ in 0..<50 {
            if case .installationId = store.fcmRegistration { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let latestRegistration = Task { try await sdk.register(token: "apns-latest") }
        allowFirstCompletion.signal()
        try await firstRegistration.value
        try await fidRegistration.value
        try await latestRegistration.value
        await fulfillment(of: [mid, last], timeout: 2, enforceOrder: true)
        XCTAssertEqual(sdk.subscriptionState?.pushToken, "apns-latest")
        XCTAssertEqual(sdk.subscriptionState?.isRegistered, true)
    }

    @MainActor
    func testFCMRejectionKeepsAPNsRegistrationUsable() async throws {
        let suite = "com.pushctl.tests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let primaryOnly = expectation(description: "first FCM rejection retries APNs alone")
        let explicitRequest = expectation(description: "explicit FID update tries the secondary provider")
        URLProtocolStub.handler = { request in
            if request.httpMethod == "PUT" {
                let body = try Self.jsonBody(request)
                if let fcm = body["fcm_provider"] as? [String: String] {
                    if fcm["type"] == "fcm_fid" { explicitRequest.fulfill() }
                    return Self.respond(to: request, statusCode: 422)
                }
                primaryOnly.fulfill()
            }
            return Self.respond(to: request)
        }

        let sdk = makeSDK(suite: suite)
        try await sdk.registerFCMToken("fcm-token")
        try await sdk.register(token: "apns-token")
        try await sdk.waitForRegistration()
        do {
            try await sdk.registerFCMInstallationId("fcm-fid")
            XCTFail("Expected the explicit FCM request to return its validation error")
        } catch let error as PushctlAPIError {
            XCTAssertEqual(error.statusCode, 422)
        }
        XCTAssertEqual(sdk.subscriptionState?.isRegistered, true)
        await fulfillment(of: [primaryOnly, explicitRequest], timeout: 3, enforceOrder: true)
    }

    func testRegistrationPropagatesAPIErrors() async {
        URLProtocolStub.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
            return (response, Data("unavailable".utf8))
        }

        do {
            try await makeClient().register(token: "apns-token")
            XCTFail("Expected registration to throw")
        } catch let error as PushctlAPIError {
            XCTAssertEqual(error.statusCode, 503)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testRegistersAndRemovesSpecializedPushTargets() async throws {
        let registration = expectation(description: "target registration")
        let removal = expectation(description: "target removal")
        URLProtocolStub.handler = { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/push-targets/order-123") == true)
            switch request.httpMethod {
            case "PUT":
                let body = try Self.jsonBody(request)
                XCTAssertEqual(body["type"] as? String, "live_activity_update")
                XCTAssertEqual(body["identifier"] as? String, "5be7")
                registration.fulfill()
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(#"{"data":{"id":"target-server-id","type":"live_activity_update","target_id":"order-123"}}"#.utf8))
            case "DELETE":
                removal.fulfill()
                return (HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
            default:
                throw URLError(.badServerResponse)
            }
        }

        let client = makeClient()
        let target = try await client.registerPushTarget(type: .liveActivityUpdate, targetId: "order-123", identifier: "5be7")
        XCTAssertEqual(target.id, "target-server-id")
        XCTAssertEqual(target.targetId, "order-123")
        XCTAssertEqual(target.type, .liveActivityUpdate)
        try await client.removePushTarget(targetId: "order-123")
        await fulfillment(of: [registration, removal], timeout: 1, enforceOrder: true)
    }

    func testSharedRegistrarRegistersAndRotatesNowPlayingTokensForTheExistingInstallation() async throws {
        let suite = "com.pushctl.tests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = PushctlStore(appGroupIdentifier: suite)
        let installationId = store.installationId
        store.save(configuration: .init(
            applicationKey: "push_test_shared_key", apiURL: URL(string: "http://localhost/api/v1")!, appGroupIdentifier: suite
        ))
        store.isRegistered = true

        let start = expectation(description: "start token")
        let update = expectation(description: "session token")
        let rotation = expectation(description: "replaced session token")
        let removal = expectation(description: "ended session target removal")
        URLProtocolStub.handler = { request in
            let url = try XCTUnwrap(request.url)
            let targetId = url.lastPathComponent
            XCTAssertEqual(url.path, "/api/v1/installations/\(installationId)/push-targets/\(targetId)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer push_test_shared_key")
            if request.httpMethod == "DELETE" {
                XCTAssertEqual(targetId, "session-123")
                removal.fulfill()
                return (HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data())
            }

            XCTAssertEqual(request.httpMethod, "PUT")
            let body = try Self.jsonBody(request)
            let type = try XCTUnwrap(body["type"] as? String)
            switch (targetId, type, body["identifier"] as? String) {
            case ("media-start", "now_playing_start", "a801"): start.fulfill()
            case ("session-123", "now_playing_update", "12b4"): update.fulfill()
            case ("session-123", "now_playing_update", "21c4"): rotation.fulfill()
            default: XCTFail("Unexpected Now Playing target request \(body)")
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let payload = ["data": ["id": "server-\(targetId)", "type": type, "target_id": targetId]]
            return (response, try JSONSerialization.data(withJSONObject: payload))
        }

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [URLProtocolStub.self]
        let registrar = try PushctlPushTargetRegistrar(appGroupIdentifier: suite, session: URLSession(configuration: sessionConfiguration))
        let startTarget = try await registrar.registerPushTarget(.nowPlayingStart, targetId: "media-start", identifier: Data([0xa8, 0x01]))
        let updateTarget = try await registrar.registerPushTarget(.nowPlayingUpdate, targetId: "session-123", identifier: Data([0x12, 0xb4]))
        let rotatedTarget = try await registrar.registerPushTarget(.nowPlayingUpdate, targetId: "session-123", identifier: Data([0x21, 0xc4]))

        XCTAssertEqual(startTarget.type, .nowPlayingStart)
        XCTAssertEqual(updateTarget.type, .nowPlayingUpdate)
        XCTAssertEqual(rotatedTarget, updateTarget)
        try await registrar.removePushTarget(targetId: "session-123")
        await fulfillment(of: [start, update, rotation, removal], timeout: 1, enforceOrder: true)
    }

    func testSharedRegistrarRequiresAnAppGroupConfigurationAndConfirmedRegistration() async throws {
        let suite = "com.pushctl.tests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        XCTAssertThrowsError(try PushctlPushTargetRegistrar(appGroupIdentifier: suite)) { error in
            guard case PushctlPushTargetError.appGroupNotConfigured = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        let store = PushctlStore(appGroupIdentifier: suite)
        store.save(configuration: .init(
            applicationKey: "push_test_shared_key", apiURL: URL(string: "http://localhost/api/v1")!, appGroupIdentifier: suite
        ))
        let registrar = try PushctlPushTargetRegistrar(appGroupIdentifier: suite)
        do {
            try await registrar.registerPushTarget(.nowPlayingUpdate, targetId: "session-123", identifier: Data([1]))
            XCTFail("Expected an unregistered installation to be rejected")
        } catch PushctlRegistrationError.notRegistered {
            return
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testRejectsAProviderTargetIdThatCannotBeUsedAsAPathSegment() async {
        do {
            _ = try await makeClient().registerPushTarget(type: .voip, targetId: "parent/call", identifier: "123")
            XCTFail("Expected invalid target ID to throw")
        } catch PushctlPushTargetError.invalidTargetId {
            return
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private static func jsonBody(_ request: URLRequest) throws -> [String: Any] {
        if let body = request.httpBody {
            return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(contentsOf: buffer.prefix(read))
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func makeClient() -> PushctlAPIClient {
        let suite = "com.pushctl.tests.\(UUID().uuidString)"
        let store = PushctlStore(appGroupIdentifier: suite)
        return PushctlAPIClient(
            configuration: PushctlConfiguration(
                applicationKey: "push_test_key",
                apiURL: URL(string: "http://localhost/api/v1")!,
                appGroupIdentifier: suite
            ),
            store: store,
            session: makeSession()
        )
    }

    @MainActor
    private func makeSDK(suite: String) -> Pushctl {
        let sdk = Pushctl(session: makeSession())
        let restoreInstallation = sdk.prepareInstallation(PushctlConfiguration(
            applicationKey: "push_test_key", apiURL: URL(string: "http://localhost/api/v1")!, appGroupIdentifier: suite
        ))
        Task { await restoreInstallation() }
        return sdk
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    private static func respond(to request: URLRequest, statusCode: Int = 200) -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!, Data())
    }
}

private final class URLProtocolStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
