import CryptoKit
import Foundation
@preconcurrency import JavaScriptCore
import ArohaCore

/// `aroha.cache`: what a module wants to find again after a restart but could also make anew. One file for each key.
struct ScriptCache: Sendable {
    static let maxKey = 200, maxValue = 4 << 20

    /// Of this module alone.
    let folder: URL
    var limit = 64 << 20

    static func folder(of module: String, in root: URL) -> URL {
        root.appendingPathComponent(module.replacingOccurrences(of: "/", with: "_") + ".cache", isDirectory: true)
    }

    private func file(_ key: String) -> URL {
        folder.appendingPathComponent(SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    func get(_ key: String) -> Data? {
        let file = file(key)
        guard let data = try? Data(contentsOf: file) else { return nil }
        // The date says when it was last wanted.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    func set(_ key: String, _ value: Data) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let own = file(key)
        try value.write(to: own, options: .atomic)
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)).map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return (url: url, size: values?.fileSize ?? 0, date: values?.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.size }
        for old in files.sorted(by: { $0.date < $1.date }) where total > limit && old.url.lastPathComponent != own.lastPathComponent {
            try? FileManager.default.removeItem(at: old.url)
            total -= old.size
        }
    }

    func remove(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }

    /// One after the other for all modules: a `get` right after a `set` finds the new value.
    static let queue = DispatchQueue(label: "aroha.script-cache", qos: .userInitiated)

    func run<T: Sendable>(_ work: @escaping @Sendable (ScriptCache) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in Self.queue.async { done.resume(with: Result { try work(self) }) } }
    }
}

extension ScriptPlugin {
    func installCache(_ def: (String, Any) -> Void) {
        // The answer is a list, empty when there is nothing: a stored null is a value too.
        let ask: @convention(block) (JSValue, JSValue, JSValue, JSValue, JSValue) -> Void = { [weak self] verb, key, value, resolve, reject in
            MainActor.assumeIsolated {
                let verb = Self.text(verb), key = Self.text(key) ?? "", value = Self.text(value)
                self?.answer(resolve, reject) { plugin in
                    guard plugin.manifest.requires?.contains("cache") == true else { throw ScriptLibrary.Failure("manifest.json 的 requires 里没有 \"cache\"") }
                    guard !key.isEmpty, key.count <= ScriptCache.maxKey, key.unicodeScalars.count <= 4 * ScriptCache.maxKey else {
                        throw ScriptLibrary.Failure("cache 的名字要有 1 到 200 个字")
                    }
                    guard let host = plugin.context?.host else { throw CancellationError() }
                    let cache = ScriptCache(folder: ScriptCache.folder(of: plugin.manifest.id, in: host.caches))
                    switch verb {
                    case "get":
                        let found = try await cache.run { $0.get(key) }
                        return found.map { "[" + String(decoding: $0, as: UTF8.self) + "]" } ?? "[]"
                    case "set":
                        guard let data = value.map({ Data($0.utf8) }) else { throw ScriptLibrary.Failure("这个值不能存成 JSON") }
                        guard data.count <= ScriptCache.maxValue else { throw ScriptLibrary.Failure("cache 里一项最多 4 MB") }
                        do { try await cache.run { try $0.set(key, data) } } catch { throw ScriptLibrary.Failure("缓存写不进去") }
                    default: try await cache.run { $0.remove(key) }
                    }
                    return "[]"
                }
            }
        }
        def("cache", ask)
    }
}
