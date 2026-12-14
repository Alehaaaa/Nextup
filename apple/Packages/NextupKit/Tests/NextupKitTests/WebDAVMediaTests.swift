import XCTest
@testable import NextupKit

final class WebDAVMediaTests: XCTestCase {
    let root = URL(string: "https://dav.example.test:8443/media/")!

    func testRootAndChildScope() throws {
        for value in ["http://dav.example.test/media/", "https://user@dav.example.test/media/",
                      "https://dav.example.test/media/?token=foo", "https://dav.example.test/a/%2e%2e/",
                      "https://dav.example.test/a%2fb/"] {
            XCTAssertThrowsError(try WebDAVMediaScope(root: URL(string: value)!))
        }
        let scope = try WebDAVMediaScope(root: root)
        XCTAssertEqual(scope.child(href: "/media/M%C3%BAsica%20%26%20film.mkv", of: scope.root, isCollection: false)?.name,
                       "Música & film.mkv")
        for value in ["https://other.example.test:8443/media/movie.mkv", "https://dav.example.test/media/movie.mkv",
                      "//dav.example.test:8443/media/movie.mkv", "https://user@dav.example.test:8443/media/movie.mkv",
                      "/media-outside/movie.mkv", "/media/sub/movie.mkv", "/media/%2fetc.mkv",
                      "/media/%252e%252e", "/media/%2e%2e", "/media/%5Cfoo.mkv", "/media/trick.mkv?token=x",
                      "/media/trick.mkv#part", "/media/.hidden.mkv", "relative.mkv", "/media/"] {
            XCTAssertNil(scope.child(href: value, of: scope.root, isCollection: false), value)
        }
    }

    func testDepthOneXMLAcceptsOnlySuccessfulResourceTypes() throws {
        let scope = try WebDAVMediaScope(root: root)
        let wrapped = """
        <d:multistatus xmlns:d="DAV:" xmlns:x="urn:other">
          <d:response><d:href>/media/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/media/Films/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/media/Film%20%26%20TV.mkv</d:href><d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
          <d:response><d:href>/media/private.mkv</d:href><d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 403 Forbidden</d:status></d:propstat></d:response>
          <x:response><d:href>/media/outside.mkv</d:href><d:propstat><d:prop><d:resourcetype/></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></x:response>
        </d:multistatus>
        """
        let entries = try WebDAVMediaListing.children(Data(wrapped.utf8), of: scope.root, scope: scope)
        XCTAssertEqual(entries.map(\.name), ["Films", "Film & TV.mkv"])
        XCTAssertEqual(entries.map(\.isCollection), [true, false])
        for bad in ["<!DOCTYPE d:multistatus [<!ENTITY x 'bad'>]>" + wrapped, "<html/>",
                    "<d:multistatus xmlns:d=\"DAV:\">"] {
            XCTAssertThrowsError(try WebDAVMediaListing.children(Data(bad.utf8), of: scope.root, scope: scope))
        }
        XCTAssertThrowsError(try WebDAVMediaListing.children(Data(count: WebDAVMediaListing.maxBytes + 1),
                                                            of: scope.root, scope: scope))
    }

    func testSearchLimitsRequestsAndKeepsExactVideoNames() async throws {
        let scope = try WebDAVMediaScope(root: root)
        var requests: [URL] = []
        let result = try await WebDAVMediaSearch.find(filenameStem: "Film (2024)", scope: scope) { url, timeout in
            requests.append(url)
            XCTAssertGreaterThan(timeout, 0)
            XCTAssertLessThanOrEqual(timeout, 5)
            if url != scope.root { return [] }
            let folders = (0..<40).compactMap { scope.child(href: "/media/Dir\($0)/", of: url, isCollection: true) }
            let valid = scope.child(href: "/media/Film%20(2024).mkv", of: url, isCollection: false)!
            let wrongYear = scope.child(href: "/media/Film%20(2023).mkv", of: url, isCollection: false)!
            let wrongExt = scope.child(href: "/media/Film%20(2024).txt", of: url, isCollection: false)!
            return folders + [valid, wrongYear, wrongExt]
        }
        XCTAssertEqual(requests.count, WebDAVMediaSearch.maxFolders)
        XCTAssertEqual(result.matches.map(\.name), ["Film (2024).mkv"])
        XCTAssertTrue(result.wasLimited)
    }
}
