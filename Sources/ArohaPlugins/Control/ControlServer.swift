import Foundation
import ArohaControl
import ArohaPlayer

/// Listens on a socket file only this user can open. One request and one answer per connection, except for `watch`, which
/// is answered with a line for every change until one side hangs up. Reading and writing happen off the main thread with a
/// time limit, so a client that hangs holds up nobody.
final class ControlServer: @unchecked Sendable {
    typealias Handler = @Sendable (String, [String: ActionValue]) async throws -> ActionValue
    typealias Changes = @Sendable () async -> AsyncStream<ActionValue>

    enum Failure: LocalizedError, Equatable {
        case pathTooLong, inUse, unsafeFolder, system(Int32)
        var errorDescription: String? {
            switch self {
            case .pathTooLong: "个人文件夹的路径太长，无法建立控制通道"
            case .inUse: "另一个 Aroha 正在使用控制通道"
            case .unsafeFolder: "控制通道的文件夹不属于当前用户"
            case .system(let code): "无法建立控制通道：\(String(cString: strerror(code)))"
            }
        }
    }

    private struct Request: Decodable {
        var action: String
        var arguments: [String: ActionValue]?
    }

    private struct Reply: Encodable {
        var ok: Bool
        var result: ActionValue?
        var error: [String: ActionValue]?
    }

    private static let mostClients = 16
    /// Fewer than clients: whoever watches must not keep commands out.
    private static let mostWatchers = 4
    private let file: URL
    private let patience: Double
    private let changes: Changes?
    private let handler: Handler
    private let accepting = DispatchQueue(label: "aroha.control.accept")
    private let clients = DispatchQueue(label: "aroha.control.clients", attributes: .concurrent)
    private let lock = NSLock()
    // Under the lock.
    private var source: (any DispatchSourceRead)?
    private var identity: (dev_t, ino_t)?
    private var running: [UUID: (socket: Int32, task: Task<Void, Never>?)] = [:]
    private var watchers = 0

    /// `patience`: seconds a client has to send its request, and later to take the answer.
    init(file: URL, patience: Double = 5, changes: Changes? = nil, handler: @escaping Handler) {
        self.file = file; self.patience = patience; self.changes = changes; self.handler = handler
    }

    deinit { stop() }

    func start() throws {
        guard var address = ControlChannel.address(file.path) else { throw Failure.pathTooLong }
        try secureFolder()
        try clearStale()
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw Failure.system(errno) }
        ControlChannel.quiet(socket)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else {
            let code = errno
            close(socket)
            throw Failure.system(code)
        }
        var info = stat()
        // Nobody can connect before `listen`, so the mode is right by then.
        guard chmod(file.path, 0o600) == 0, lstat(file.path, &info) == 0, listen(socket, 16) == 0 else {
            let code = errno
            unlink(file.path)
            close(socket)
            throw Failure.system(code)
        }
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: accepting)
        source.setEventHandler { [weak self] in self?.accept(on: socket) }
        source.setCancelHandler { close(socket) }
        lock.withLock {
            self.source = source
            identity = (info.st_dev, info.st_ino)
        }
        source.resume()
    }

    func stop() {
        let (source, identity, running) = lock.withLock {
            let old = (self.source, self.identity, self.running)
            (self.source, self.identity) = (nil, nil)
            // Their own threads close them; this only wakes whoever waits.
            for entry in self.running.values { shutdown(entry.socket, SHUT_RDWR) }
            return old
        }
        running.values.forEach { $0.task?.cancel() }
        guard let source else { return }
        source.cancel()
        // Only the file that is ours: another copy may have made a new one since.
        var info = stat()
        if let identity, lstat(file.path, &info) == 0, (info.st_dev, info.st_ino) == identity { unlink(file.path) }
    }

    private func secureFolder() throws {
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0 else { throw Failure.system(errno) }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else { throw Failure.unsafeFolder }
        guard chmod(folder.path, 0o700) == 0 else { throw Failure.system(errno) }
    }

    /// A crash leaves the file behind. One that still answers belongs to somebody.
    private func clearStale() throws {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else { throw Failure.unsafeFolder }
        switch ControlChannel.connect(file.path) {
        case .success(let socket):
            close(socket)
            throw Failure.inUse
        case .failure(let error):
            guard error.code == .ECONNREFUSED else { throw Failure.system(error.code.rawValue) }
            unlink(file.path)
        }
    }

    private func accept(on listener: Int32) {
        while true {
            let socket = Darwin.accept(listener, nil, nil)
            guard socket >= 0 else { return }
            ControlChannel.quiet(socket)
            var user = uid_t.max, group = gid_t.max
            guard getpeereid(socket, &user, &group) == 0, user == geteuid() else { close(socket); continue }
            let id = UUID()
            let isTaken = lock.withLock {
                guard source != nil, running.count < Self.mostClients else { return false }
                running[id] = (socket, nil)
                return true
            }
            guard isTaken else {
                // Never waits: this queue is everybody's.
                ControlChannel.writeLine(socket, Self.reply(ActionError("busy", "同时执行的命令太多")), seconds: 0.05)
                close(socket)
                continue
            }
            clients.async { [self] in serve(id, socket) }
        }
    }

    private func serve(_ id: UUID, _ socket: Int32) {
        let request: Request
        switch ControlChannel.readLine(socket, limit: ControlChannel.largestRequest, seconds: patience) {
        case .line(let line):
            guard let read = try? JSONDecoder().decode(Request.self, from: line) else {
                return finish(id, socket, Self.reply(ActionError("invalid_request", "请求不是有效的 JSON")))
            }
            request = read
        case .tooLong: return finish(id, socket, Self.reply(ActionError("invalid_request", "请求太长")))
        case .late, .broken: return finish(id, socket, nil)
        }
        if request.action == ControlChannel.watch, let changes { return follow(id, socket, changes) }
        let task = Task { [handler, clients] in
            let answer: Data
            do {
                answer = Self.reply(try await handler(request.action, request.arguments ?? [:]))
            } catch let error as ActionError {
                answer = Self.reply(error)
            } catch {
                answer = Self.reply(ActionError("failed", "命令没有完成"))
            }
            clients.async { self.finish(id, socket, answer) }
        }
        if !keep(task, for: id) { task.cancel() }
    }

    /// False: the server has stopped meanwhile.
    private func keep(_ task: Task<Void, Never>, for id: UUID) -> Bool {
        lock.withLock {
            guard running[id] != nil, source != nil else { return false }
            running[id]?.task = task
            return true
        }
    }

    /// Keeps this thread until the client hangs up, stops reading, or the server stops.
    private func follow(_ id: UUID, _ socket: Int32, _ changes: @escaping Changes) {
        let isTaken = lock.withLock {
            guard watchers < Self.mostWatchers else { return false }
            watchers += 1
            return true
        }
        guard isTaken else { return finish(id, socket, Self.reply(ActionError("busy", "同时订阅状态的程序太多"))) }
        let ended = DispatchSemaphore(value: 0)
        let task = Task { [clients, patience] in
            for await state in await changes() {
                let isSent = await withCheckedContinuation { sent in
                    clients.async { sent.resume(returning: ControlChannel.writeLine(socket, Self.reply(state), seconds: patience)) }
                }
                guard isSent else { break }
            }
            // Wakes the thread below when it was not the client who ended this.
            shutdown(socket, SHUT_RDWR)
            ended.signal()
        }
        if keep(task, for: id) {
            reading: while true {
                switch ControlChannel.readLine(socket, limit: ControlChannel.largestRequest, seconds: 3600) {
                case .line, .late: continue
                case .tooLong, .broken: break reading
                }
            }
        }
        task.cancel()
        // The number of the socket stays taken until nothing writes to it any more.
        ended.wait()
        lock.withLock { watchers -= 1 }
        finish(id, socket, nil)
    }

    private func finish(_ id: UUID, _ socket: Int32, _ answer: Data?) {
        if let answer { ControlChannel.writeLine(socket, answer, seconds: patience) }
        // In one step with forgetting it, so that `stop` never touches a number the system has given to something else.
        lock.withLock {
            running[id] = nil
            _ = close(socket)
        }
    }

    private static func reply(_ result: ActionValue) -> Data { encode(Reply(ok: true, result: result)) }
    private static func reply(_ error: ActionError) -> Data {
        var fields = error.details
        fields["code"] = .string(error.code)
        fields["message"] = .string(error.message)
        return encode(Reply(ok: false, error: fields))
    }
    private static func encode(_ reply: Reply) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(reply)) ?? Data(#"{"ok":false,"error":{"code":"failed","message":"命令没有完成"}}"#.utf8)
    }
}
