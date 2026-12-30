import AppKit
import ArohaCore
import ArohaPlayer
import ArohaPluginSDK

/// The actions the control module adds. What they reach for can be replaced in a check.
@MainActor
struct ControlActions {
    var sources: @MainActor () -> [CatalogFinder.Source] = {
        let servers = ServerManager.shared
        return zip(servers.accounts, CatalogFinder.Source.names(servers.accounts)).map { account, name in
            CatalogFinder.Source(id: account.id, name: name, client: servers.client(account.id))
        }
    }
    /// Libraries whose first scan is still under way: what they hold isn't known yet.
    var unread: @MainActor () -> Bool = {
        ServerManager.shared.accounts.contains { account in
            guard account.kind.isLibrary else { return false }
            let state = LibraryCenter.shared.state(account.id)
            return state.scanned == nil && state.problem == nil
        }
    }
    var hasWindow: @MainActor () -> Bool = { PlayerActions.shared.has("window") }
    /// While the window shows no page, nobody else has asked for it yet. Leaves alone what was read lately.
    var readLibraries: @MainActor () -> Void = { LibraryCenter.shared.refresh() }
    /// Brings back the window of an app that runs without one, behind everything else.
    var reopen: @MainActor () -> Void = {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
    }
    var start: @MainActor (MediaItem, Double?, ContinuousClock.Instant) async throws -> Bool = {
        try await PlaybackLauncher.shared.playAndWait($0, at: $1, until: $2)
    }
    var allowsHistory: @MainActor () -> Bool = { ControlPlugin.allowsHistory }
    var history = ViewingHistory.shared
    var pause = Duration.milliseconds(300)

    static let windowParameters = [
        ActionParameter("width", .number, help: "窗口宽度，单位点", range: 1...100_000),
        ActionParameter("height", .number, help: "窗口高度，单位点。只填宽或高时按画面比例算出另一边", range: 1...100_000),
        ActionParameter("x", .number, help: "窗口左边离屏幕可用区域左边的距离", range: -100_000...100_000),
        ActionParameter("y", .number, help: "窗口顶边离屏幕可用区域顶边的距离", range: -100_000...100_000),
        ActionParameter("place", .string, help: "窗口位置", options: ["center", "top-left", "top-right", "bottom-left", "bottom-right"]),
        ActionParameter("fullscreen", .bool, help: "是否全屏"),
    ]

    var all: [PlayerAction] {
        [
            PlayerAction("open", summary: "播放片源库或媒体服务器里的一部影片或一集", parameters: [
                ActionParameter("title", .string, help: "片名，和 id 二选一"),
                ActionParameter("id", .string, help: "编号，来自 search 或候选列表"),
                ActionParameter("season", .integer, help: "第几季，特别篇为 0", range: 0...10_000),
                ActionParameter("episode", .integer, help: "第几集", range: 0...100_000),
                ActionParameter("position", .number, help: "从第几秒开始，不填时按应用的续播设置", range: 0...1e7),
                ActionParameter("timeout", .number, help: "最多等待的秒数，默认 60", range: 1...600),
            ] + Self.windowParameters, certainty: .high, run: open),
            PlayerAction("search", summary: "按片名查找片源库和媒体服务器里的内容", parameters: [
                ActionParameter("title", .string, isRequired: true, help: "片名"),
                ActionParameter("limit", .integer, help: "最多返回几个，默认 20", range: 1...100),
            ], run: search),
            PlayerAction("history", summary: "读取观看记录，要先在模块设置里允许", parameters: [
                ActionParameter("days", .integer, help: "最近几天，默认 30", range: 1...3660),
                ActionParameter("limit", .integer, help: "最多返回几条，默认 50", range: 1...1000),
            ], run: watched),
        ]
    }

    // MARK: Opening

    private func open(_ arguments: PlayerAction.Arguments) async throws -> ActionValue {
        // However it ends, the app shows its pages again.
        defer { PlaybackLauncher.shared.opensDirectly = false }
        let title = arguments["title"]?.string, id = arguments["id"]?.string
        guard (title == nil) != (id == nil) else { throw ActionError.invalid("title 和 id 要填一个，只能填一个") }
        let season = arguments["season"]?.number.map { Int($0) }, episode = arguments["episode"]?.number.map { Int($0) }
        let position = arguments["position"]?.number
        let window = arguments.filter { pair in pair.value != .null && Self.windowParameters.contains { $0.name == pair.key } }
        let deadline = ContinuousClock.now + .seconds(arguments["timeout"]?.number ?? 60)

        try await awaitWindow(until: deadline)
        let item = try await find(title: title, id: id, season: season, episode: episode, until: deadline)
        guard ContinuousClock.now < deadline else { throw ActionError("timeout", "没有在限定时间内找到影片") }
        if let position, let runtime = item.runtime, runtime > 0, position >= runtime {
            throw ActionError.invalid("位置超出片长，片长为 \(Int(runtime)) 秒")
        }
        let toRoom: Bool
        do { toRoom = try await start(item, position, deadline) } catch let error as ActionError { throw error } catch {
            throw ActionError.opening(error, server: sources().first { $0.id == item.ref.serverId }?.name)
        }
        var out: [String: ActionValue] = ["item": Self.describe(item), "sentToRoom": .bool(toRoom)]
        if !window.isEmpty {
            // The film plays by now: a window that stays as it was doesn't make that a failure.
            do {
                // The room may take a while to open it, or open something else.
                if toRoom { throw ActionError("window_failed", "命令已交给房间，窗口没有调整。影片打开后可以再用 window 调整") }
                out["window"] = try await PlayerActions.shared.perform("window", window)
            } catch {
                out["windowError"] = .string(error.localizedDescription)
            }
        }
        return .object(out)
    }

    private func awaitWindow(until deadline: ContinuousClock.Instant) async throws {
        var asked = false
        let patience = ContinuousClock.now + .seconds(2)
        while !hasWindow() {
            guard ContinuousClock.now < deadline else { throw ActionError("not_ready", "Aroha 的窗口没有在限定时间内打开") }
            if !asked, ContinuousClock.now > patience { reopen(); asked = true }
            try await Task.sleep(for: pause)
        }
    }

    /// Something that isn't there yet may still come while a library is being read for the first time.
    private func find(title: String?, id: String?, season: Int?, episode: Int?, until deadline: ContinuousClock.Instant) async throws -> MediaItem {
        while true {
            // One slow server must not use up more than the caller gives.
            let left = max(ContinuousClock.now.duration(to: deadline), .milliseconds(100))
            let finder = CatalogFinder(sources(), patience: min(left, .seconds(15)))
            do {
                if let id { return try await finder.find(id: id, season: season, episode: episode) }
                return try await finder.find(title: title ?? "", season: season, episode: episode)
            } catch let failure as CatalogFinder.Failure {
                readLibraries()
                let isReading = unread(), isOver = ContinuousClock.now >= deadline
                let notReady = ActionError("not_ready", "片源库还没有读完，请稍后再试", details: ["stillReading": .bool(true)])
                // The time ran out while a server was being asked: that says nothing about the server.
                if isOver, case .unreachable = failure { throw isReading ? notReady : ActionError("timeout", "没有在限定时间内找到影片") }
                guard failure.mayPass, isReading else { throw Self.error(failure, isReading: isReading) }
                if isOver { throw notReady }
            }
            try await Task.sleep(for: pause)
        }
    }

    private static let mostCandidates = 20

    private static func error(_ failure: CatalogFinder.Failure, isReading: Bool) -> ActionError {
        func candidates(_ items: [MediaItem]) -> [String: ActionValue] {
            ["candidates": .array(items.prefix(mostCandidates).map(describe)), "total": ActionValue(items.count), "stillReading": .bool(isReading)]
        }
        switch failure {
        case .notFound: return ActionError("not_found", "片源库和媒体服务器里没有找到")
        case .ambiguous(let items, _): return ActionError("ambiguous", "没有唯一对应的内容，请从候选里选一个，用 id 再试", details: candidates(items))
        case .unreachable(let names, let items):
            return ActionError("server_unreachable", "连不上「\(names.joined(separator: "」「"))」，不能确定有没有这部内容",
                               details: candidates(items).merging(["servers": .array(names.map(ActionValue.string))]) { $1 })
        case .episodeRequired(let show, let episodes):
            return ActionError("episode_required", "「\(show.title)」是剧集，请指定第几集", details: ["item": describe(show), "seasons": seasons(episodes)])
        case .episodeNotFound(let show, let episodes):
            return ActionError("episode_not_found", "「\(show.title)」里没有这一集", details: ["item": describe(show), "seasons": seasons(episodes)])
        case .notASeries(let item):
            return ActionError("invalid_argument", "「\(item.title)」不是剧集，不能指定季和集", details: ["item": describe(item)])
        }
    }

    private static func seasons(_ episodes: [MediaItem]) -> ActionValue {
        let groups = Dictionary(grouping: episodes) { $0.parentIndex ?? 1 }
        return .array(groups.sorted { $0.key < $1.key }.map { season, items in
            .object(["season": ActionValue(season), "episodes": .array(items.compactMap(\.index).sorted().map { ActionValue($0) })])
        })
    }

    /// Without position and marks: those are part of the viewing history.
    static func describe(_ item: MediaItem) -> ActionValue {
        let isEpisode = item.kind == .episode
        var out: [String: ActionValue] = ["id": .string(item.id), "kind": .string(item.kind.rawValue),
                                          "title": .string(isEpisode ? item.seriesTitle ?? item.title : item.title)]
        if let year = item.year { out["year"] = ActionValue(year) }
        if isEpisode {
            out["season"] = ActionValue(item.parentIndex)
            out["episode"] = ActionValue(item.index)
            out["episodeTitle"] = .string(item.title)
        }
        return .object(out)
    }

    // MARK: Reading

    private func search(_ arguments: PlayerAction.Arguments) async throws -> ActionValue {
        let results = try await CatalogFinder(sources()).search(arguments["title"]?.string ?? "")
        if results.items.isEmpty, !results.failed.isEmpty { throw Self.error(.unreachable(results.failed, found: []), isReading: unread()) }
        let limit = Int(arguments["limit"]?.number ?? 20)
        return .object(["items": .array(results.items.prefix(limit).map(Self.describe)), "total": ActionValue(results.items.count),
                        "unreachable": .array(results.failed.map(ActionValue.string)), "stillReading": .bool(unread())])
    }

    private func watched(_ arguments: PlayerAction.Arguments) async throws -> ActionValue {
        guard allowsHistory() else {
            throw ActionError("history_not_allowed", "没有允许读取观看记录，请在 Aroha 的「模块 → 终端与 Agent 控制」里打开")
        }
        await PlayerModel.shared.flushViewingHistory()
        let days = arguments["days"]?.number ?? 30, limit = Int(arguments["limit"]?.number ?? 50)
        let summary = try await history.summary(from: .now.addingTimeInterval(-days * 86400), to: .distantFuture)
        let sessions = summary.sessions.values.sorted { $0.start > $1.start }
        return .object(["total": ActionValue(sessions.count), "items": .array(sessions.prefix(limit).map { session in
            let media = summary.media[session.mediaID]
            var out: [String: ActionValue] = [
                "title": ActionValue(media?.seriesTitle ?? media?.title), "start": .string(session.start.ISO8601Format()),
                "end": .string(session.end.ISO8601Format()), "minutes": ActionValue((session.time.wallSeconds / 6).rounded() / 10),
                "completed": .bool(session.completed),
            ]
            if let server = media?.serverID, let item = media?.itemID { out["id"] = .string("\(server)/\(item)") }
            if media?.kind == ItemKind.episode.rawValue {
                out["season"] = ActionValue(media?.season)
                out["episode"] = ActionValue(media?.episode)
            }
            return .object(out)
        })])
    }
}

private extension CatalogFinder.Failure {
    /// A library that is still being read could change this answer.
    var mayPass: Bool {
        switch self {
        case .notFound, .episodeNotFound, .unreachable, .ambiguous(_, isExact: false): true
        default: false
        }
    }
}
