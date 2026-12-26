#if os(macOS)
import Foundation
import NetFS

/// An SMB share, mounted by the system for Aroha alone: read-only, in Aroha's own folder, not shown in Finder, and
/// without any window of the system. Its files are then read like any others.
actor ShareMount {
    /// "smb://nas.local/media/Anime": the share is the first part of the path, the rest a folder in it.
    struct Address: Equatable, Sendable {
        var host: String
        var share: String
        var folder: String

        /// `share` may be empty when the address has it already. Never keeps a user or password from the address.
        init?(_ address: String, share: String = "") {
            var text = address.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
            if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
            var parts = (text + "/" + share).split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard parts.count >= 2 else { return nil }
            let first = parts.removeFirst()
            host = first.split(separator: "@").last.map(String.init) ?? first
            self.share = parts.removeFirst()
            folder = parts.joined(separator: "/")
            guard !host.isEmpty, !parts.contains("..") else { return nil }
        }

        init?(url: String) {
            guard let known = URL(string: url), known.scheme == "smb" else { return nil }
            self.init((known.host(percentEncoded: false) ?? "") + (known.port.map { ":\($0)" } ?? "") + known.path(percentEncoded: false))
        }

        /// As it is saved and shown.
        var url: String { root + (folder.isEmpty ? "" : "/" + Self.encoded(folder)) }
        fileprivate var root: String { "smb://\(host)/\(Self.encoded(share))" }

        private static func encoded(_ path: String) -> String {
            path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        }
    }

    private let address: Address, step: @Sendable () throws -> URL
    private var running: Task<URL, any Error>?

    init(_ address: Address, user: String, password: String) {
        let point = Self.folder.appendingPathComponent(Self.point(address, user: user), isDirectory: true)
        self.init(address) { try Self.mount(address, user, password, at: point) }
    }

    /// `step`: mounts the share if it isn't, and says where its root is.
    init(_ address: Address, step: @escaping @Sendable () throws -> URL) { self.address = address; self.step = step }

    /// The folder to read, mounted now if it isn't.
    func folder() async throws -> URL {
        if let running { return try await running.value }
        let folder = address.folder, step = step
        let task = Task.detached {
            let root = try await withCheckedThrowingContinuation { (done: CheckedContinuation<URL, any Error>) in
                DispatchQueue.global(qos: .utility).async { done.resume(with: Result(catching: step)) }
            }
            return folder.isEmpty ? root : root.appendingPathComponent(folder, isDirectory: true)
        }
        running = task
        defer { running = nil }
        return try await task.value
    }

    // MARK: Where

    private static var folder: URL { ArohaPaths.appSupport.appendingPathComponent("Mounts", isDirectory: true) }

    /// One for every share and user. Libraries in the same share have it together, and another address is another place.
    static func point(_ address: Address, user: String) -> String { LibraryIndex.hash("\(address.host)/\(address.share)".lowercased() + "\n" + user) }

    /// What `account` needs mounted. nil: nothing.
    static func point(_ account: ServerAccount) -> String? {
        account.kind == .smb ? Address(url: account.url).map { point($0, user: account.userName ?? "") } : nil
    }

    struct Mounted { var place: String, kind: String, from: String }

    /// Where the share is mounted already: at `point`, or by Finder. Not where Aroha has it for somebody else: that one
    /// goes with its own libraries.
    static func find(_ address: Address, at point: URL, in table: [Mounted]) -> URL? {
        let own = [point.path, point.resolvingSymlinksInPath().path]
        if table.contains(where: { own.contains($0.place) }) { return point }
        let aroha = own.map { ($0 as NSString).deletingLastPathComponent + "/" }
        return table.last { entry in
            // "//user@host/share"
            let from = entry.from.drop { $0 == "/" }.split(separator: "@").last.map(String.init) ?? ""
            return entry.kind == "smbfs" && !aroha.contains { entry.place.hasPrefix($0) }
                && (from.removingPercentEncoding ?? from).caseInsensitiveCompare("\(address.host)/\(address.share)") == .orderedSame
        }.map { URL(fileURLWithPath: $0.place, isDirectory: true) }
    }

    /// Asks the table of mounts, which never waits for a server.
    private static func table() -> [Mounted] {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&list, MNT_NOWAIT)
        guard count > 0, let list else { return [] }
        defer { free(list) }
        return UnsafeBufferPointer(start: list, count: Int(count)).map {
            Mounted(place: text($0.f_mntonname), kind: text($0.f_fstypename), from: text($0.f_mntfromname))
        }
    }

    private static func text<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    // MARK: Mounting

    private static func mount(_ address: Address, _ user: String, _ password: String, at point: URL) throws -> URL {
        if let known = find(address, at: point, in: table()) { return known }
        guard let url = URL(string: address.root) else { throw LibraryFailure.badAddress }
        ArohaPaths.ensure(point)
        // The names of <NetFS/NetFS.h>, which Swift can't import.
        let open: NSMutableDictionary = ["UIOption": "NoUI"]
        if user.isEmpty { open["Guest"] = true }
        // Soft: a share that is gone gives an error instead of hanging every reader.
        let options: NSMutableDictionary = ["MountAtMountDir": true, "SoftMount": true, "MountFlags": Int(MNT_RDONLY | MNT_DONTBROWSE)]
        let code = NetFSMountURLSync(url as CFURL, point as CFURL, user.isEmpty ? nil : user as CFString,
                                     user.isEmpty ? nil : password as CFString, open, options, nil)
        if code == 0 { return point }
        // Mounted in Finder meanwhile, and the system won't do it twice.
        if code == EEXIST, let known = find(address, at: point, in: table()) { return known }
        Log.warn("library", "mounting a share failed: \(code)")
        switch code {
        case EAUTH, EACCES, EPERM, -5045, -5046, -5999, -6600: throw LibraryFailure.denied
        case ENOENT, -6003: throw LibraryFailure.gone
        default: throw LibraryFailure.offline
        }
    }

    /// Unmounts whatever Aroha has mounted besides `needed`. Never what Finder has.
    static func release(except needed: Set<String>) async {
        let folder = folder
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !needed.contains(name) {
                    let point = folder.appendingPathComponent(name).path
                    unmount(point, MNT_FORCE)
                    // Only an empty folder goes; a share that stayed mounted is left alone.
                    rmdir(point)
                }
                done.resume()
            }
        }
    }
}
#endif
