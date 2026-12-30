import Foundation
import Testing
@testable import ArohaControl
@testable import ArohaCore
@testable import ArohaPlayer
@testable import ArohaPlugins
@testable import ArohaPluginSDK

/// A media server with the shows it is given, two seasons of three episodes each.
private final class Shelf: MediaServerClient, @unchecked Sendable {
    let account: ServerAccount
    let titles: [ItemKind: [String]]
    let isDown: Bool
    /// How long a search takes.
    let delay: Duration

    init(_ id: String, shows: [String] = [], films: [String] = [], isDown: Bool = false, delay: Duration = .zero) {
        account = ServerAccount(id: id, kind: .emby, name: id, url: "http://\(id).invalid", userId: "u", userName: nil, tokenRef: nil)
        titles = [.series: shows, .movie: films]
        self.isDown = isDown
        self.delay = delay
    }

    var source: CatalogFinder.Source { .init(id: account.id, name: account.id, client: self) }

    private func all() throws -> [MediaItem] {
        if isDown { throw MediaServerError.network("down") }
        return titles.flatMap { kind, names in
            names.enumerated().map { MediaItem(ref: ItemRef(serverId: account.id, itemId: "\(kind.rawValue)\($0.offset)"), kind: kind, title: $0.element) }
        }
    }

    /// By the letters as they are, as servers do.
    func search(_ term: String, limit: Int) async throws -> [MediaItem] {
        try await Task.sleep(for: delay)
        return try all().filter { $0.title.localizedCaseInsensitiveContains(term) }
    }
    func item(_ id: String) async throws -> MediaItem {
        guard let item = try all().first(where: { $0.ref.itemId == id }) else { throw MediaServerError.http(404, nil) }
        return item
    }
    func episodes(seriesId: String, seasonId: String?) async throws -> [MediaItem] {
        let show = try await item(seriesId)
        return [0, 1, 2].flatMap { season in
            (1...3).map { number in
                var item = MediaItem(ref: ItemRef(serverId: account.id, itemId: "\(seriesId)-\(season)-\(number)"), kind: .episode, title: "E")
                item.seriesId = seriesId
                item.seriesTitle = show.title
                item.parentIndex = season
                // Numbered through, as many anime are: the second season begins with 4.
                item.index = season == 2 ? number + 3 : number
                item.user.position = 777
                return item
            }
        }
    }

    private var no: MediaServerError { .unsupported("test") }
    func items(_ query: ItemQuery) async throws -> ItemPage { throw no }
    func libraries() async throws -> [Library] { throw no }
    func homeSections() async throws -> [HomeSection] { throw no }
    func children(of id: String) async throws -> [MediaItem] { throw no }
    func seasons(seriesId: String) async throws -> [MediaItem] { throw no }
    func nextUp(seriesId: String?) async throws -> [MediaItem] { throw no }
    func similar(to id: String) async throws -> [MediaItem] { throw no }
    func genres(parentId: String?) async throws -> [String] { throw no }
    func imageURL(itemId: String, kind: ImageKind, tag: String?, index: Int, maxWidth: Int?) -> URL? { nil }
    func personImageURL(_ person: Person, maxWidth: Int?) -> URL? { nil }
    func playbackSource(for item: MediaItem, startPosition: Double?, audioStream: Int?, subtitleStream: Int?) async throws -> PlaybackSource { throw no }
    func report(_ report: PlaybackReport, source: PlaybackSource, position: Double, paused: Bool) async {}
    func setPlayed(_ itemId: String, _ played: Bool) async throws {}
    func setFavorite(_ itemId: String, _ favorite: Bool) async throws {}
}

@MainActor private final class Played {
    var items: [(id: String, position: Double?)] = []
}

@MainActor private func actions(_ shelves: [Shelf], _ played: Played) -> ControlActions {
    var actions = ControlActions()
    actions.sources = { shelves.map(\.source) }
    actions.unread = { false }
    actions.readLibraries = {}
    actions.hasWindow = { true }
    actions.reopen = {}
    actions.start = { item, position, _ in played.items.append((item.id, position)); return false }
    actions.allowsHistory = { false }
    actions.history = ViewingHistory(fileURL: URL(fileURLWithPath: "/nowhere/history.sqlite"))
    actions.pause = .milliseconds(10)
    return actions
}

@MainActor private func run(_ actions: ControlActions, _ name: String, _ arguments: [String: ActionValue]) async throws -> ActionValue {
    let action = try #require(actions.all.first { $0.name == name })
    try action.check(arguments)
    return try await action.run(arguments)
}

@MainActor private func failure(_ actions: ControlActions, _ name: String, _ arguments: [String: ActionValue]) async -> ActionError? {
    do { _ = try await run(actions, name, arguments); return nil } catch { return error as? ActionError }
}

@MainActor @Suite struct ControlOpenTests {
    @Test func theOnlyExactTitlePlays() async throws {
        let played = Played()
        let shelf = Shelf("a", shows: ["SHOW！", "Show Extra"])
        let answer = try await run(actions([shelf], played), "open",
                                   ["title": .string("show"), "episode": .number(5), "position": .number(90)])
        #expect(played.items.map(\.id) == ["a/series0-2-2"])
        #expect(played.items.first?.position == 90)
        #expect(answer["item"]?["season"] == .number(2) && answer["item"]?["episode"] == .number(5))
    }

    @Test(arguments: [("进击的巨人", "進擊的巨人"), ("進擊的巨人", "进击的巨人")])
    func eitherChineseScriptFindsTheTitle(_ typed: String, _ held: String) async throws {
        let played = Played()
        _ = try await run(actions([Shelf("a", films: [held])], played), "open", ["title": .string(typed)])
        #expect(played.items.map(\.id) == ["a/movie0"])
        // Found in both ways, it still counts once.
        let found = try await run(actions([Shelf("a", films: ["show"])], played), "search", ["title": .string("Show")])
        #expect(found["total"] == .number(1))
    }

    @Test func aLibraryBeingReadCanSettleTheMatter() async throws {
        // Until it is read, others offer something similar or don't answer: no reason to give up yet.
        for other in [Shelf("b", films: ["Film Extra"]), Shelf("b", isDown: true)] {
            let played = Played(), begun = ContinuousClock.now
            var reading = actions([], played)
            let full = Shelf("a", films: ["Film"]), empty = Shelf("a")
            reading.sources = { [ContinuousClock.now - begun > .milliseconds(200) ? full.source : empty.source, other.source] }
            reading.unread = { ContinuousClock.now - begun < .milliseconds(300) }
            _ = try await run(reading, "open", ["title": .string("Film")])
            #expect(played.items.map(\.id) == ["a/movie0"])
        }
    }

    @Test func runningOutOfTimeIsNotTheServersFault() async {
        var slow = actions([Shelf("a", films: ["Film"], delay: .seconds(5))], Played())
        #expect(await failure(slow, "open", ["title": .string("Film"), "timeout": .number(1)])?.code == "timeout")
        slow.unread = { true }
        let reading = await failure(slow, "open", ["title": .string("Film"), "timeout": .number(1)])
        #expect(reading?.code == "not_ready" && reading?.details["stillReading"] == .bool(true))
    }

    @Test func whatTheServerSaysIsPassedOnAsItIs() async {
        let cases: [(any Error, String)] = [
            (LibraryFailure.gone, "not_found"), (MediaServerError.http(404, nil), "not_found"),
            (MediaServerError.unsupported("http://nas.invalid"), "playback_failed"), (MediaServerError.decoding(""), "playback_failed"),
            (MediaServerError.http(500, "http://nas.invalid"), "playback_failed"), (MediaServerError.network("http://nas.invalid"), "server_unreachable"),
            (MediaServerError.notSignedIn, "server_unreachable"), (LibraryFailure.offline, "server_unreachable"),
        ]
        for (error, code) in cases {
            var all = actions([Shelf("a", films: ["Film"])], Played())
            all.start = { _, _, _ in throw error }
            let answer = await failure(all, "open", ["title": .string("Film")])
            #expect(answer?.code == code && answer?.message.contains("nas") == false, "\(error)")
        }
    }

    @Test func serversAreNotCalledByTheirAddress() {
        func account(_ name: String, _ url: String, alias: String? = nil, _ kind: ServerKind = .emby) -> ServerAccount {
            ServerAccount(id: name, kind: kind, name: name, url: url, userId: "", userName: nil, tokenRef: nil, displayName: alias)
        }
        let names = CatalogFinder.Source.names([
            account("客厅", "http://nas.local:8096"), account("nas.local", "http://nas.local:8096"),
            account("https://media.example.com/emby", "https://media.example.com/emby"), account("192.168.1.2:8096", "http://10.0.0.1"),
            account("dav.example.com", "https://dav.example.com/x", .webdav), account("nas.local", "http://nas.local", alias: " 书房 "),
            account("番剧", "/Users/me/番剧", .folder),
        ])
        #expect(names == ["客厅", "Emby 2", "Emby 3", "Emby 4", "WebDAV 1", "书房", "番剧"])
    }

    @Test func inARoomTheWindowIsLeftAloneAndThatIsSaid() async throws {
        var all = actions([Shelf("a", films: ["Film"])], Played())
        all.start = { _, _, _ in true }
        let answer = try await run(all, "open", ["title": .string("Film"), "place": .string("center")])
        #expect(answer["sentToRoom"] == .bool(true) && answer["windowError"]?.string?.isEmpty == false)
        #expect(try await run(all, "open", ["title": .string("Film")])["windowError"] == nil)
    }

    @Test func whatIsUnclearComesBackAsCandidates() async throws {
        let played = Played()
        let two = actions([Shelf("a", shows: ["Show"]), Shelf("b", shows: ["Show"])], played)
        let same = await failure(two, "open", ["title": .string("Show"), "episode": .number(1)])
        #expect(same?.code == "ambiguous")
        let ids = same?.details["candidates"]?.array?.compactMap { $0["id"]?.string }
        #expect(ids == ["a/series0", "b/series0"])
        let part = await failure(actions([Shelf("a", shows: ["Show Extra"])], played), "open", ["title": .string("Show"), "episode": .number(1)])
        #expect(part?.code == "ambiguous")
        #expect(played.items.isEmpty)
        // A candidate can be handed back.
        _ = try await run(two, "open", ["id": .string("b/series0"), "season": .number(1), "episode": .number(1)])
        #expect(played.items.map(\.id) == ["b/series0-1-1"])
    }

    @Test func aServerThatIsDownIsNoProofOfAbsence() async throws {
        let played = Played(), down = Shelf("down", isDown: true)
        let missing = await failure(actions([Shelf("a"), down], played), "open", ["title": .string("Show")])
        #expect(missing?.code == "server_unreachable" && missing?.details["servers"] == .array([.string("down")]))
        #expect(await failure(actions([Shelf("a")], played), "open", ["title": .string("Show")])?.code == "not_found")
        // The one that answers is enough when it has the title.
        _ = try await run(actions([Shelf("a", films: ["Film"]), down], played), "open", ["title": .string("Film")])
        #expect(played.items.map(\.id) == ["a/movie0"])
        let found = try await run(actions([Shelf("a", films: ["Film"]), down], played), "search", ["title": .string("Film")])
        #expect(found["unreachable"] == .array([.string("down")]))
        let signedOut = CatalogFinder.Source(id: "c", name: "c", client: nil)
        var out = actions([], played)
        out.sources = { [signedOut] }
        #expect(await failure(out, "open", ["title": .string("Film")])?.code == "server_unreachable")
    }

    @Test func episodesAreNamedOrRefused() async {
        let played = Played(), all = actions([Shelf("a", shows: ["Show"], films: ["Film"])], played)
        #expect(await failure(all, "open", ["title": .string("Show")])?.code == "episode_required")
        let wrong = await failure(all, "open", ["title": .string("Show"), "season": .number(1), "episode": .number(9)])
        #expect(wrong?.code == "episode_not_found")
        #expect(wrong?.details["seasons"]?.array?.count == 3)
        #expect(await failure(all, "open", ["id": .string("a/movie0"), "episode": .number(1)])?.code == "invalid_argument")
        #expect(await failure(all, "open", ["id": .string("a/gone")])?.code == "not_found")
        #expect(await failure(all, "open", ["title": .string("Show"), "id": .string("a/series0")])?.code == "invalid_argument")
        #expect(await failure(all, "open", ["title": .string("Film"), "place": .string("somewhere")])?.code == "invalid_argument")
        #expect(played.items.isEmpty)
    }

    @Test func aCommandWaitsForWindowAndLibraries() async throws {
        let played = Played(), begun = ContinuousClock.now
        var late = actions([], played)
        // Both come after a while, as they do when the app has just been started.
        late.hasWindow = { ContinuousClock.now - begun > .milliseconds(150) }
        let full = Shelf("a", films: ["Film"]), empty = Shelf("a")
        late.sources = { [ContinuousClock.now - begun > .milliseconds(400) ? full.source : empty.source] }
        late.unread = { ContinuousClock.now - begun < .milliseconds(500) }
        _ = try await run(late, "open", ["title": .string("Film")])
        #expect(played.items.map(\.id) == ["a/movie0"])

        var never = actions([empty], played)
        never.unread = { true }
        #expect(await failure(never, "open", ["title": .string("Film"), "timeout": .number(1)])?.code == "not_ready")
        never.hasWindow = { false }
        #expect(await failure(never, "open", ["title": .string("Film"), "timeout": .number(1)])?.code == "not_ready")
    }

    @Test func historyNeedsPermission() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var asked = actions([Shelf("a", shows: ["Show"])], Played())
        asked.history = ViewingHistory(fileURL: folder.appendingPathComponent("history.sqlite"))
        let media = ViewingMedia(id: "m", title: "E", kind: "episode", seriesTitle: "Show", season: 1, episode: 2, serverID: "a", itemID: "x")
        try await asked.history.save(ViewingSegment(sessionID: UUID(), media: media, start: .now.addingTimeInterval(-600), end: .now,
                                                    wallSeconds: 600, contentSeconds: 600, startPosition: 0, endPosition: 600, speed: 1))
        #expect(!ControlPlugin.allowsHistory)
        #expect(await failure(asked, "history", [:])?.code == "history_not_allowed")
        // Nor does it come out another way.
        let found = String(decoding: try JSONEncoder().encode(try await run(asked, "search", ["title": .string("Show")])), as: UTF8.self)
        #expect(!found.contains("777") && !found.contains("played"))
        asked.allowsHistory = { true }
        let items = try await run(asked, "history", [:])["items"]?.array
        #expect(items?.count == 1 && items?.first?["title"] == .string("Show") && items?.first?["id"] == .string("a/x"))
    }
}

@Suite struct ControlServerTests {
    /// Short, because the path of a socket has little room.
    private let folder = URL(fileURLWithPath: "/tmp/aroha-control-\(UUID().uuidString.prefix(8))")
    private var file: URL { folder.appendingPathComponent("control/a.sock") }

    private func ask(_ line: Data, at file: URL) throws -> [String: Any] {
        let socket = try ControlChannel.connect(file.path).get()
        defer { close(socket) }
        ControlChannel.writeLine(socket, line, seconds: 2)
        guard case .line(let reply) = ControlChannel.readLine(socket, limit: 1 << 20, seconds: 5) else { return [:] }
        return try JSONSerialization.jsonObject(with: reply) as? [String: Any] ?? [:]
    }

    private func code(_ reply: [String: Any]) -> String? { (reply["error"] as? [String: Any])?["code"] as? String }

    private func mode(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }

    @Test func onlyThisUserGetsInAndNothingStaysBehind() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // An older folder that is open to others is closed.
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let server = ControlServer(file: file) { name, arguments in .object(["name": .string(name), "with": .object(arguments)]) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try server.start()
        #expect(try mode(file) == 0o600)
        #expect(try mode(file.deletingLastPathComponent()) == 0o700)
        let reply = try ask(Data(#"{"action":"seek","arguments":{"position":5}}"#.utf8), at: file)
        #expect(reply["ok"] as? Bool == true)
        #expect(((reply["result"] as? [String: Any])?["with"] as? [String: Any])?["position"] as? Int == 5)
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(throws: POSIXError.self) { try ControlChannel.connect(file.path).get() }
    }

    @Test func badRequestsAreAnsweredAndDoNoHarm() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = ControlServer(file: file, patience: 0.4) { _, _ in throw ActionError("ambiguous", "", details: ["total": .number(2)]) }
        try server.start()
        defer { server.stop() }
        #expect(code(try ask(Data("nonsense".utf8), at: file)) == "invalid_request")
        #expect(code(try ask(Data(#"{"arguments":{}}"#.utf8), at: file)) == "invalid_request")
        #expect(code(try ask(Data(repeating: 65, count: ControlChannel.largestRequest + 10), at: file)) == "invalid_request")
        // Says nothing, and holds up nobody.
        let silent = try ControlChannel.connect(file.path).get()
        defer { close(silent) }
        let reply = try ask(Data(#"{"action":"open"}"#.utf8), at: file)
        #expect(code(reply) == "ambiguous" && (reply["error"] as? [String: Any])?["total"] as? Int == 2)
        #expect(ControlChannel.readLine(silent, limit: 10, seconds: 3) == .broken)
    }

    @Test func stoppingEndsWhatIsUnderWay() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (ended, end) = AsyncStream.makeStream(of: Bool.self)
        let (begun, begin) = AsyncStream.makeStream(of: Void.self)
        let server = ControlServer(file: file) { _, _ in
            begin.yield()
            do { try await Task.sleep(for: .seconds(30)) } catch { end.yield(true); throw error }
            end.yield(false)
            return .null
        }
        try server.start()
        let socket = try ControlChannel.connect(file.path).get()
        defer { close(socket) }
        ControlChannel.writeLine(socket, Data(#"{"action":"open"}"#.utf8), seconds: 1)
        for await _ in begun { break }
        server.stop()
        for await isCancelled in ended { #expect(isCancelled); break }
    }

    /// A server that tells `states`, and how often somebody stopped listening.
    private func watched() -> (ControlServer, AsyncStream<ActionValue>.Continuation, AsyncStream<Void>) {
        let (states, tell) = AsyncStream.makeStream(of: ActionValue.self)
        let (left, leave) = AsyncStream.makeStream(of: Void.self)
        tell.onTermination = { _ in leave.yield() }
        return (ControlServer(file: file, patience: 1, changes: { states }) { name, _ in .string(name) }, tell, left)
    }

    private func line(_ socket: Int32) -> String? {
        guard case .line(let line) = ControlChannel.readLine(socket, limit: 1 << 20, seconds: 5) else { return nil }
        return String(decoding: line, as: UTF8.self)
    }

    @Test func whoWatchesIsToldUntilTheyLeave() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (server, tell, left) = watched()
        try server.start()
        defer { server.stop() }
        let socket = try ControlChannel.connect(file.path).get()
        ControlChannel.writeLine(socket, Data(#"{"action":"watch"}"#.utf8), seconds: 1)
        tell.yield(.number(1))
        #expect(line(socket) == #"{"ok":true,"result":1}"#)
        // Longer than a command may take to be sent, and commands still get through.
        try await Task.sleep(for: .milliseconds(1200))
        #expect(try ask(Data(#"{"action":"pause"}"#.utf8), at: file)["result"] as? String == "pause")
        tell.yield(.number(2))
        #expect(line(socket) == #"{"ok":true,"result":2}"#)
        close(socket)
        for await _ in left { break }
    }

    @Test func stoppingHangsUpOnWhoWatches() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (server, tell, left) = watched()
        try server.start()
        let socket = try ControlChannel.connect(file.path).get()
        defer { close(socket) }
        ControlChannel.writeLine(socket, Data(#"{"action":"watch"}"#.utf8), seconds: 1)
        tell.yield(.number(1))
        #expect(line(socket) != nil)
        server.stop()
        #expect(ControlChannel.readLine(socket, limit: 10, seconds: 5) == .broken)
        for await _ in left { break }
    }

    @Test func watchersLeaveRoomForCommands() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = ControlServer(file: file, changes: { AsyncStream { $0.yield(.null) } }) { name, _ in .string(name) }
        try server.start()
        defer { server.stop() }
        var sockets: [Int32] = []
        defer { sockets.forEach { close($0) } }
        for _ in 0..<4 {
            let socket = try ControlChannel.connect(file.path).get()
            sockets.append(socket)
            ControlChannel.writeLine(socket, Data(#"{"action":"watch"}"#.utf8), seconds: 1)
            #expect(line(socket) != nil)
        }
        #expect(code(try ask(Data(#"{"action":"watch"}"#.utf8), at: file)) == "busy")
        #expect(try ask(Data(#"{"action":"pause"}"#.utf8), at: file)["ok"] as? Bool == true)
    }

    @Test func aFileLeftByACrashIsReplacedButNotALiveOne() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var address = try #require(ControlChannel.address(file.path))
        let dead = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(dead, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        close(dead)
        let first = ControlServer(file: file) { _, _ in .string("first") }
        try first.start()
        let second = ControlServer(file: file) { _, _ in .string("second") }
        #expect(throws: ControlServer.Failure.inUse) { try second.start() }
        second.stop()
        #expect(try ask(Data(#"{"action":"a"}"#.utf8), at: file)["result"] as? String == "first")
        first.stop()
        let long = ControlServer(file: folder.appendingPathComponent(String(repeating: "x", count: 120))) { _, _ in .null }
        #expect(throws: ControlServer.Failure.pathTooLong) { try long.start() }
        // A file of somebody's in its place is not touched.
        try Data("mine".utf8).write(to: file)
        #expect(throws: ControlServer.Failure.unsafeFolder) { try first.start() }
        #expect(try Data(contentsOf: file) == Data("mine".utf8))
    }
}

@Suite struct ControlCommandTests {
    private func parsed(_ line: String...) throws -> (String, NSDictionary) {
        let command = try ControlCommand.parse(line)
        return (command.action, command.arguments as NSDictionary)
    }

    @Test func commandsBecomeActions() throws {
        #expect(try parsed("play") == ("play", [:]))
        #expect(try parsed("play", "片名", "--season", "1", "--episode=3", "--at", "12:30", "--place", "top-right", "--width", "800")
                == ("open", ["title": "片名", "season": 1, "episode": 3, "position": 750.0, "place": "top-right", "width": 800.0]))
        #expect(try parsed("play", "--id", "a/1", "--fullscreen", "on") == ("open", ["id": "a/1", "fullscreen": true]))
        #expect(try parsed("play", "--", "--片名") == ("open", ["title": "--片名"]))
        #expect(try parsed("back") == ("skip", ["seconds": -10.0]))
        #expect(try parsed("forward", "5") == ("skip", ["seconds": 5.0]))
        #expect(try parsed("seek", "1:02:03") == ("seek", ["position": 3723.0]))
        #expect(try parsed("danmaku", "off") == ("danmaku", ["on": false]))
        #expect(try parsed("volume", "50") == ("volume", ["value": 50.0]))
        #expect(try parsed("volume", "+10") == ("volume", ["by": 10.0]))
        #expect(try parsed("volume", "-10") == ("volume", ["by": -10.0]))
        #expect(try parsed("track", "audio", "2") == ("track", ["kind": "audio", "id": 2]))
        #expect(try parsed("subtitles", "off") == ("subtitles", ["on": false]))
        #expect(try parsed("close") == ("close", [:]))
        #expect(try parsed("run", "x", "a=1", "b=true", "c=d=e") == ("x", ["a": 1.0, "b": true, "c": "d=e"]))
        // Only opening something is a reason to start the app.
        #expect(try ControlCommand.parse(["play", "片名"]).launches)
        #expect(try !ControlCommand.parse(["play"]).launches && !ControlCommand.parse(["search", "片名"]).launches)
    }

    @Test(arguments: [[], ["dance"], ["play", "a", "b"], ["play", "a", "--episod", "1"], ["play", "a", "--episode"], ["play", "a", "--episode", "x"],
                      ["seek"], ["seek", "1:99"], ["seek", "nan"], ["speed", "inf"], ["danmaku", "maybe"], ["pause", "now"],
                      ["play", "a", "--at", "1", "--at", "2"], ["back", "-5"], ["run", "x", "y"], ["volume"], ["track", "audio"], ["watch", "x"]])
    func mistakesAreNamed(_ words: [String]) {
        #expect(throws: ControlFailure.self) { try ControlCommand.parse(words) }
    }

    @Test func everyFailureHasAStatus() {
        for code in ["invalid_argument", "module_disabled", "not_running", "ambiguous", "server_unreachable", "history_not_allowed", "new"] {
            #expect(ControlFailure.status(code) != 0)
        }
    }

    @Test func copiesHaveChannelsOfTheirOwn() {
        let one = ControlChannel.socket(bundleID: "win.aroha.player2"), other = ControlChannel.socket(bundleID: "win.aroha.check")
        #expect(one != other && one.deletingLastPathComponent() == other.deletingLastPathComponent())
    }
}

extension SharedPlayerTests {
    @MainActor @Suite struct ControlModuleTests {
        @Test func itIsOffUntilSwitchedOnAndLeavesNothing() async {
            let host = PluginHost(startMarker: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            host.register(ControlPlugin.self)
            #expect(!host.isEnabled(ControlChannel.moduleID))
            #expect(!PlayerActions.shared.has("open") && !PlayerActions.shared.has("history"))
            await host.activate(ControlChannel.moduleID)
            #expect(PlayerActions.shared.has("open") && ControlPlugin.State.shared.isListening)
            let file = ControlChannel.socket(bundleID: Bundle.main.bundleIdentifier ?? "win.aroha.player2", support: ArohaPaths.appSupport)
            #expect(FileManager.default.fileExists(atPath: file.path))
            host.deactivate(ControlChannel.moduleID)
            #expect(!PlayerActions.shared.has("open") && !ControlPlugin.State.shared.isListening)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }

        @Test func aFilmThatPlaysIsReported() async throws {
            TestFilms.rehearse()
            let server = TestServer(episodes: 3), launcher = PlaybackLauncher.shared
            launcher.standIn = .init(client: server, works: WorkStore(fileURL: nil))
            defer { PlayerModel.shared.stop(); launcher.standIn = nil }
            let toRoom = try await launcher.playAndWait(server.shelf[1], at: 30, until: .now + .seconds(20))
            #expect(!toRoom && PlayerModel.shared.session.started)
            let status = try await PlayerActions.shared.perform("status")
            #expect(status["episode"] == .number(2) && status["id"] == .string("test/e2"))
            server.isSlow = true
            let model = PlayerModel.shared
            model.stop()
            // The viewer closes the player before anything plays.
            async let answer = code { .bool(try await launcher.playAndWait(server.shelf[0], at: nil, until: .now + .seconds(5))) }
            try await Task.sleep(for: .milliseconds(100))
            launcher.cancelPendingStart()
            server.isSlow = false
            #expect(await answer == "interrupted")
            // A server that takes longer than the caller waits: nothing begins to play afterwards.
            server.isSlow = true
            #expect(await code { .bool(try await launcher.playAndWait(server.shelf[0], at: nil, until: .now + .milliseconds(200))) } == "timeout")
            server.isSlow = false
            try await Task.sleep(for: .milliseconds(300))
            #expect(!model.isActive)
            // The same when the film loads already: here something still wants to look at it first.
            let rewriter = model.addRequestRewriter { _ in
                try? await Task.sleep(for: .milliseconds(600))
                return nil
            }
            #expect(await code { .bool(try await launcher.playAndWait(server.shelf[0], at: nil, until: .now + .milliseconds(200))) } == "timeout")
            #expect(!model.isActive)
            model.removeRequestRewriter(rewriter)
            try await Task.sleep(for: .milliseconds(700))
            #expect(!model.isActive)
        }

        @Test func whatTheViewerPicksMeanwhileIsLeftAlone() async throws {
            TestFilms.rehearse()
            let server = TestServer(episodes: 3), launcher = PlaybackLauncher.shared, model = PlayerModel.shared
            launcher.standIn = .init(client: server, works: WorkStore(fileURL: nil))
            defer { model.stop(); launcher.standIn = nil }
            server.isSlow = true
            async let answer = code { .bool(try await launcher.playAndWait(server.shelf[0], at: nil, until: .now + .milliseconds(300))) }
            try await Task.sleep(for: .milliseconds(100))
            let picked = Task { try await launcher.play(server.shelf[1]) }
            // Past the command's time, while the viewer's choice is still being resolved.
            try await Task.sleep(for: .milliseconds(400))
            server.isSlow = false
            try await picked.value
            #expect(["timeout", "interrupted"].contains(await answer))
            #expect(await TestRoom.until(20) { model.session.started })
            #expect(model.request?.item?.ref == server.shelf[1].ref)
        }

        @Test func aFilmThatHangsHasFailed() async throws {
            TestFilms.rehearse()
            let server = TestServer(episodes: 3), launcher = PlaybackLauncher.shared, model = PlayerModel.shared
            launcher.standIn = .init(client: server, works: WorkStore(fileURL: nil))
            let usual = model.session.stallTimeout
            model.session.stallTimeout = .milliseconds(200)
            let rewriter = model.addRequestRewriter { _ in
                try? await Task.sleep(for: .seconds(20))
                return nil
            }
            defer {
                model.removeRequestRewriter(rewriter)
                model.session.stallTimeout = usual
                model.stop()
                launcher.standIn = nil
            }
            #expect(await code { .bool(try await launcher.playAndWait(server.shelf[0], at: nil, until: .now + .seconds(10))) } == "playback_failed")
        }

        @Test func theNextEpisodeFollowsACommandThatComesToNothing() async throws {
            TestFilms.rehearse()
            let server = TestServer(episodes: 3), launcher = PlaybackLauncher.shared, model = PlayerModel.shared
            launcher.standIn = .init(client: server, works: WorkStore(fileURL: nil))
            defer { model.stop(); launcher.standIn = nil }
            let film = MediaItem(ref: ItemRef(serverId: "test", itemId: "film"), kind: .movie, title: "Film")
            try await launcher.play(server.shelf[0])
            #expect(await TestRoom.until(20) { model.session.started && launcher.queue.count == 3 })
            // The episode ends, and its countdown too, while the command waits for its server.
            server.isSlow = true
            async let late = code { .bool(try await launcher.playAndWait(film, at: nil, until: .now + .seconds(9))) }
            model.seek(to: 59)
            #expect(await TestRoom.until(10) { model.phase == .ended && model.episodeAction != nil })
            #expect(await TestRoom.until(8) { model.episodeAction == nil })
            #expect(launcher.isResolving && launcher.current?.ref == server.shelf[0].ref)
            #expect(await late == "timeout")
            server.isSlow = false
            #expect(await TestRoom.until(20) { model.session.started && launcher.current?.ref == server.shelf[1].ref })
            // A command that works is what plays.
            server.isSlow = true
            async let good = code { .bool(try await launcher.playAndWait(film, at: nil, until: .now + .seconds(30))) }
            model.seek(to: 59)
            #expect(await TestRoom.until(10) { model.phase == .ended && model.episodeAction != nil })
            #expect(await TestRoom.until(8) { model.episodeAction == nil })
            server.isSlow = false
            #expect(await good == nil)
            try await Task.sleep(for: .milliseconds(300))
            #expect(launcher.current?.ref == film.ref && !launcher.isResolving)
        }

        @Test func onlyTheCommandsOwnLoadEndsWithItsTime() async throws {
            TestFilms.rehearse()
            let server = TestServer(episodes: 3), launcher = PlaybackLauncher.shared, model = PlayerModel.shared
            launcher.standIn = .init(client: server, works: WorkStore(fileURL: nil))
            let hanging = server.shelf[0].ref
            let rewriter = model.addRequestRewriter { request in
                if request.item?.ref == hanging { try? await Task.sleep(for: .seconds(20)) }
                return nil
            }
            defer {
                model.removeRequestRewriter(rewriter)
                model.stop()
                launcher.standIn = nil
            }
            async let answer = code { .bool(try await launcher.playAndWait(server.shelf[0], at: nil, until: .now + .milliseconds(600))) }
            #expect(await TestRoom.until { model.request?.item?.ref == hanging })
            // The command's film loads, and the viewer's is still being resolved when the time is up.
            server.isSlow = true
            let picked = Task { try await launcher.play(server.shelf[1]) }
            #expect(await answer == "timeout")
            #expect(!model.isActive && launcher.isResolving)
            server.isSlow = false
            try await picked.value
            #expect(await TestRoom.until(20) { model.session.started })
            #expect(model.request?.item?.ref == server.shelf[1].ref)
        }

        @Test func aCommandThatComesToNothingLeavesTheQueue() async throws {
            TestFilms.rehearse()
            let server = TestServer(episodes: 3), launcher = PlaybackLauncher.shared, model = PlayerModel.shared
            launcher.standIn = .init(client: server, works: WorkStore(fileURL: nil))
            defer { model.stop(); launcher.standIn = nil }
            let film = MediaItem(ref: ItemRef(serverId: "test", itemId: "film"), kind: .movie, title: "Film")
            try await launcher.play(server.shelf[1])
            #expect(await TestRoom.until(20) { model.session.started && launcher.queue.count == 3 })
            func isUntouched() -> Bool {
                launcher.queue.map(\.ref) == server.shelf.map(\.ref) && launcher.queueIndex == 1 && launcher.current?.ref == server.shelf[1].ref
            }
            // Refused, too slow, and called off.
            server.isDown = true
            await #expect(throws: (any Error).self) { try await launcher.playAndWait(film, at: nil, until: .now + .seconds(5)) }
            #expect(isUntouched())
            server.isDown = false
            server.isSlow = true
            #expect(await code { .bool(try await launcher.playAndWait(film, at: nil, until: .now + .milliseconds(200))) } == "timeout")
            #expect(isUntouched())
            async let answer = code { .bool(try await launcher.playAndWait(film, at: nil, until: .now + .seconds(5))) }
            try await Task.sleep(for: .milliseconds(100))
            #expect(isUntouched())
            launcher.cancelPendingStart()
            server.isSlow = false
            #expect(await answer == "interrupted")
            #expect(isUntouched() && model.session.started)
            // One that works has the queue to itself.
            #expect(try await launcher.playAndWait(film, at: nil, until: .now + .seconds(20)) == false)
            #expect(launcher.queue.map(\.ref) == [film.ref] && launcher.queueIndex == 0)
        }
    }
}
