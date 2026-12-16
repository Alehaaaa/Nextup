import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import NextupKit

final class TraktAuthTests: XCTestCase {
    func testConcurrentHomeRequestsRefreshOnce() async throws {
        let client = makeClient { path in
            XCTAssertEqual(path, "auth.trakt.tv/oauth/token")
            return (200, #"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":604800}"#)
        }
        client.session = expiredSession()
        let tokens = try await withThrowingTaskGroup(of: String?.self, returning: [String?].self) { group in
            for _ in 0..<12 {
                group.addTask { try await client.headers()["Authorization"] }
            }
            var tokens: [String?] = []
            for try await token in group { tokens.append(token) }
            return tokens
        }
        XCTAssertEqual(tokens, Array(repeating: "Bearer new-access", count: 12))
        XCTAssertEqual(client.session?.refreshToken, "new-refresh")
        XCTAssertEqual(TraktStub.state.requests, ["auth.trakt.tv/oauth/token"])
    }

    func testRejectedSessionStopsRetriesAndPublicHomeStillLoads() async throws {
        let client = makeClient { _ in
            (400, #"{"error":"invalid_grant","error_description":"session not found"}"#)
        }
        let expired = expiredSession()
        client.session = expired
        let first = try await client.requestHeaders(auth: false)
        XCTAssertNil(first["Authorization"])
        XCTAssertNotNil(first["trakt-api-key"])
        XCTAssertTrue(client.requiresReauthorization)
        XCTAssertFalse(client.isSignedIn)
        XCTAssertEqual(client.session, expired, "Keep synced credentials and other devices unchanged.")
        for _ in 0..<3 {
            do {
                _ = try await client.headers()
                XCTFail("Private data must require a fresh connection.")
            } catch TraktAuthorizationError.reconnectRequired {}
        }
        XCTAssertEqual(TraktStub.state.requests.count, 1)
        client.session = TraktSession(accessToken: "connected", refreshToken: "different",
                                      expiresAt: Date().addingTimeInterval(604800))
        let headers = try await client.headers()
        XCTAssertEqual(headers["Authorization"], "Bearer connected")
        XCTAssertFalse(client.requiresReauthorization)
    }

    func testTransientServiceFailureDoesNotDisconnectAccount() async throws {
        let client = makeClient { _ in (503, "{}") }
        client.session = expiredSession()
        do {
            _ = try await client.headers()
            XCTFail("Expected a transient service error.")
        } catch HTTPError.status(503, _) {}
        XCTAssertTrue(client.isSignedIn)
        XCTAssertFalse(client.requiresReauthorization)
    }

    func testDeviceSignInUsesAuthHostAndDoesNotMaskClientErrors() async throws {
        let client = makeClient { path in
            switch path {
            case "auth.trakt.tv/oauth/device/code":
                return (200, #"{"device_code":"test","user_code":"ABC123","verification_url":"https://auth.trakt.tv/activate","expires_in":600,"interval":5}"#)
            case "auth.trakt.tv/oauth/device/token":
                return (400, #"{"error":"invalid_client"}"#)
            default: return (404, "{}")
            }
        }
        let code = try await client.requestDeviceCode()
        XCTAssertEqual(code.user_code, "ABC123")
        do {
            _ = try await client.poll(deviceCode: code.device_code)
            XCTFail("An invalid client is not a pending authorization.")
        } catch HTTPError.status(400, _) {}
        XCTAssertEqual(TraktStub.state.requests, ["auth.trakt.tv/oauth/device/code", "auth.trakt.tv/oauth/device/token"])
    }

    func testApprovedCodeDoesNotReportConnectedWhenStorageFails() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TraktStub.self]
        TraktStub.state.reset { _ in
            (200, #"{"access_token":"test-access","refresh_token":"test-refresh","expires_in":604800}"#)
        }
        let client = TraktClient(secrets: UnwritableTraktStore(), http: HTTPClient(session: URLSession(configuration: config)))
        do {
            _ = try await client.poll(deviceCode: "test")
            XCTFail("An unsaved session must not report authorization.")
        } catch TraktAuthorizationError.couldNotSaveSession {}
        XCTAssertFalse(client.isSignedIn)
    }

    private func makeClient(_ handler: @escaping @Sendable (String) -> (Int, String)) -> TraktClient {
        TraktStub.state.reset(handler)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TraktStub.self]
        return TraktClient(secrets: MemorySecretStore(), http: HTTPClient(session: URLSession(configuration: config)))
    }

    private func expiredSession() -> TraktSession {
        TraktSession(accessToken: "test-access", refreshToken: "test-refresh", expiresAt: .distantPast)
    }
}

private final class TraktStub: URLProtocol, @unchecked Sendable {
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        private var reply: @Sendable (String) -> (Int, String) = { _ in (404, "{}") }

        var requests: [String] { lock.withLock { paths } }

        func reset(_ handler: @escaping @Sendable (String) -> (Int, String)) {
            lock.withLock { paths = []; reply = handler }
        }

        func respond(_ path: String) -> (Int, String) {
            let handler = lock.withLock { paths.append(path); return reply }
            return handler(path)
        }
    }

    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let (status, body) = Self.state.respond((url.host ?? "") + url.path)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private struct UnwritableTraktStore: SecretStoring {
    func string(for key: String) -> String? { nil }
    func set(_ value: String?, for key: String) {}
}
