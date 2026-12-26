import Foundation
import Testing
@testable import ArohaCore

private let start = Date(timeIntervalSince1970: 1_790_000_000)

private final class Scratch {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-library-\(UUID().uuidString)")
    var root: URL { home.appendingPathComponent("disk") }
    let store: WorkStore
    init() {
        store = WorkStore(fileURL: home.appendingPathComponent("works.sqlite"))
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: home) }

    func add(_ path: String, day: Double = 0, size: Int = 9) {
        let file = root.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: Data(count: size), attributes: [.modificationDate: start + day * 86400])
    }
    func remove(_ path: String) { try? FileManager.default.removeItem(at: root.appendingPathComponent(path)) }
    func open(_ lookup: any LibraryLookup = FakeLookup([]), files: (any LibraryFiles)? = nil, downloads: LocalShows? = nil) -> LibraryClient {
        let account = ServerAccount(id: LibraryIndex.accountPrefix + "1", kind: .folder, name: "disk", url: root.path, userId: "", userName: nil, tokenRef: nil)
        return LibraryClient(account: account, files: files ?? FolderFiles(folder: root), home: home.appendingPathComponent("library"), store: store, lookup: lookup,
                             downloads: downloads ?? LocalShows(memory: home.appendingPathComponent("none.json"), store: store))
    }
}

private let frieren = [LibrarySubject.show(1, "葬送的芙莉莲", 28, "2023-09-29", ["Sousou no Frieren"]), .show(2, "葬送的芙莉莲 第二季", 10, "2026-01-16")]

private extension LibraryClient {
    func all(_ kinds: [ItemKind] = [.series], _ parent: String? = nil) async throws -> [MediaItem] {
        try await items(ItemQuery(parentId: parent, kinds: kinds)).items
    }
}

@Suite struct LibraryClientTests {
    @Test func aFolderBecomesShowsAndFilms() async throws {
        let scratch = Scratch(), client = scratch.open()
        for number in 1...3 { scratch.add("Show/Season 1/Show S01E0\(number).mkv") }
        scratch.add("Show/Season 2/01.mkv")
        scratch.add("Show/Specials/Show S00E01.mkv")
        scratch.add("Show/Season 1/Show S01E01.zh.ass")
        scratch.add("Films/Dune (2021)/Dune (2021).mkv")
        scratch.add("Films/Dune (2021)/poster.jpg")
        scratch.add("Films/Dune (2021)/sample.mkv")
        scratch.add("Films/Later (2022).mkv")
        scratch.add("Films/Later (2022).mkv.aria2")
        #expect(try await client.scan())
        #expect(try await client.libraries().map(\.itemId) == ["shows", "films"])
        let show = try #require(try await client.all().first)
        #expect(show.title == "Show" && show.user.unplayedCount == 5)
        let seasons = try await client.seasons(seriesId: show.ref.itemId)
        #expect(seasons.map(\.index) == [1, 2, 0])
        let first = try await client.episodes(seriesId: show.ref.itemId, seasonId: seasons[0].ref.itemId)
        #expect(first.map(\.index) == [1, 2, 3])
        let films = try await client.all([.movie], "films")
        #expect(films.map(\.title) == ["Dune"] && films[0].year == 2021)
        #expect(client.imageURL(for: films[0], kind: .primary).map { FileManager.default.fileExists(atPath: $0.path) } == true)
        #expect(try await client.search("dune", limit: 5).map(\.title) == ["Dune"])
        let source = try await client.playbackSource(for: first[0], startPosition: nil, audioStream: nil, subtitleStream: nil)
        #expect(source.url.lastPathComponent == "Show S01E01.mkv")
        #expect(source.streams.map(\.language) == ["chi"] && source.streams.first?.deliveryURL?.lastPathComponent == "Show S01E01.zh.ass")
        // Nothing changed.
        #expect(try await !client.scan())
    }

    @Test func aRangeSitsBetweenItsNeighbours() async throws {
        let scratch = Scratch(), client = scratch.open()
        for name in ["Show S01E01-E02", "Show S01E03", "Show S01E04"] { scratch.add("Show/Season 1/\(name).mkv") }
        _ = try await client.scan()
        let show = try #require(try await client.all().first)
        let list = try await client.episodes(seriesId: show.ref.itemId, seasonId: nil)
        #expect(list.map(\.title) == ["第 1–2 集", "第 3 集", "第 4 集"] && list[0].index == nil)
        scratch.store.recordProgress(list[0], position: 600, duration: 2800)
        #expect(try await client.homeSections().first?.items.map(\.id) == [list[0].id])
        scratch.store.recordFinished(list[0])
        #expect(scratch.store.state(of: list[0], server: .init()).played && !scratch.store.state(of: list[1], server: .init()).played)
        #expect(try await client.nextUp(seriesId: show.ref.itemId).map(\.id) == [list[1].id])
    }

    @Test func aRestartWithoutTheDiskShowsWhatWasThere() async throws {
        let scratch = Scratch()
        scratch.add("Show/Season 1/01.mkv")
        _ = try await scratch.open().scan()
        scratch.remove("")
        let later = scratch.open()
        let show = try #require(try await later.all().first)
        let episode = try #require(try await later.episodes(seriesId: show.ref.itemId, seasonId: nil).first)
        await #expect(throws: LibraryFailure.offline) { try await later.scan() }
        #expect(try await later.all().count == 1)
        await #expect(throws: LibraryFailure.offline) {
            try await later.playbackSource(for: episode, startPosition: nil, audioStream: nil, subtitleStream: nil)
        }
    }

    @Test func aFolderThatFailsKeepsItsFiles() async throws {
        let scratch = Scratch(), web = try await LibraryWeb()
        web.add("A/Season 1/01.mkv")
        web.add("B/Season 1/01.mkv")
        let client = scratch.open(files: WebDAVFiles(address: web.address, user: "", password: ""))
        _ = try await client.scan()
        web.fail("A")
        web.remove("B/Season 1/01.mkv")
        web.add("C/Season 1/01.mkv")
        _ = try await client.scan()
        #expect(try await client.all().map(\.title).sorted() == ["A", "C"])
    }

    @Test func progressIsOneWithEveryOtherCopy() async throws {
        let scratch = Scratch(), client = scratch.open(FakeLookup(frieren, sequels: [1: [2]], starts: [2: 29]))
        for number in 27...30 { scratch.add("动漫/葬送的芙莉莲/[G] Sousou no Frieren - \(number) [1080p].mkv") }
        _ = try await client.scan()
        #expect(try await client.matchNew())
        let show = try #require(try await client.all().first)
        #expect(show.title == "葬送的芙莉莲" && client.imageURL(for: show, kind: .primary) == LocalShows.cover(1))
        let list = try await client.episodes(seriesId: show.ref.itemId, seasonId: nil)
        scratch.store.recordFinished(list[2])
        #expect(scratch.store.watchedEpisodes(subject: 2) == [1] && scratch.store.watchedEpisodes(subject: 1).isEmpty)
        // The same episode among the downloads of 自动追番.
        var other = MediaItem(ref: ItemRef(serverId: LocalShows.serverId, itemId: "bgm2-2-1"), kind: .episode, title: "")
        (other.seriesId, other.seriesTitle, other.parentIndex, other.index) = ("bgm2", "葬送的芙莉莲", 2, 1)
        scratch.store.link(WorkPlace(server: LocalShows.serverId, series: "bgm2", season: 2), subject: 2, origin: .server, seriesTitle: "葬送的芙莉莲")
        #expect(scratch.store.state(of: other, server: .init()).played)
        #expect(scratch.store.match(other)?.work == scratch.store.match(list[2])?.work)
        // Nobody is waiting to be told.
        #expect(scratch.store.pending().isEmpty)
        #expect(try await !client.matchNew())
    }

    /// More files than its subject has episodes, and nothing that follows it.
    @Test func aSeasonThatOutgrewItsSubjectIsAskedForOnce() async throws {
        let lookup = FakeLookup([.show(1, "葬送的芙莉莲", 3, "2023-09-29")]), scratch = Scratch(), client = scratch.open(lookup)
        for number in 1...3 { scratch.add("动漫/葬送的芙莉莲/[G] 葬送的芙莉莲 - 0\(number) [1080p].mkv") }
        _ = try await client.scan()
        #expect(try await client.matchNew())
        scratch.add("动漫/葬送的芙莉莲/[G] 葬送的芙莉莲 - 04 [1080p].mkv")
        _ = try await client.scan()
        #expect(await client.hasNew())
        #expect(try await !client.matchNew())
        #expect(await !client.hasNew())
        let show = try #require(try await client.all().first)
        let list = try await client.episodes(seriesId: show.ref.itemId, seasonId: nil)
        #expect(scratch.store.match(list[0])?.subject == 1)
    }

    @Test func theDownloadFolderIsOneWithTheDownloads() async throws {
        let scratch = Scratch(), downloads = LocalShows(memory: scratch.home.appendingPathComponent("local.json"), store: scratch.store)
        downloads.root = scratch.root
        for number in 1...3 { scratch.add("药屋少女的呢喃 (2023)/Season 2/[G] 药屋少女的呢喃 (2023) S02E0\(number).mkv") }
        let played = try downloads.episode(path: "药屋少女的呢喃 (2023)/Season 2/[G] 药屋少女的呢喃 (2023) S02E01.mkv", subject: 9, title: "药屋少女的呢喃 (2023)", season: 2, number: 1)
        scratch.store.recordProgress(played, position: 600, duration: 1440)
        // Bangumi isn't asked at all.
        let lookup = FakeLookup([]), client = scratch.open(lookup, downloads: downloads)
        #expect(try await client.scan())
        let show = try #require(try await client.all().first)
        let list = try await client.episodes(seriesId: show.ref.itemId, seasonId: nil)
        #expect(scratch.store.state(of: list[0], server: .init()).position == 600)
        // One work and one episode, which is what the statistics count by.
        #expect(scratch.store.match(list[0]) .map { [$0.work.rawValue, "\($0.episode ?? 0)"] } == scratch.store.match(played).map { [$0.work.rawValue, "\($0.episode ?? 0)"] })
        scratch.store.recordFinished(list[0])
        #expect(scratch.store.state(of: played, server: .init()).played && scratch.store.watchedEpisodes(subject: 9) == [1])
        #expect(try await !client.matchNew())
        #expect(await lookup.words.isEmpty)
        #expect(try await !client.scan())
    }

    @Test func theUsersChoiceWinsAndStays() async throws {
        let lookup = FakeLookup([.show(21, "钢之炼金术师", 51, "2003-10-04"), .show(22, "钢之炼金术师", 64, "2009-04-05")])
        let scratch = Scratch(), client = scratch.open(lookup)
        for number in 1...3 { scratch.add("动漫/钢之炼金术师/[G] 钢之炼金术师 - 0\(number) [1080p].mkv") }
        _ = try await client.scan()
        _ = try await client.matchNew()
        let group = try #require(await client.groups(isOpen: true, words: "").first)
        #expect(group.status == .unmatched(.several) && group.candidates.count == 2 && group.files == 3)
        try await client.assign(group.id, lookup.all[1], start: nil)
        #expect(await client.openCount() == 0)
        let show = try #require(try await client.all().first)
        let episode = try #require(try await client.episodes(seriesId: show.ref.itemId, seasonId: nil).first)
        #expect(scratch.store.match(episode)?.subject == 22)
        scratch.add("动漫/钢之炼金术师/[G] 钢之炼金术师 - 04 [1080p].mkv")
        _ = try await client.scan()
        _ = try await client.matchNew()
        #expect(scratch.store.match(episode)?.subject == 22)
        // Another choice, then none.
        try await client.assign(group.id, lookup.all[0], start: nil)
        #expect(scratch.store.match(episode)?.subject == 21)
        await client.undo(group.id)
        #expect(scratch.store.match(episode)?.subject == nil)
        #expect(await client.openCount() == 1)
        await client.keep(group.id)
        #expect(await client.openCount() == 0)
        #expect(try await !client.matchNew())
    }

    @Test func aChosenStartCountsFromThere() async throws {
        let scratch = Scratch(), client = scratch.open(FakeLookup(frieren))
        for number in 29...30 { scratch.add("Frieren/[G] Frieren - \(number) [1080p].mkv") }
        _ = try await client.scan()
        let group = try #require(await client.groups(isOpen: false, words: "").first)
        try await client.assign(group.id, frieren[1], start: 29)
        let show = try #require(try await client.all().first)
        let list = try await client.episodes(seriesId: show.ref.itemId, seasonId: nil)
        #expect(list.map { scratch.store.match($0)?.episode } == [1, 2] && scratch.store.match(list[0])?.subject == 2)
    }

    /// Someone with films and series only has nothing to decide.
    @Test func ordinaryFilmsAndSeriesAreNotOpen() async throws {
        let lookup = FakeLookup(frieren), scratch = Scratch(), client = scratch.open(lookup)
        for name in ["Dune (2021)", "Heat (1995)", "Alien (1979)"] { scratch.add("Movies/\(name).mkv") }
        for number in 1...3 { scratch.add("The Wire/Season 1/The Wire S01E0\(number).mkv") }
        for number in 1...3 { scratch.add("动漫/没有的番/[G] 没有的番 - 0\(number) [1080p].mkv") }
        scratch.add("The Wire/Season 2/The Wire S01E09.mkv")
        _ = try await client.scan()
        #expect(await client.openCount() == 0)
        _ = try await client.matchNew()
        #expect(await client.groups(isOpen: true, words: "").map(\.title) == ["没有的番"])
        #expect(await client.groups(isOpen: false, words: "wire").count == 1)
        // Anime first, films not at all, and no name twice.
        #expect(await lookup.words.first == "没有的番")
        #expect(await !lookup.words.contains("Dune"))
        let asked = await lookup.words.count
        scratch.add("动漫/没有的番/[G] 没有的番 - 04 [1080p].mkv")
        _ = try await client.scan()
        _ = try await client.matchNew()
        #expect(await lookup.words.count == asked)
    }

    @Test func manyFilesComeInPages() async throws {
        let scratch = Scratch(), client = scratch.open()
        for number in 1...300 { scratch.add("Film \(number) (2001).mkv", day: Double(number)) }
        _ = try await client.scan()
        var query = ItemQuery(parentId: "films", kinds: [.movie], sort: .dateAdded, ascending: false, start: 120, limit: 120)
        let page = try await client.items(query)
        #expect(page.total == 300 && page.items.count == 120 && page.items.first?.title == "Film 180")
        query.start = 290
        #expect(try await client.items(query).items.count == 10)
    }

    @Test func favoritesAreKeptHere() async throws {
        let scratch = Scratch(), client = scratch.open()
        scratch.add("A (2001).mkv")
        scratch.add("B (2002).mkv")
        _ = try await client.scan()
        let film = try #require(try await client.all([.movie]).first)
        try await client.setFavorite(film.ref.itemId, true)
        var query = ItemQuery(kinds: [.movie])
        query.favoritesOnly = true
        #expect(try await scratch.open().items(query).items.map(\.title) == ["A"])
    }
}

// MARK: Accounts

/// How an earlier version reads the file.
private struct OldAccount: Decodable {
    enum Kind: String, Decodable { case emby, jellyfin, plex }
    let id: String, kind: Kind
}
private struct OldBackup: Decodable { let servers: [OldAccount]? }

@MainActor @Suite struct LibraryAccountTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-accounts-\(UUID().uuidString)")
    private let library = ServerAccount(id: LibraryIndex.accountPrefix + "x", kind: .webdav, name: "nas", url: "https://nas/dav", userId: "mira", userName: "mira", tokenRef: nil)

    @Test func anEarlierVersionStillReadsItsServers() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let manager = ServerManager(folder: home)
        manager.add(ServerAccount(id: "e", kind: .emby, name: "Emby", url: "https://e", userId: "u", userName: nil, tokenRef: nil))
        try manager.addLibrary(library, password: "")
        manager.add(ServerAccount(id: "p", kind: .plex, name: "Plex", url: "https://p", userId: "u", userName: nil, tokenRef: nil))
        manager.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        let old = try JSONDecoder().decode([OldAccount].self, from: Data(contentsOf: home.appendingPathComponent("servers.json")))
        #expect(old.map(\.id) == ["e", "p"])
        let store = WorkStore(fileURL: nil), home = home
        let again = ServerManager(folder: home, library: { account, password in
            LibraryClient.files(account, password: password).map {
                LibraryClient(account: account, files: $0, home: home, store: store, lookup: FakeLookup([]), downloads: LocalShows(memory: home, store: store))
            }
        })
        again.load()
        #expect(again.accounts.map(\.id) == [library.id, "e", "p"] && again.client(library.id) is LibraryClient)
        let backup = try SettingsBackup.exportJSON(includeServers: true, defaults: UserDefaults(suiteName: nil)!, accounts: again.accounts)
        #expect(try JSONDecoder().decode(OldBackup.self, from: backup).servers?.map(\.id) == ["e", "p"])
        again.remove(library.id)
        let last = ServerManager(folder: home)
        last.load()
        #expect(last.accounts.map(\.id) == ["e", "p"])
    }
}
