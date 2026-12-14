import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Separate, explicitly configured read-only media root. Never reuse sync credentials.
struct WebDAVMediaScope: Sendable {
    let root: URL
    private let origin: URLComponents
    private let components: [String]

    init(root: URL) throws {
        guard let origin = URLComponents(url: root, resolvingAgainstBaseURL: false),
              origin.scheme?.lowercased() == "https", let host = origin.host, !host.isEmpty,
              let components = Self.path(origin) else { throw WebDAVMediaError.invalidRoot }
        self.origin = origin
        self.components = components
        self.root = Self.build(origin, components: components, collection: true)
    }

    /// WebDAV multistatus hrefs are absolute URIs or absolute paths (RFC 4918 §8.3).
    /// A Depth: 1 listing can only contribute immediate children in the selected HTTPS root.
    func child(href: String, of folder: URL, isCollection: Bool) -> WebDAVMediaEntry? {
        guard !href.hasPrefix("//"),
              let reference = URLComponents(string: href),
              reference.scheme != nil || href.hasPrefix("/"),
              let resolved = URL(string: href, relativeTo: folder)?.absoluteURL,
              let candidate = URLComponents(url: resolved, resolvingAgainstBaseURL: false),
              let parent = URLComponents(url: folder, resolvingAgainstBaseURL: false),
              allows(parent), allows(candidate),
              let original = Self.path(reference), let child = Self.path(candidate),
              Self.prefix(original, of: child), Self.prefix(child, of: original),
              let folderPath = Self.path(parent), child.count == folderPath.count + 1,
              Self.prefix(folderPath, of: child), let name = child.last, !name.hasPrefix(".")
        else { return nil }
        return WebDAVMediaEntry(name: name, url: Self.build(origin, components: child, collection: isCollection),
                               isCollection: isCollection)
    }

    func allows(_ url: URL) -> Bool {
        guard let parsed = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return allows(parsed)
    }

    private func allows(_ candidate: URLComponents) -> Bool {
        guard candidate.scheme?.lowercased() == "https",
              candidate.host?.lowercased() == origin.host?.lowercased(),
              (candidate.port ?? 443) == (origin.port ?? 443),
              let candidatePath = Self.path(candidate) else { return false }
        return Self.prefix(components, of: candidatePath)
    }

    private static func prefix(_ lhs: [String], of rhs: [String]) -> Bool {
        lhs.count <= rhs.count && zip(lhs, rhs).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }

    private static func path(_ url: URLComponents) -> [String]? {
        guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        let raw = url.percentEncodedPath
        guard raw.isEmpty || raw.hasPrefix("/"), !raw.contains("//") else { return nil }
        var result: [String] = []
        for component in raw.split(separator: "/") {
            guard let name = component.removingPercentEncoding, name != ".", name != "..",
                  !name.contains(where: { "/\\%".contains($0) }),
                  !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
            result.append(name)
        }
        return result
    }

    private static func build(_ origin: URLComponents, components: [String], collection: Bool) -> URL {
        var url = origin
        url.path = "/" + components.joined(separator: "/") + (collection && !components.isEmpty ? "/" : "")
        // Origin and segments were validated before this reconstruction.
        return url.url!
    }
}

struct WebDAVMediaEntry: Hashable, Sendable {
    let name: String
    let url: URL
    let isCollection: Bool
}

enum WebDAVMediaError: Error, Equatable {
    case invalidRoot, invalidCredentials, outsideRoot, invalidResponse, oversizedListing, status(Int)
}

enum WebDAVMediaListing {
    static let maxBytes = 512 * 1_024

    static func children(_ data: Data, of folder: URL, scope: WebDAVMediaScope) throws -> [WebDAVMediaEntry] {
        guard data.count <= maxBytes else { throw WebDAVMediaError.oversizedListing }
        // This beta accepts UTF-8 listings only and never permits a DTD or external entity.
        guard let text = String(data: data, encoding: .utf8), !text.contains("\u{0}"),
              text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil else { throw WebDAVMediaError.invalidResponse }
        let parser = XMLParser(data: data)
        let delegate = DAVListingParser()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), parser.parserError == nil, delegate.validRoot else { throw WebDAVMediaError.invalidResponse }
        var seen = Set<URL>()
        return delegate.entries.compactMap { scope.child(href: $0.0, of: folder, isCollection: $0.1) }
            .filter { seen.insert($0.url).inserted }
    }
}

private final class DAVListingParser: NSObject, XMLParserDelegate {
    private var stack: [String] = []
    private var href = ""
    private var status = ""
    private var collection = false
    private var resourceType = false
    private var acceptedType: Bool?
    private(set) var validRoot = false
    private(set) var entries: [(String, Bool)] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        stack.append(namespaceURI == "DAV:" ? elementName : "")
        switch stack {
        case ["multistatus", "response"]: href = ""; acceptedType = nil
        case ["multistatus", "response", "propstat"]: status = ""; collection = false; resourceType = false
        case ["multistatus", "response", "propstat", "prop", "resourcetype"]: resourceType = true
        case ["multistatus", "response", "propstat", "prop", "resourcetype", "collection"]: collection = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        switch stack {
        case ["multistatus", "response", "href"]: href += string
        case ["multistatus", "response", "propstat", "status"]: status += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch stack {
        case ["multistatus"]: validRoot = true
        case ["multistatus", "response", "propstat"]:
            let code = status.split(whereSeparator: \.isWhitespace).dropFirst().first.flatMap { Int($0) }
            if resourceType, let code, (200..<300).contains(code) { acceptedType = collection }
        case ["multistatus", "response"]:
            if let acceptedType { entries.append((href.trimmingCharacters(in: .whitespacesAndNewlines), acceptedType)) }
        default: break
        }
        stack.removeLast()
    }
}

/// Search the user's explicitly selected root for an exact filename stem, rather than guessing
/// media from titles, IMDb IDs or folder names. Never called by automatic source discovery.
struct WebDAVMediaSearch {
    struct Result: Sendable {
        let matches: [WebDAVMediaEntry]
        let wasLimited: Bool
    }

    static let maxFolders = 12
    static let maxDepth = 2
    private static let videoExtensions: Set<String> = ["m4v", "mkv", "mov", "mp4", "webm", "avi", "ts"]

    static func find(filenameStem: String, scope: WebDAVMediaScope,
                     list: (URL, TimeInterval) async throws -> [WebDAVMediaEntry]) async throws -> Result {
        let target = filenameStem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return Result(matches: [], wasLimited: false) }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        var queue: [(URL, Int)] = [(scope.root, 0)]
        var queued = Set([scope.root])
        var matches: [WebDAVMediaEntry] = []
        var visited = 0
        var limited = false

        while !queue.isEmpty, visited < maxFolders {
            try Task.checkCancellation()
            let remaining = (deadline - clock.now).components
            let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
            guard seconds > 0 else { limited = true; break }
            let (folder, depth) = queue.removeFirst()
            let entries = try await list(folder, min(seconds, 5))
            try Task.checkCancellation()
            visited += 1
            for entry in entries where scope.allows(entry.url) {
                if entry.isCollection {
                    if depth == maxDepth { limited = true }
                    else if queued.count >= maxFolders { limited = true }
                    else if queued.insert(entry.url).inserted { queue.append((entry.url, depth + 1)) }
                } else if videoExtensions.contains(entry.url.pathExtension.lowercased()),
                          (entry.name as NSString).deletingPathExtension.compare(target, options: [.caseInsensitive]) == .orderedSame,
                          !matches.contains(entry) {
                    matches.append(entry)
                    if matches.count == 20 { return Result(matches: matches, wasLimited: true) }
                }
            }
        }
        return Result(matches: matches, wasLimited: limited || !queue.isEmpty)
    }
}

#if canImport(Darwin)
/// Ephemeral HTTPS-only transport for a separately supplied read-only media credential.
/// No redirects (even same-host), cookies, shared credential storage, sync, playback or downloads.
struct WebDAVMediaClient: Sendable {
    private let scope: WebDAVMediaScope
    private let auth: String

    init(root: URL, username: String, password: String) throws {
        self.scope = try WebDAVMediaScope(root: root)
        guard !username.isEmpty, !username.contains(":"), !password.isEmpty,
              !(username + password).unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw WebDAVMediaError.invalidCredentials }
        self.auth = "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
    }

    func find(filenameStem: String) async throws -> WebDAVMediaSearch.Result {
        try await WebDAVMediaSearch.find(filenameStem: filenameStem, scope: scope, list: list)
    }

    private func list(_ folder: URL, timeout: TimeInterval) async throws -> [WebDAVMediaEntry] {
        guard scope.allows(folder) else { throw WebDAVMediaError.outsideRoot }
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        settings.urlCache = nil
        settings.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: settings, delegate: NoDAVRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: folder, timeoutInterval: timeout)
        request.httpMethod = "PROPFIND"
        request.setValue(auth, forHTTPHeaderField: "Authorization")
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>"#.utf8)
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw WebDAVMediaError.invalidResponse }
        guard response.statusCode == 207 else { throw WebDAVMediaError.status(response.statusCode) }
        let cap = WebDAVMediaListing.maxBytes
        guard response.expectedContentLength <= Int64(cap) else { throw WebDAVMediaError.oversizedListing }
        var data = Data()
        for try await byte in bytes {
            guard data.count < cap else { throw WebDAVMediaError.oversizedListing }
            data.append(byte)
        }
        return try WebDAVMediaListing.children(data, of: folder, scope: scope)
    }
}

private final class NoDAVRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
#endif
