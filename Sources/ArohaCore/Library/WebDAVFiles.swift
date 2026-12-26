import CryptoKit
import Foundation

/// A WebDAV address. The password is only ever sent in the header the server asked for, and never to another host.
final class WebDAVFiles: LibraryFiles, @unchecked Sendable {
    private let root: URL, user: String, password: String
    private let session: URLSession
    private let lock = NSLock() // guards the two below
    private var challenge: Challenge?
    private var count = 0

    /// `address`: with http or https, without a user in it, see `cleaned`.
    init?(address: String, user: String, password: String) {
        guard let url = URL(string: Self.cleaned(address)), url.host != nil else { return nil }
        root = url; self.user = user; self.password = password
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 20
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        settings.urlCredentialStorage = nil
        settings.httpCookieStorage = nil
        settings.httpAdditionalHeaders = ["User-Agent": ArohaClientInfo.userAgent]
        session = URLSession(configuration: settings)
    }

    deinit { session.invalidateAndCancel() }

    /// "davs://me:secret@nas/dav/" → "https://nas/dav". What is typed without a scheme gets https.
    static func cleaned(_ address: String) -> String {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        for (old, new) in [("davs://", "https://"), ("dav://", "http://"), ("webdavs://", "https://"), ("webdav://", "http://")]
        where text.lowercased().hasPrefix(old) { text = new + text.dropFirst(old.count) }
        if !text.lowercased().hasPrefix("http://"), !text.lowercased().hasPrefix("https://") { text = "https://" + text }
        if var parts = URLComponents(string: text) {
            parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
            text = parts.string ?? text
        }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    // MARK: LibraryFiles

    func list(_ folder: String) async throws -> [LibraryEntry] {
        var request = URLRequest(url: url(folder, isFolder: true))
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
            <?xml version="1.0" encoding="utf-8"?><D:propfind xmlns:D="DAV:"><D:prop><D:resourcetype/><D:getcontentlength/>\
            <D:getlastmodified/></D:prop></D:propfind>
            """.utf8)
        let (data, answer) = try await send(request)
        guard answer.statusCode == 207 else { throw Self.failure(answer.statusCode) }
        guard let rows = MultiStatus.read(data) else { throw LibraryFailure.answer(answer.statusCode) }
        return Self.entries(rows, in: folder, asked: request.url!.path(percentEncoded: false))
    }

    func data(_ path: String) async throws -> Data {
        let (data, answer) = try await send(URLRequest(url: url(path)))
        guard answer.statusCode == 200 else { throw Self.failure(answer.statusCode) }
        return data
    }

    /// Asks for the first byte. That finds out how to sign in, whether the file is there, and where a server that only
    /// points to a cloud drive sends its clients: the player then goes there directly, without the user's password.
    func address(_ path: String) async throws -> LibraryAddress {
        let url = url(path)
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        // Some drives give a link only to the client that asked for it.
        let headers = ["User-Agent": ArohaClientInfo.userAgent]
        func own(_ url: URL) -> LibraryAddress {
            let isAsked = lock.withLock { challenge != nil }
            return LibraryAddress(url: url, headers: headers, login: isAsked ? StreamLogin(user: user, password: password) : nil)
        }
        for _ in 0..<2 {
            let used = sign(&request)
            let answer = try await head(request)
            switch answer.statusCode {
            case 200, 206, 416: return own(url)
            case 300..<400:
                guard let target = answer.value(forHTTPHeaderField: "Location").flatMap({ URL(string: $0, relativeTo: url)?.absoluteURL }),
                      ["http", "https"].contains(target.scheme?.lowercased()) else { throw LibraryFailure.answer(answer.statusCode) }
                return Self.isSame(target, url) ? own(target) : LibraryAddress(url: target, headers: headers)
            case 401 where learn(answer, used): continue
            default: throw Self.failure(answer.statusCode)
            }
        }
        throw LibraryFailure.denied
    }

    // MARK: Requests

    /// Each part is encoded by itself: names may contain "#", "?" and "%".
    private func url(_ path: String, isFolder: Bool = false) -> URL {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let parts = path.split(separator: "/").map { "/" + ($0.addingPercentEncoding(withAllowedCharacters: plain) ?? String($0)) }
        return URL(string: root.absoluteString + parts.joined() + (isFolder ? "/" : ""))!
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        for attempt in 0..<2 {
            let used = sign(&request)
            let (data, answer) = try await reach { try await self.session.data(for: request, delegate: Redirects(from: request)) }
            guard let http = answer as? HTTPURLResponse else { throw LibraryFailure.offline }
            if http.statusCode == 401, attempt == 0, learn(http, used) { continue }
            return (data, http)
        }
        throw LibraryFailure.denied
    }

    /// Only the head of the answer: a server that doesn't know ranges would send the whole film.
    private func head(_ request: URLRequest) async throws -> HTTPURLResponse {
        let (bytes, answer) = try await reach { try await self.session.bytes(for: request, delegate: Redirects(from: nil)) }
        bytes.task.cancel()
        guard let http = answer as? HTTPURLResponse else { throw LibraryFailure.offline }
        return http
    }

    private func reach<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            // Never the address: it is the user's own.
            Log.warn("library", "WebDAV can't be reached: \(error.code.rawValue)")
            throw LibraryFailure.offline
        }
    }

    private static func failure(_ code: Int) -> LibraryFailure {
        switch code {
        case 401, 403: .denied
        case 404, 410: .gone
        case 502, 503, 504: .offline
        default: .answer(code)
        }
    }

    private static func isSame(_ a: URL, _ b: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme == "https" ? 443 : 80) }
        return a.scheme == b.scheme && a.host?.lowercased() == b.host?.lowercased() && port(a) == port(b)
    }

    /// Follows a redirect only on the same server, and as the request it was. `from` nil: follows none.
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        private let from: URLRequest?
        init(from: URLRequest?) { self.from = from }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard var next = from, let old = next.url, let new = request.url else { return nil }
            guard WebDAVFiles.isSame(old, new) else { return next.httpMethod == "PROPFIND" ? nil : URLRequest(url: new) }
            // A signature is made for one address.
            if next.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Digest") == true { next.setValue(nil, forHTTPHeaderField: "Authorization") }
            next.url = new
            return next
        }
    }

    // MARK: Signing in

    struct Challenge: Equatable {
        var isDigest: Bool
        var values: [String: String]

        /// Digest where the server offers both: it doesn't send the password itself.
        init?(_ header: String) {
            let digest = header.range(of: "Digest ", options: .caseInsensitive)
            guard let digest else {
                guard header.range(of: "Basic", options: .caseInsensitive) != nil else { return nil }
                self.isDigest = false; values = [:]
                return
            }
            isDigest = true
            values = [:]
            for found in String(header[digest.upperBound...]).matches(of: /([A-Za-z]+)\s*=\s*(?:"([^"]*)"|([^\s,"]+))/) {
                let name = found.1.lowercased()
                if values[name] == nil { values[name] = String(found.2 ?? found.3 ?? "") }
            }
            guard values["nonce"] != nil else { return nil }
        }

        func header(method: String, uri: String, user: String, password: String, count: Int, client: String) -> String {
            guard isDigest else { return "Basic " + Data("\(user):\(password)".utf8).base64EncodedString() }
            let realm = values["realm"] ?? "", nonce = values["nonce"] ?? "", algorithm = values["algorithm"] ?? "MD5"
            func hash(_ text: String) -> String {
                let data = Data(text.utf8)
                let bytes = algorithm.uppercased().hasPrefix("SHA-256") ? Array(SHA256.hash(data: data)) : Array(Insecure.MD5.hash(data: data))
                return bytes.map { String(format: "%02x", $0) }.joined()
            }
            var secret = hash("\(user):\(realm):\(password)")
            if algorithm.lowercased().hasSuffix("-sess") { secret = hash("\(secret):\(nonce):\(client)") }
            let request = hash("\(method):\(uri)"), number = String(format: "%08x", count)
            let hasQop = values["qop"]?.lowercased().split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "auth" } == true
            let response = hash(hasQop ? "\(secret):\(nonce):\(number):\(client):auth:\(request)" : "\(secret):\(nonce):\(request)")
            var text = "Digest username=\"\(user)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(uri)\", response=\"\(response)\""
            if values["algorithm"] != nil { text += ", algorithm=\(algorithm)" }
            if hasQop { text += ", qop=auth, nc=\(number), cnonce=\"\(client)\"" }
            if let opaque = values["opaque"] { text += ", opaque=\"\(opaque)\"" }
            return text
        }
    }

    /// `used`: what the refused request was signed for. false: there is nothing to answer with, or that was the answer to it.
    private func learn(_ answer: HTTPURLResponse, _ used: Challenge?) -> Bool {
        guard !user.isEmpty, let new = answer.value(forHTTPHeaderField: "WWW-Authenticate").flatMap(Challenge.init) else { return false }
        lock.withLock {
            // Another request may have learned the same meanwhile, and its count goes on.
            if challenge != new { (challenge, count) = (new, 0) }
        }
        return used != new
    }

    /// Returns what it signed for, nil while the server hasn't asked.
    private func sign(_ request: inout URLRequest) -> Challenge? {
        let known = lock.withLock { () -> (Challenge, Int)? in
            guard let challenge else { return nil }
            count += 1
            return (challenge, count)
        }
        guard let (challenge, count) = known, let url = request.url else { return nil }
        let uri = url.path(percentEncoded: true) + (url.query(percentEncoded: true).map { "?" + $0 } ?? "")
        let client = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
        request.setValue(challenge.header(method: request.httpMethod ?? "GET", uri: uri, user: user, password: password, count: count,
                                          client: client), forHTTPHeaderField: "Authorization")
        return challenge
    }

    // MARK: Answers

    /// Servers name their files as whole addresses, as paths, relative to the folder, encoded or not, and behind a proxy
    /// with another beginning. At this depth the last part is always the name; the folder itself is listed too.
    static func entries(_ rows: [MultiStatus.Row], in folder: String, asked: String) -> [LibraryEntry] {
        func parts(_ path: String) -> [Substring] { path.split(separator: "/") }
        let paths = rows.map { row -> [Substring] in
            var text = row.href.trimmingCharacters(in: .whitespacesAndNewlines)
            if let scheme = text.range(of: "://") {
                let rest = text[scheme.upperBound...]
                text = rest.firstIndex(of: "/").map { String(rest[$0...]) } ?? "/"
            }
            return parts(text.removingPercentEncoding ?? text)
        }
        let own = parts(asked)
        return zip(rows, paths).compactMap { row, path in
            let isSelf = path == own || path.isEmpty || path == ["."]
                || (row.isFolder && (paths.count > 1 || path.last == own.last) && paths.allSatisfy { $0.starts(with: path) })
            guard !isSelf, let name = path.last, !name.hasPrefix(".") else { return nil }
            return LibraryEntry(path: folder.isEmpty ? String(name) : folder + "/" + name, isFolder: row.isFolder, size: row.size,
                                date: row.date ?? .distantPast)
        }
    }
}

/// The answer to PROPFIND. Prefixes differ between servers, so only the names count.
final class MultiStatus: NSObject, XMLParserDelegate {
    struct Row: Equatable {
        var href = ""
        var isFolder = false
        var size: Int64 = 0
        var date: Date?
    }

    private var rows: [Row] = [], row: Row?, text = "", isAnswer = false
    private let dates: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "GMT")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format
    }()

    /// nil: that was no such answer.
    static func read(_ data: Data) -> [Row]? {
        let parser = XMLParser(data: data), reader = MultiStatus()
        parser.shouldProcessNamespaces = true
        parser.delegate = reader
        return parser.parse() && reader.isAnswer ? reader.rows : nil
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        text = ""
        switch name.lowercased() {
        case "multistatus": isAnswer = true
        case "response": row = Row()
        case "collection": row?.isFolder = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name.lowercased() {
        case "href" where row?.href.isEmpty == true: row?.href = value
        case "getcontentlength": if let size = Int64(value) { row?.size = size }
        case "getlastmodified": if let date = dates.date(from: value) { row?.date = date }
        case "response":
            if let row, !row.href.isEmpty { rows.append(row) }
            row = nil
        default: break
        }
        text = ""
    }
}
