import Foundation

/// Why a server or a library gave nothing to play.
public enum CatalogTrouble: Sendable {
    case gone
    /// No connection, or not signed in.
    case unreachable
    /// It did answer.
    case other

    public init(_ error: any Error) {
        switch error {
        case MediaServerError.http(404, _), LibraryFailure.gone: self = .gone
        case MediaServerError.notSignedIn, MediaServerError.network, MediaServerError.http(401, _), MediaServerError.http(403, _),
             LibraryFailure.offline, LibraryFailure.denied, is URLError: self = .unreachable
        default: self = .other
        }
    }
}

/// Finds one film or episode by its name among the libraries and media servers. It never guesses: whatever is not the
/// only exact match comes back as candidates.
public struct CatalogFinder: Sendable {
    public struct Source: Sendable {
        public let id: String
        public let name: String
        /// nil: not signed in, so it cannot be asked.
        public let client: (any MediaServerClient)?
        public init(id: String, name: String, client: (any MediaServerClient)?) { self.id = id; self.name = name; self.client = client }

        /// In their order, with names that can be passed on. Without an alias a server may be called by its address, which
        /// is nobody else's business.
        public static func names(_ accounts: [ServerAccount]) -> [String] {
            var count: [ServerKind: Int] = [:]
            return accounts.map { account in
                count[account.kind, default: 0] += 1
                let alias = account.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !alias.isEmpty { return alias }
                return isAddress(account.name, of: account) ? "\(account.kind.displayName) \(count[account.kind] ?? 1)" : account.name
            }
        }

        private static func isAddress(_ name: String, of account: ServerAccount) -> Bool {
            if name.isEmpty || name == account.url { return true }
            if let host = URL(string: account.url)?.host, name.localizedCaseInsensitiveContains(host) { return true }
            // Another address of the same server: a host with dots, perhaps with a port, or a whole link.
            return name.range(of: #"://|^[\w-]+(\.[\w-]+)+(:\d+)?$"#, options: .regularExpression) != nil
        }
    }

    public enum Failure: Error, Sendable {
        case notFound
        /// `items`: films and series, or episodes when only the episode is unclear. `isExact`: each of them is what was
        /// asked for, by name.
        case ambiguous([MediaItem], isExact: Bool)
        /// These sources did not answer, and nothing else matched exactly.
        case unreachable([String], found: [MediaItem])
        /// A series was named without an episode.
        case episodeRequired(MediaItem, [MediaItem])
        case episodeNotFound(MediaItem, [MediaItem])
        /// A film has no episodes.
        case notASeries(MediaItem)
    }

    public struct Results: Sendable {
        public var items: [MediaItem]
        /// Names of the sources that did not answer.
        public var failed: [String]
    }

    private static let kinds: Set<ItemKind> = [.series, .movie, .video]
    private let sources: [Source]
    private let patience: Duration

    /// `patience`: how long one source may take.
    public init(_ sources: [Source], patience: Duration = .seconds(15)) { self.sources = sources; self.patience = patience }

    public func search(_ title: String, limit: Int = 50) async throws -> Results {
        let answers = await withTaskGroup(of: (Int, [MediaItem]?).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    (index, try? await ask(source) { try await Self.search(title, in: $0, limit: limit) })
                }
            }
            return await group.reduce(into: [Int: [MediaItem]?]()) { $0[$1.0] = .some($1.1) }
        }
        try Task.checkCancellation()
        var results = Results(items: [], failed: [])
        for (index, source) in sources.enumerated() {
            if let items = answers[index] ?? nil {
                results.items += items.filter { Self.kinds.contains($0.kind) }
            } else {
                results.failed.append(source.name)
            }
        }
        // Exact names first; the order of the sources otherwise.
        let key = LibraryName.key(title)
        results.items = results.items.filter { Self.isExact($0, title, key) } + results.items.filter { !Self.isExact($0, title, key) }
        return results
    }

    /// Servers compare letters as they are, so a title is asked for in both Chinese scripts.
    private static func search(_ title: String, in client: any MediaServerClient, limit: Int) async throws -> [MediaItem] {
        var words = [title]
        for script in ["Hant-Hans", "Hans-Hant"] {
            if let word = title.applyingTransform(StringTransform(script), reverse: false), !words.contains(word) { words.append(word) }
        }
        let answers = try await withThrowingTaskGroup(of: (Int, [MediaItem]).self) { group in
            for (index, word) in words.enumerated() { group.addTask { (index, try await client.search(word, limit: limit)) } }
            return try await group.reduce(into: [Int: [MediaItem]]()) { $0[$1.0] = $1.1 }
        }
        var seen: Set<ItemRef> = []
        return words.indices.flatMap { answers[$0] ?? [] }.filter { seen.insert($0.ref).inserted }
    }

    public func find(title: String, season: Int?, episode: Int?) async throws -> MediaItem {
        let results = try await search(title), key = LibraryName.key(title)
        let wantsEpisode = season != nil || episode != nil
        let fitting = wantsEpisode ? results.items.filter { $0.kind == .series } : results.items
        let exact = fitting.filter { Self.isExact($0, title, key) }
        if exact.count == 1 { return try await pick(exact[0], season: season, episode: episode) }
        if exact.isEmpty, !results.failed.isEmpty { throw Failure.unreachable(results.failed, found: fitting) }
        let candidates = exact.isEmpty ? fitting : exact
        throw candidates.isEmpty ? Failure.notFound : Failure.ambiguous(candidates, isExact: !exact.isEmpty)
    }

    /// `id`: `MediaItem.id`, as candidates carry it.
    public func find(id: String, season: Int?, episode: Int?) async throws -> MediaItem {
        guard let source = sources.first(where: { id.hasPrefix($0.id + "/") }) else { throw Failure.notFound }
        let item: MediaItem
        do {
            item = try await ask(source) { try await $0.item(String(id.dropFirst(source.id.count + 1))) }
        } catch {
            throw CatalogTrouble(error) == .gone ? Failure.notFound : Failure.unreachable([source.name], found: [])
        }
        return try await pick(item, season: season, episode: episode)
    }

    private func pick(_ item: MediaItem, season: Int?, episode: Int?) async throws -> MediaItem {
        guard item.kind == .series else {
            guard item.kind.isPlayable else { throw Failure.notFound }
            if season != nil || episode != nil { throw Failure.notASeries(item) }
            return item
        }
        guard let source = sources.first(where: { $0.id == item.ref.serverId }) else { throw Failure.notFound }
        let all: [MediaItem]
        do {
            all = try await ask(source) { try await $0.episodes(seriesId: item.ref.itemId, seasonId: nil) }
        } catch {
            throw CatalogTrouble(error) == .gone ? Failure.notFound : Failure.unreachable([source.name], found: [item])
        }
        guard let episode else { throw Failure.episodeRequired(item, all) }
        let found = all.filter { candidate in
            // Without a season, specials only count when they are asked for.
            guard candidate.index == episode else { return false }
            return season.map { (candidate.parentIndex ?? 1) == $0 } ?? (candidate.parentIndex != 0)
        }
        if found.count > 1 { throw Failure.ambiguous(found, isExact: true) }
        guard let only = found.first else { throw Failure.episodeNotFound(item, all) }
        return only
    }

    private static func isExact(_ item: MediaItem, _ title: String, _ key: String) -> Bool {
        [item.title, item.originalTitle].contains { name in
            guard let name else { return false }
            // A name of signs alone has no key.
            return key.isEmpty ? name == title : LibraryName.key(name) == key
        }
    }

    private func ask<T: Sendable>(_ source: Source, _ work: @escaping @Sendable (any MediaServerClient) async throws -> T) async throws -> T {
        guard let client = source.client else { throw MediaServerError.notSignedIn }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work(client) }
            group.addTask { [patience] in
                try await Task.sleep(for: patience)
                throw MediaServerError.network("timeout")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }
}
