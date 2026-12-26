import Foundation
import Observation

/// What is typed to add or change a library.
public enum LibraryEntryForm: Hashable, Sendable {
    case folder(URL)
    /// `address`: "nas.local", "smb://nas.local/media" or "\\nas\media". `share` may be empty when the address has it.
    case smb(address: String, share: String, user: String, password: String)
    case webDAV(address: String, user: String, password: String)
}

/// How a library is doing.
public struct LibraryState: Equatable, Sendable {
    public enum Work: Equatable, Sendable {
        case idle
        /// Files found so far.
        case scanning(files: Int)
        /// Looking up works on Bangumi.
        case matching(done: Int, total: Int)
    }
    public var work = Work.idle
    /// The last scan that got through. nil: never.
    public var scanned: Date?
    /// Why the last scan failed, a sentence to show. The library can still be looked at.
    public var problem: String?
    public var isOffline = false
    public var shows = 0
    public var films = 0
    public var unmatched = 0
    public init() {}
}

/// Files that belong together: one season, or one film.
public struct LibraryGroup: Identifiable, Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case matched(subject: Int, title: String)
        /// The user said so.
        case assigned(subject: Int, title: String)
        /// The user said that it is no anime.
        case kept
        case unmatched(Reason)
    }
    public enum Reason: String, Codable, Hashable, Sendable {
        /// Not looked up yet, or Bangumi couldn't be reached.
        case waiting
        /// Bangumi has nothing of that name and season.
        case nothing
        /// Two or more works fit equally well.
        case several
        /// The name is there, but the year or the number of episodes doesn't fit.
        case mismatch
        /// File and folder say different things.
        case contradiction
        /// There is a season or part in the name that can't be read.
        case unreadable
        /// Only files with several episodes each.
        case range
    }
    public let id: String
    public var title: String
    /// nil for a film.
    public var season: Int?
    public var year: Int?
    /// As they were read, in order.
    public var episodes: [Int]
    public var files: Int
    /// Below the source.
    public var folder: String
    public var status: Status
    /// The likeliest works, for one click.
    public var candidates: [LibrarySubject]
}

public struct LibraryGroupPage: Sendable {
    public var groups: [LibraryGroup]
    public var total: Int
}

/// The libraries on this Mac and in its network: adding them, scanning in the background, and what couldn't be matched.
/// They are accounts of `ServerManager` like any server, and are looked at through `MediaServerClient`.
@MainActor @Observable
public final class LibraryCenter {
    public static let shared = LibraryCenter()
    /// Posted on the main actor after a scan or a match changed what a library shows.
    public static let changed = Notification.Name("aroha.libraryChanged")

    public private(set) var states: [String: LibraryState] = [:]
    @ObservationIgnored private var jobs: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var ends: [String: ContinuousClock.Instant] = [:]
    /// The shares of libraries that are just being tried, by library.
    @ObservationIgnored private var checking: [String: String] = [:]
    @ObservationIgnored private let servers: @MainActor () -> ServerManager

    public init(servers: @escaping @MainActor () -> ServerManager = { .shared }) { self.servers = servers }

    public func state(_ id: String) -> LibraryState { states[id] ?? LibraryState() }

    /// For tests: whether a scan is under way or about to begin.
    func isBusy(_ id: String) -> Bool { jobs[id] != nil }

    private func client(_ id: String) -> LibraryClient? { servers().client(id) as? LibraryClient }

    // MARK: Sources

    /// Opens the source once, then adds it and starts scanning. Throws a sentence to show.
    @discardableResult
    public func add(_ form: LibraryEntryForm, name: String? = nil) async throws -> ServerAccount {
        let (account, password) = try await checked(form, id: LibraryIndex.accountPrefix + UUID().uuidString.lowercased(), name: name)
        try servers().addLibrary(account, password: password)
        start(account.id, byHand: false)
        return account
    }

    /// The same check. The library keeps everything the user decided about it. An empty password keeps the saved one.
    public func update(_ id: String, _ form: LibraryEntryForm, name: String? = nil) async throws {
        var form = form
        let saved = Credentials.password(for: id) ?? ""
        switch form {
        case .smb(let address, let share, let user, ""): form = .smb(address: address, share: share, user: user, password: saved)
        case .webDAV(let address, let user, ""): form = .webDAV(address: address, user: user, password: saved)
        default: break
        }
        let (account, password) = try await checked(form, id: id, name: name, saved: saved)
        stop(id)
        let old = client(id)?.book
        try servers().addLibrary(account, password: password)
        await old?.close()
        await releaseShares()
        start(id, byHand: false)
    }

    private func checked(_ form: LibraryEntryForm, id: String, name: String?, saved: String = "") async throws -> (ServerAccount, password: String) {
        let kind: ServerKind, url: String, title: String, login: (user: String, password: String)
        switch form {
        case .folder(let folder):
            (kind, url, title, login) = (.folder, folder.standardizedFileURL.path, folder.lastPathComponent, ("", ""))
        case .smb(let address, let share, let user, let password):
            #if os(macOS)
            guard let place = ShareMount.Address(address, share: share) else { throw LibraryFailure.badAddress }
            (kind, url, login) = (.smb, place.url, (user, password))
            title = place.folder.split(separator: "/").last.map(String.init) ?? place.share
            #else
            throw LibraryFailure.badAddress
            #endif
        case .webDAV(let address, let user, let password):
            (kind, url, login) = (.webdav, WebDAVFiles.cleaned(address), (user, password))
            guard let host = URL(string: url)?.host else { throw LibraryFailure.badAddress }
            title = host
        }
        let alias = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let account = ServerAccount(id: id, kind: kind, name: title, url: url, userId: login.user, userName: login.user.isEmpty ? nil : login.user,
                                    tokenRef: nil, displayName: alias.isEmpty ? nil : alias)
        guard let files = LibraryClient.files(account, password: login.password) else { throw LibraryFailure.badAddress }
        #if os(macOS)
        // A share that is mounted already would take any password.
        if login.password != saved { await releaseShares(besides: id) }
        checking[id] = ShareMount.point(account)
        defer { checking[id] = nil }
        #endif
        do { _ = try await files.list("") } catch {
            checking[id] = nil
            await releaseShares()
            throw error
        }
        return (account, login.password)
    }

    /// Unmounts what no library needs any more. `besides`: as if this one weren't there.
    private func releaseShares(besides id: String? = nil) async {
        #if os(macOS)
        await ShareMount.release(except: Self.shares(servers().accounts.filter { $0.id != id }, checking.values))
        #endif
    }

    #if os(macOS)
    static func shares(_ accounts: [ServerAccount], _ checking: some Sequence<String>) -> Set<String> {
        Set(accounts.compactMap(ShareMount.point)).union(checking)
    }
    #endif

    /// What to fill into the form. Never with the password.
    public func form(_ id: String) -> LibraryEntryForm? {
        guard let account = servers().accounts.first(where: { $0.id == id }) else { return nil }
        let user = account.userName ?? ""
        switch account.kind {
        case .folder: return .folder(URL(fileURLWithPath: account.url, isDirectory: true))
        case .webdav: return .webDAV(address: account.url, user: user, password: "")
        case .smb: return .smb(address: account.url.removingPercentEncoding ?? account.url, share: "", user: user, password: "")
        default: return nil
        }
    }

    /// Files stay where they are; only what Aroha knows about them goes.
    public func remove(_ id: String) {
        guard id.hasPrefix(LibraryIndex.accountPrefix) else { return }
        stop(id)
        states[id] = nil
        ends[id] = nil
        let book = client(id)?.book, home = LibraryClient.home(id)
        servers().remove(id)
        Task.detached(priority: .utility) {
            // A lookup may still be on its way and would write the file again.
            await book?.close()
            try? FileManager.default.removeItem(at: home)
        }
        Task { await releaseShares() }
    }

    // MARK: Scanning

    /// Scans what wasn't scanned in the last hours. `force`: the user asked for it, so what was scanned in the last
    /// minute without a problem is left out.
    public func refresh(force: Bool = false) {
        for account in servers().accounts where account.kind.isLibrary {
            let wait: Duration = !force ? .seconds(3 * 3600) : state(account.id).problem == nil ? .seconds(60) : .zero
            if ends[account.id].map({ $0.duration(to: .now) > wait }) ?? true { start(account.id, byHand: force) }
        }
    }

    /// The user asks for a scan. One that is running goes on. Only such a scan believes that a source has no files left.
    public func scan(_ id: String) { start(id, byHand: true) }

    private func start(_ id: String, byHand: Bool) {
        guard jobs[id] == nil, let client = client(id) else { return }
        let token = UUID()
        jobs[id] = (token, Task(priority: .utility) { [weak self] in await self?.run(id, client, token, byHand) })
    }

    public func stop(_ id: String) {
        jobs.removeValue(forKey: id)?.task.cancel()
        states[id]?.work = .idle
    }

    private func set(_ id: String, _ token: UUID, _ change: (inout LibraryState) -> Void) {
        // Stopped, or another scan has taken over.
        guard jobs[id]?.token == token else { return }
        change(&states[id, default: LibraryState()])
    }

    private func count(_ id: String, _ client: LibraryClient) async {
        let (index, shelf) = await client.book.read(), open = await client.openCount()
        var state = states[id] ?? LibraryState()
        (state.scanned, state.shows, state.films, state.unmatched) = (index.scanned, shelf.shows.count, shelf.films.count, open)
        states[id] = state
    }

    private func run(_ id: String, _ client: LibraryClient, _ token: UUID, _ byHand: Bool) async {
        await count(id, client)
        do {
            set(id, token) { ($0.work, $0.problem) = (.scanning(files: 0), nil) }
            let isChanged = try await client.scan(byHand: byHand) { files in
                Task { @MainActor in self.set(id, token) { if case .scanning = $0.work { $0.work = .scanning(files: files) } } }
            }
            let isPartial = await client.book.read().index.isPartial
            set(id, token) { ($0.isOffline, $0.problem) = (false, isPartial ? "有的文件夹现在读不到" : nil) }
            servers().unreachable.remove(id)
            await count(id, client)
            if isChanged { NotificationCenter.default.post(name: Self.changed, object: nil) }
            // Batch after batch, so that a big library shows its first works soon.
            while !Task.isCancelled {
                let isFound = try await client.matchNew(limit: 40) { done, total in
                    Task { @MainActor in self.set(id, token) { if $0.work != .idle { $0.work = .matching(done: done, total: total) } } }
                }
                await count(id, client)
                if isFound { NotificationCenter.default.post(name: Self.changed, object: nil) }
                if await !client.hasNew() { break }
            }
        } catch is CancellationError {
        } catch {
            Log.warn("library", "a scan ended early: \(error.localizedDescription)")
            if case .scanning = states[id]?.work {
                set(id, token) {
                    $0.isOffline = error as? LibraryFailure == .offline
                    $0.problem = (error as? LibraryFailure ?? .offline).errorDescription
                }
                servers().unreachable.insert(id)
            }
        }
        guard jobs[id]?.token == token else { return }
        states[id]?.work = .idle
        ends[id] = .now
        jobs[id] = nil
    }

    /// Where a film or an episode is, below its source, and its size in bytes. nil for anything else.
    public func file(_ item: ItemRef) async -> (path: String, size: Int64)? {
        await client(item.serverId)?.file(item.itemId).map { ($0.path, $0.size) }
    }

    // MARK: Matching by hand

    /// `isOpen`: only what the user should decide, else everything. `words`: part of a title or folder.
    public func groups(_ id: String, isOpen: Bool = true, words: String = "", start: Int = 0, limit: Int = 100) async -> LibraryGroupPage {
        guard let client = client(id) else { return LibraryGroupPage(groups: [], total: 0) }
        let all = await client.groups(isOpen: isOpen, words: words)
        return LibraryGroupPage(groups: Array(all.dropFirst(start).prefix(limit)), total: all.count)
    }

    /// The paths of a group.
    public func files(_ group: String, in id: String) async -> [String] { await client(id)?.paths(group) ?? [] }

    public func search(_ words: String) async throws -> [LibrarySubject] { try await LibraryBangumi.shared.search(words) }

    /// `start`: which of the files' numbers is the subject's first episode. nil: found out from Bangumi's own count.
    public func assign(_ group: String, in id: String, to subject: LibrarySubject, start: Int? = nil) async throws {
        guard let client = client(id) else { throw LibraryFailure.gone }
        try await client.assign(group, subject, start: start)
        await decided(id, client)
    }

    /// 「不是动画」: keeps the name of the files.
    public func keep(_ group: String, in id: String) async {
        guard let client = client(id) else { return }
        await client.keep(group)
        await decided(id, client)
    }

    /// Takes back `assign` or `keep`. What was found by itself counts again.
    public func undo(_ group: String, in id: String) async {
        guard let client = client(id) else { return }
        await client.undo(group)
        await decided(id, client)
    }

    private func decided(_ id: String, _ client: LibraryClient) async {
        await count(id, client)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}
