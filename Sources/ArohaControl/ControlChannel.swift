import Foundation

/// What the app and the command line tool agree on: one line of JSON each way over a socket file. `watch` is answered with
/// as many lines as there are changes.
public enum ControlChannel {
    public static let moduleID = "aroha.control"
    /// Starts the app straight into the player.
    public static let openDirectly = "--open-directly"
    /// Asks for the state now and after every change, instead of an action.
    public static let watch = "watch"
    public static let largestRequest = 64 << 10
    static let largestReply = 8 << 20
    public static let defaultTimeout = 60.0

    /// Named after the app, so that a copy with another id has a channel of its own. A digest, because the path of a
    /// socket has very little room.
    public static func socket(bundleID: String, support: URL? = nil) -> URL {
        let support = support ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aroha", isDirectory: true)
        let digest = bundleID.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return support.appendingPathComponent("control", isDirectory: true).appendingPathComponent(String(format: "%08x.sock", digest))
    }

    /// nil when the path is too long for a socket.
    public static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    /// A connected socket, or the `errno` that says why there is none.
    public static func connect(_ path: String) -> Result<Int32, POSIXError> {
        guard var address = address(path) else { return .failure(POSIXError(.ENAMETOOLONG)) }
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { return .failure(failure()) }
        quiet(socket)
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard status == 0 else {
            let reason = failure()
            close(socket)
            return .failure(reason)
        }
        return .success(socket)
    }

    public static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    /// Writing to somebody who has gone is an error, not the end of the process. Programs started from here don't inherit it.
    public static func quiet(_ socket: Int32) {
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
    }

    public enum Line: Equatable { case line(Data), tooLong, broken, late }

    /// Reads up to the first line break. `seconds` is for the whole line, however slowly it drips in.
    public static func readLine(_ socket: Int32, limit: Int, seconds: Double) -> Line {
        let end = ContinuousClock.now + .seconds(seconds)
        var data = Data(), chunk = [UInt8](repeating: 0, count: 16 << 10)
        while true {
            guard wait(socket, POLLIN, until: end) else { return .late }
            let count = recv(socket, &chunk, chunk.count, MSG_DONTWAIT)
            if count < 0, errno == EAGAIN || errno == EINTR { continue }
            guard count > 0 else { return .broken }
            if let stop = chunk[..<count].firstIndex(of: 10) {
                data.append(contentsOf: chunk[..<stop])
                return data.count > limit ? .tooLong : .line(data)
            }
            data.append(contentsOf: chunk[..<count])
            if data.count > limit { return .tooLong }
        }
    }

    @discardableResult
    public static func writeLine(_ socket: Int32, _ line: Data, seconds: Double) -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        let bytes = [UInt8](line) + [10]
        var sent = 0
        while sent < bytes.count {
            guard wait(socket, POLLOUT, until: end) else { return false }
            let count = bytes[sent...].withUnsafeBytes { send(socket, $0.baseAddress, $0.count, MSG_DONTWAIT) }
            if count < 0, errno == EAGAIN || errno == EINTR { continue }
            guard count > 0 else { return false }
            sent += count
        }
        return true
    }

    private static func wait(_ socket: Int32, _ events: Int32, until end: ContinuousClock.Instant) -> Bool {
        while true {
            let left = ContinuousClock.now.duration(to: end)
            guard left > .zero else { return false }
            var entry = pollfd(fd: socket, events: Int16(events), revents: 0)
            let status = poll(&entry, 1, Int32(min(left / .milliseconds(1), 60_000)) + 1)
            if status > 0 { return true }
            if status < 0, errno != EINTR { return false }
        }
    }
}
