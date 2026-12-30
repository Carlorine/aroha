import Foundation
import Network

/// A real web server on this Mac for a test: HTTP/1.1, one request per connection, on 127.0.0.1 alone.
final class LocalWeb: @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        /// With the query.
        var target: String
        /// Lower-case names.
        var headers: [String: String]
        /// The names as they came, one for every line.
        var names: [String] = []
        var body: Data
        var text: String { String(decoding: body, as: UTF8.self) }
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    }
    struct Answer: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Keeps the connection open without ever sending the rest.
        var stalls = false
        /// Hangs up half-way.
        var isCut = false
        /// Hangs up without a word.
        var hangsUp = false

        static func json(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> Answer {
            Answer(status: status, headers: headers, body: try! JSONSerialization.data(withJSONObject: object))
        }
        /// A file as media servers send it, parts included.
        static func file(_ data: Data, for request: Request) -> Answer {
            guard let range = request.headers["range"]?.wholeMatch(of: /bytes=(\d+)-(\d*)/), let from = Int(range.1), from < data.count else {
                return Answer(headers: ["Accept-Ranges": "bytes"], body: data)
            }
            let to = min(Int(range.2) ?? data.count - 1, data.count - 1)
            return Answer(status: 206, headers: ["Accept-Ranges": "bytes", "Content-Range": "bytes \(from)-\(to)/\(data.count)"], body: data[from...to])
        }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.web")
    private let answer: @Sendable (Request) -> Answer
    private let lock = NSLock()
    private var seen: [Request] = []
    private var open: [NWConnection] = []
    private var taken = 0

    var requests: [Request] { lock.withLock { seen } }
    /// Bytes of the answers that were really taken, give or take what fits between the two ends.
    var sent: Int { lock.withLock { taken } }
    var address: String { "http://127.0.0.1:\(listener.port!.rawValue)" }

    init(_ answer: @escaping @Sendable (Request) -> Answer) async throws {
        self.answer = answer
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.serve($0) }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: ready.resume()
                case .failed(let error): ready.resume(throwing: error)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        lock.withLock { open }.forEach { $0.cancel() }
    }

    private func serve(_ connection: NWConnection) {
        lock.withLock { open.append(connection) }
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isDone, error in
            guard let self else { return }
            let all = before + (data ?? Data())
            if let request = Self.parse(all) { return reply(request, connection) }
            if isDone || error != nil { return connection.cancel() }
            read(connection, all)
        }
    }

    private static func parse(_ data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:], names: [String] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            names.append(line[..<colon].lowercased())
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = data[end.upperBound...]
        guard body.count >= Int(headers["content-length"] ?? "0") ?? 0 else { return nil }
        return Request(method: String(first[0]), target: String(first[1]), headers: headers, names: names, body: Data(body))
    }

    private func reply(_ request: Request, _ connection: NWConnection) {
        lock.withLock { seen.append(request) }
        let answer = answer(request)
        if answer.hangsUp { return connection.cancel() }
        var head = "HTTP/1.1 \(answer.status) X\r\nContent-Length: \(answer.body.count)\r\nConnection: close\r\n"
        for (name, value) in answer.headers { head += "\(name): \(value)\r\n" }
        let body = answer.stalls || answer.isCut ? answer.body.prefix(answer.body.count / 2) : answer.body
        send(Data((head + "\r\n").utf8) + body, on: connection, stays: answer.stalls)
    }

    private func send(_ rest: Data, on connection: NWConnection, stays: Bool) {
        let piece = rest.prefix(1 << 16)
        connection.send(content: piece, completion: .contentProcessed { [self] error in
            if error == nil { lock.withLock { taken += piece.count } }
            if error == nil, piece.count < rest.count { return send(rest.dropFirst(piece.count), on: connection, stays: stays) }
            if !stays { connection.cancel() }
        })
    }
}
