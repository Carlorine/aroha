import Foundation

/// One file or folder. `path` is below the source's root, with "/" and without one at the start.
struct LibraryEntry: Hashable, Sendable {
    var path: String
    var isFolder: Bool
    var size: Int64
    var date: Date

    var name: String { (path as NSString).lastPathComponent }
}

enum LibraryFailure: LocalizedError, Equatable {
    /// The disk isn't there, the computer or the network doesn't answer.
    case offline
    case denied
    case gone
    case badAddress
    case answer(Int)

    var errorDescription: String? {
        switch self {
        case .offline: "现在连不上这个来源"
        case .denied: "用户名或密码不对，或者没有权限"
        case .gone: "文件已经不在原来的位置"
        case .badAddress: "地址不正确"
        case .answer(let code): "对方返回了错误 \(code)"
        }
    }
}

/// Where the files of a library are: a folder, a share or a WebDAV address. Only ever read.
protocol LibraryFiles: Sendable {
    /// What is directly in a folder, "" for the root. Hidden entries and links are left out.
    func list(_ folder: String) async throws -> [LibraryEntry]
    /// A small file as a whole.
    func data(_ path: String) async throws -> Data
    /// What the player opens. The login is apart from the address and the headers, which can end up on another server.
    func address(_ path: String) async throws -> LibraryAddress
}

struct LibraryAddress: Sendable {
    var url: URL
    var headers: [String: String] = [:]
    var login: StreamLogin?
}

/// A folder on this Mac, or a share once it is mounted. `root` may take a while: it mounts.
struct FolderFiles: LibraryFiles {
    let root: @Sendable () async throws -> URL
    /// Disks can be asleep and shares can hang. That must not hold a thread that Swift's tasks need.
    private static let disk = DispatchQueue(label: "aroha.library.disk", qos: .utility, attributes: .concurrent)

    init(root: @escaping @Sendable () async throws -> URL) { self.root = root }
    init(folder: URL) { root = { folder } }

    private static func onDisk<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in disk.async { done.resume(with: Result(catching: work)) } }
    }

    func list(_ folder: String) async throws -> [LibraryEntry] {
        let root = try await root()
        return try await Self.onDisk {
            let place = folder.isEmpty ? root : root.appendingPathComponent(folder)
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            let found: [URL]
            do {
                found = try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: Array(keys),
                                                                    options: .skipsHiddenFiles)
            } catch {
                guard !folder.isEmpty, FileManager.default.fileExists(atPath: root.path) else {
                    throw (error as? CocoaError)?.code == .fileReadNoPermission ? LibraryFailure.denied : .offline
                }
                switch (error as? CocoaError)?.code {
                case .fileReadNoPermission: throw LibraryFailure.denied
                case .fileReadNoSuchFile, .fileNoSuchFile: throw LibraryFailure.gone
                // A damaged disk or a share that dropped out: that says nothing about the files.
                default: throw LibraryFailure.answer((error as NSError).code)
                }
            }
            return found.compactMap { url in
                // A link is neither a folder nor a regular file here.
                guard let info = try? url.resourceValues(forKeys: keys), info.isDirectory == true || info.isRegularFile == true else { return nil }
                let name = url.lastPathComponent
                return LibraryEntry(path: folder.isEmpty ? name : folder + "/" + name, isFolder: info.isDirectory == true,
                                    size: Int64(info.fileSize ?? 0), date: info.contentModificationDate ?? .distantPast)
            }
        }
    }

    func data(_ path: String) async throws -> Data {
        let file = try await root().appendingPathComponent(path)
        return try await Self.onDisk { try Data(contentsOf: file) }
    }

    func address(_ path: String) async throws -> LibraryAddress {
        let root = try await root()
        return try await Self.onDisk {
            let file = root.appendingPathComponent(path)
            if FileManager.default.isReadableFile(atPath: file.path) { return LibraryAddress(url: file) }
            throw FileManager.default.fileExists(atPath: root.path) ? LibraryFailure.gone : .offline
        }
    }
}
