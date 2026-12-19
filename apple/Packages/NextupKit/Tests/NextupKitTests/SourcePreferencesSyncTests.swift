import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import NextupKit

final class SourcePreferencesSyncTests: XCTestCase {
    private struct Choices: Codable, Equatable, Sendable {
        var prefer = ["REMUX"]
        var ignore = ["CAM"]
        var maxQuality = 1080
        var maxSizeGB = 8.0
    }

    func testTwoDevicesShareChoicesAndExplicitReset() async throws {
        let folder = UUID().uuidString
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SourceWebDAVFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = WebDAVClient(endpoint: URL(string: "https://webdav.invalid/")!,
                                  username: "test", password: "not-a-real-password", session: session)
        let fresh: SourcePreferencesState<Choices>? = nil
        let absent = try await NativeSync.syncSourcePreferences(local: fresh, client: client, folder: folder)
        XCTAssertNil(absent)
        XCTAssertEqual(SourceWebDAVFixture.writes(folder), 0)

        let first = SourcePreferencesState(changedAt: .distantPast, values: Choices())
        let uploaded = try await NativeSync.syncSourcePreferences(local: first, client: client, folder: folder)
        XCTAssertEqual(uploaded, first)
        let restored = try await NativeSync.syncSourcePreferences(local: fresh, client: client, folder: folder)
        XCTAssertEqual(restored, first)
        let encrypted = try XCTUnwrap(SourceWebDAVFixture.data(folder))
        XCTAssertThrowsError(try JSONDecoder().decode(SourcePreferencesState<Choices>.self, from: encrypted))

        // Older upgrades may already have different local choices but must not replace a saved profile.
        let anotherSeed = SourcePreferencesState(changedAt: .distantPast, values: Choices(maxQuality: 2160))
        let remoteWins = try await NativeSync.syncSourcePreferences(local: anotherSeed, client: client, folder: folder)
        XCTAssertEqual(remoteWins, first)
        XCTAssertEqual(SourceWebDAVFixture.writes(folder), 1)

        // A newer explicit clear is not the same as no settings.
        let reset = SourcePreferencesState(changedAt: Date(), values: Choices(prefer: [], ignore: [], maxQuality: 0, maxSizeGB: 0))
        _ = try await NativeSync.syncSourcePreferences(local: reset, client: client, folder: folder)
        let updated = try await NativeSync.syncSourcePreferences(local: first, client: client, folder: folder)
        XCTAssertEqual(updated, reset)
        XCTAssertEqual(SourceWebDAVFixture.writes(folder), 2)
    }

    func testRatingsHaveIndependentEncryptedSyncAndHonorNewerEdits() async throws {
        let folder = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SourceWebDAVFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = WebDAVClient(endpoint: URL(string: "https://webdav.invalid/")!,
                                  username: "test", password: "not-a-real-password", session: session)
        let first = SourcePreferencesState(changedAt: .distantPast,
                                           values: RatingPreferences(order: [.trakt, .imdb], hidden: [.tmdb]))
        let remote = try await NativeSync.syncRatingPreferences(local: nil, client: client, folder: folder)
        XCTAssertNil(remote)
        _ = try await NativeSync.syncRatingPreferences(local: first, client: client, folder: folder)
        let restored = try await NativeSync.syncRatingPreferences(local: nil, client: client, folder: folder)
        XCTAssertEqual(restored, first)
        let reset = SourcePreferencesState(changedAt: Date(),
                                           values: RatingPreferences(order: [.tmdb], hidden: Set(RatingSource.allCases)))
        _ = try await NativeSync.syncRatingPreferences(local: reset, client: client, folder: folder)
        let merged = try await NativeSync.syncRatingPreferences(local: first, client: client, folder: folder)
        XCTAssertEqual(merged, reset)
        let encrypted = try XCTUnwrap(SourceWebDAVFixture.data(folder + "/ratings"))
        XCTAssertThrowsError(try JSONDecoder().decode(SourcePreferencesState<RatingPreferences>.self, from: encrypted))
        XCTAssertEqual(SourceWebDAVFixture.writes(folder), 0)
    }

    func testDisplayFiltersAndReordersAlreadyLoadedRatings() {
        let score = Rating(source: .imdb, score: 80, display: "8")
        let tracked = Rating(source: .trakt, score: 85, display: "85%")
        let raw = [score, tracked]
        XCTAssertEqual(RatingPreferences(order: [.trakt, .trakt, .imdb], hidden: [.tmdb])
            .display(raw, catalogScore: 7.8).map(\.source), [.trakt, .imdb])
        XCTAssertEqual(RatingPreferences(order: [.tmdb], hidden: [.imdb])
            .display(raw, catalogScore: 7.8).map(\.source), [.tmdb, .trakt])
        XCTAssertTrue(RatingPreferences(hidden: Set(RatingSource.allCases)).display(raw, catalogScore: 7.8).isEmpty)
    }

    func testDamagedRemoteDoesNotGetOverwritten() async throws {
        let folder = UUID().uuidString
        SourceWebDAVFixture.seed(folder, data: Data("not a valid sealed file".utf8))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SourceWebDAVFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = WebDAVClient(endpoint: URL(string: "https://webdav.invalid/")!,
                                  username: "test", password: "not-a-real-password", session: session)
        do {
            _ = try await NativeSync.syncSourcePreferences(local: SourcePreferencesState(changedAt: Date(), values: Choices()),
                                                            client: client, folder: folder)
            XCTFail("Damaged data must be reported, not overwritten.")
        } catch NativeSync.Failure.damaged {
            XCTAssertEqual(SourceWebDAVFixture.writes(folder), 0)
        }
    }
    func testConnectionRestoreIsReadOnlyAndIgnoresUnrelatedSecrets() async throws {
        let folder = "restore-" + UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SourceWebDAVFixture.self]
        let client = WebDAVClient(endpoint: URL(string: "https://webdav.invalid/")!,
                                 username: "test", password: "dummy", session: URLSession(configuration: config))
        let synthetic = SyncState(settingsChangedAt: .distantPast, addons: [], favorites: [], watchlist: [],
                                  secrets: [SecretKey.tmdbToken: "dummy-metadata", SecretKey.realDebridToken: "dummy-provider",
                                            SecretKey.webDAVPassword: "not-an-importable-provider"], progress: [])
        let fixtureKey = SymmetricKey(data: Data(repeating: 0x18, count: 32))
        SourceWebDAVFixture.seed(folder, data: try NativeSync.seal(synthetic, key: fixtureKey))
        let keys = try await NativeSync.readSavedConnections(client: client, folder: folder)
        XCTAssertEqual(keys, [SecretKey.tmdbToken: "dummy-metadata", SecretKey.realDebridToken: "dummy-provider"])
        XCTAssertEqual(SourceWebDAVFixture.writes(folder), 0)

        SourceWebDAVFixture.seed(folder, data: Data("damaged backup".utf8))
        do {
            _ = try await NativeSync.readSavedConnections(client: client, folder: folder)
            XCTFail("Must not treat a damaged backup as a new profile")
        } catch NativeSync.Failure.damaged {}
        XCTAssertEqual(SourceWebDAVFixture.writes(folder), 0)
    }

}

private final class SourceWebDAVFixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [String: Data] = [:]
    nonisolated(unsafe) private static var writeCounts: [String: Int] = [:]

    static func seed(_ folder: String, data: Data) { lock.withLock { files[folder] = data } }
    static func data(_ folder: String) -> Data? { lock.withLock { files[folder] } }
    static func writes(_ folder: String) -> Int { lock.withLock { writeCounts[folder, default: 0] } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "webdav.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let folder = url.pathComponents[1]
        let record = url.lastPathComponent == "rating-preferences.enc" ? folder + "/ratings" : folder
        var status = 404
        var payload = Data()
        switch (request.httpMethod, url.lastPathComponent) {
        case ("GET", "key.json"):
            status = 200
            let key = Data(repeating: 0x18, count: 32).base64EncodedString()
            payload = Data("{\"key\":\"\(key)\"}".utf8)
        case ("GET", "source-preferences.enc"), ("GET", "rating-preferences.enc"), ("GET", "state.enc"):
            if let data = Self.data(record) { status = 200; payload = data }
        case ("PUT", "source-preferences.enc"), ("PUT", "rating-preferences.enc"):
            if let data = request.httpBody ?? request.httpBodyStream.flatMap(Self.readBody) {
                Self.lock.withLock {
                    Self.files[record] = data
                    Self.writeCounts[record, default: 0] += 1
                }
                status = 201
            } else { status = 400 }
        case ("PUT", _), ("MKCOL", _):
            Self.lock.withLock { Self.writeCounts[folder, default: 0] += 1 }
            status = 400
        default: break
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func readBody(_ stream: InputStream) -> Data? {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read < 0 { return nil }
            if read == 0 { return data }
            data.append(contentsOf: buffer.prefix(read))
        }
    }

    override func stopLoading() {}
}
