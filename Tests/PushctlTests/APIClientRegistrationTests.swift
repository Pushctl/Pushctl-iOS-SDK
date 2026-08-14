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
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Pushctl-iOS/0.3.0")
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
