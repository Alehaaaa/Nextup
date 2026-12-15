import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import NextupKit

final class ProviderDefaultsTests: XCTestCase {
    func testFreshInstallRetriesMissingDefinitionsAndPreservesCustomChoices() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("providers-tests-\(UUID())")
        let domain = "provider-defaults.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProviderFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        ProviderFixtureProtocol.reset()

        let providers = ProviderStore(directory: folder, defaults: defaults, http: HTTPClient(session: session))
        let first = await providers.installDefaultsIfNeeded()
        XCTAssertEqual(first, 1)
        XCTAssertEqual(providers.enabledEngines.map(\.id), ["alpha"])
        providers.setEnabled(false, id: "alpha")

        let second = await providers.installDefaultsIfNeeded()
        XCTAssertEqual(second, 1)
        XCTAssertEqual(providers.installed().map(\.id), ["alpha", "beta"])
        XCTAssertEqual(providers.enabledEngines.map(\.id), ["beta"])
        XCTAssertEqual(ProviderFixtureProtocol.requests(for: "alpha.yaml"), 1)
        XCTAssertEqual(ProviderFixtureProtocol.requests(for: "beta.yaml"), 2)

        providers.remove(id: "beta")
        let third = await providers.installDefaultsIfNeeded()
        XCTAssertEqual(third, 0)
        XCTAssertTrue(providers.enabledEngines.isEmpty)
        XCTAssertEqual(ProviderFixtureProtocol.requests(for: "metadata.yaml"), 2)

        let otherDomain = domain + ".custom"
        let anotherDefaults = try XCTUnwrap(UserDefaults(suiteName: otherDomain))
        defer { anotherDefaults.removePersistentDomain(forName: otherDomain) }
        let custom = ProviderStore(directory: folder.appendingPathComponent("other"), defaults: anotherDefaults, http: HTTPClient(session: session))
        try custom.install(yaml: ProviderFixtureProtocol.yaml(for: "custom"))
        let fourth = await custom.installDefaultsIfNeeded()
        XCTAssertEqual(fourth, 0)
        XCTAssertEqual(custom.enabledEngines.map(\.id), ["custom"])
        XCTAssertThrowsError(try custom.install(yaml: ProviderFixtureProtocol.yaml(for: "../outside")))
    }
}

private final class ProviderFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [String: Int] = [:]

    static func reset() { lock.withLock { counts = [:] } }
    static func requests(for name: String) -> Int { lock.withLock { counts[name, default: 0] } }

    static func yaml(for id: String) -> String {
        """
        id: "\(id)"
        display_name: "\(id)"
        capabilities:
          keyword_search: true
        api:
          base_url: "https://example.invalid/"
        """
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "gitlab.com" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let name = url.lastPathComponent
        let count = Self.lock.withLock {
            Self.counts[name, default: 0] += 1
            return Self.counts[name, default: 0]
        }
        let status: Int
        let payload: String
        switch name {
        case "metadata.yaml":
            status = 200
            payload = """
            engines:
              - name: "alpha"
                path: "torrents/alpha.yaml"
              - name: "beta"
                path: "torrents/beta.yaml"
              - name: "duplicate"
                path: "torrents/alpha.yaml"
              - name: "invalid"
                path: "torrents/../outside.yaml"
            """
        case "alpha.yaml": status = 200; payload = Self.yaml(for: "alpha")
        case "beta.yaml": status = count == 1 ? 503 : 200; payload = Self.yaml(for: "beta")
        default: status = 404; payload = ""
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
