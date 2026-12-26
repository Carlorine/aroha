import CryptoKit
import Foundation
import Network

/// A WebDAV server on this Mac alone, for the length of a test.
final class LibraryWeb: @unchecked Sendable {
    enum SignIn { case none, basic, digest }
    /// How it writes the addresses of its files.
    enum Style { case path, whole, relative, unencoded, otherRoot }
    struct Request { let method: String, target: String, headers: [String: String] }

    static let user = "mira", password = "p@ss:wörd"
    private static let nonce = "n0nce42"

    // All on this queue.
    private let queue = DispatchQueue(label: "webdav"), listener: NWListener
    private var files: [String: Data] = [:], seen: [Request] = []
    private var signIn = SignIn.none, style = Style.path, broken: Set<String> = [], moved: [String: String] = [:]
    private var crowd = 0, waiting: [() -> Void] = []

    init(signIn: SignIn = .none, style: Style = .path) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.signIn = signIn
        self.style = style
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: queue)
            read(connection, Data())
        }
        listener.start(queue: queue)
        for _ in 0..<200 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
    }

    deinit { listener.cancel() }

    var host: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }
    var address: String { host + "/dav" }
    var requests: [Request] { queue.sync { seen } }

    func add(_ path: String, _ data: Data = Data(count: 9)) { queue.sync { files[path] = data } }
    func remove(_ path: String) { queue.sync { files[path] = nil } }
    /// This folder answers with an error from now on, or works again.
    func fail(_ folder: String, _ on: Bool = true) { queue.sync { if on { broken.insert(folder) } else { broken.remove(folder) } } }
    func move(_ path: String, to address: String) { queue.sync { moved[path] = address } }
    /// The first `count` requests are all there before one of them is answered.
    func gather(_ count: Int) { queue.sync { crowd = count } }

    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [self] data, _, _, _ in
            guard let data else { return connection.cancel() }
            let text = before + data
            guard let end = text.range(of: Data("\r\n\r\n".utf8)) else { return read(connection, text) }
            let lines = String(decoding: text[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let parts = line.split(separator: ":", maxSplits: 1)
                if parts.count == 2 { headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
            }
            guard text.count - end.upperBound >= Int(headers["content-length"] ?? "") ?? 0 else { return read(connection, text) }
            let words = lines[0].split(separator: " ").map(String.init)
            guard words.count > 1 else { return connection.cancel() }
            let request = Request(method: words[0], target: words[1], headers: headers)
            seen.append(request)
            waiting.append { [self] in
                let (status, more, body) = answer(request)
                let head = "HTTP/1.1 \(status) X\r\n" + more.map { "\($0): \($1)\r\n" }.joined()
                    + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
            }
            guard seen.count >= crowd else { return }
            waiting.forEach { $0() }
            waiting = []
        }
    }

    private func answer(_ request: Request) -> (Int, [String: String], Data) {
        if !isSignedIn(request) {
            let ask = signIn == .basic ? "Basic realm=\"nas\"" : "Digest realm=\"nas\", qop=\"auth\", algorithm=MD5, nonce=\"\(Self.nonce)\", opaque=\"o1\""
            return (401, ["WWW-Authenticate": ask], Data())
        }
        guard request.target.hasPrefix("/dav") else { return (404, [:], Data()) }
        let path = (request.target.dropFirst(4).removingPercentEncoding ?? "").split(separator: "/").joined(separator: "/")
        if request.method == "PROPFIND" { return list(path, request) }
        if let target = moved[path] { return (302, ["Location": target], Data()) }
        guard let data = files[path] else { return (404, [:], Data()) }
        guard request.headers["range"] != nil else { return (200, [:], data) }
        return (206, ["Content-Range": "bytes 0-0/\(data.count)"], data.prefix(1))
    }

    private func isSignedIn(_ request: Request) -> Bool {
        let sent = request.headers["authorization"] ?? ""
        switch signIn {
        case .none: return true
        case .basic: return sent == "Basic " + Data("\(Self.user):\(Self.password)".utf8).base64EncodedString()
        case .digest:
            func value(_ name: String) -> String {
                sent.firstMatch(of: try! Regex("\(name)=\"?([^\",]+)\"?")).flatMap { $0.output[1].substring.map(String.init) } ?? ""
            }
            func md5(_ text: String) -> String { Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
            guard sent.hasPrefix("Digest "), value(" uri") == request.target, value(" nonce") == Self.nonce else { return false }
            let want = md5("\(md5("\(Self.user):nas:\(Self.password)")):\(Self.nonce):\(value("nc")):\(value("cnonce")):auth:"
                + md5("\(request.method):\(request.target)"))
            return value("response") == want
        }
    }

    private func list(_ folder: String, _ request: Request) -> (Int, [String: String], Data) {
        if broken.contains(folder) { return (500, [:], Data()) }
        let start = folder.isEmpty ? "" : folder + "/"
        let inside = files.keys.filter { $0.hasPrefix(start) }
        guard folder.isEmpty || !inside.isEmpty else { return (404, [:], Data()) }
        var rows = [row(folder, isFolder: true, size: 0, folder)]
        for name in Set(inside.compactMap { $0.dropFirst(start.count).split(separator: "/").first.map(String.init) }).sorted() {
            let data = files[start + name]
            rows.append(row(start + name, isFolder: data == nil, size: data?.count ?? 0, folder))
        }
        let text = "<?xml version=\"1.0\"?><d:multistatus xmlns:d=\"DAV:\">\(rows.joined())</d:multistatus>"
        return (207, ["Content-Type": "application/xml"], Data(text.utf8))
    }

    private func row(_ path: String, isFolder: Bool, size: Int, _ folder: String) -> String {
        let plain = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "\0"..."\u{7F}")).union(CharacterSet(charactersIn: "/-._~"))
        let end = isFolder && !path.isEmpty ? "/" : "", encoded = path.addingPercentEncoding(withAllowedCharacters: plain)! + end
        let href = switch style {
        case .path: "/dav/" + encoded
        case .whole: host + "/dav/" + encoded
        case .relative: path == folder ? "./" : String(encoded.split(separator: "/").last!) + end
        case .unencoded: "/dav/" + (path + end).replacingOccurrences(of: "&", with: "&amp;")
        case .otherRoot: "/files/mira/" + encoded
        }
        return "<d:response><d:href>\(href)</d:href><d:propstat><d:prop><d:resourcetype>\(isFolder ? "<d:collection/>" : "")</d:resourcetype>"
            + (isFolder ? "" : "<d:getcontentlength>\(size)</d:getcontentlength>")
            + "<d:getlastmodified>Sat, 05 Dec 2026 10:00:00 GMT</d:getlastmodified></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
    }
}
