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
            let device = try Self.jsonBody(request)["device"] as? [String: Any]
            XCTAssertEqual(device?["capabilities"] as? [String], ["notification_options_v1"])
            requestExpectation.fulfill()
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
        }

        try await makeClient().register(token: "apns-token")

        await fulfillment(of: [requestExpectation], timeout: 1)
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
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [URLProtocolStub.self]
        let suite = "com.pushctl.tests.\(UUID().uuidString)"
        let store = PushctlStore(appGroupIdentifier: suite)
        return PushctlAPIClient(
            configuration: PushctlConfiguration(
                applicationKey: "push_test_key",
                apiURL: URL(string: "http://localhost/api/v1")!,
                appGroupIdentifier: suite
            ),
            store: store,
            session: URLSession(configuration: sessionConfiguration)
        )
    }
}

private final class URLProtocolStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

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
