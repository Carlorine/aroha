import AppKit
import Foundation
import ArohaCore

/// What actions take and return: the values of JSON.
public enum ActionValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([ActionValue])
    case object([String: ActionValue])

    public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var number: Double? { if case .number(let value) = self { value } else { nil } }
    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var array: [ActionValue]? { if case .array(let value) = self { value } else { nil } }
    public var object: [String: ActionValue]? { if case .object(let value) = self { value } else { nil } }
    public subscript(key: String) -> ActionValue? { object?[key] }

    public init(_ value: String?) { self = value.map(ActionValue.string) ?? .null }
    public init(_ value: Int?) { self = value.map { .number(Double($0)) } ?? .null }
    /// JSON has no infinity: a length nobody knows is null.
    public init(_ value: Double?) { self = value.flatMap { $0.isFinite ? .number($0) : nil } ?? .null }
}

extension ActionValue: Codable {
    public init(from decoder: any Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() {
            self = .null
        } else if let value = try? box.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? box.decode(Double.self) {
            self = .number(value)
        } else if let value = try? box.decode(String.self) {
            self = .string(value)
        } else if let value = try? box.decode([ActionValue].self) {
            self = .array(value)
        } else {
            self = .object(try box.decode([String: ActionValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .null: try box.encodeNil()
        case .bool(let value): try box.encode(value)
        case .number(let value):
            if let whole = Int64(exactly: value) { try box.encode(whole) } else if value.isFinite { try box.encode(value) } else { try box.encodeNil() }
        case .string(let value): try box.encode(value)
        case .array(let value): try box.encode(value)
        case .object(let value): try box.encode(value)
        }
    }
}

/// Why an action did not happen. Callers go by `code`, which stays the same between versions; `message` is for people.
public struct ActionError: Error, LocalizedError, Sendable, Equatable {
    public let code: String
    public let message: String
    /// What helps to do better, such as the candidates for a title.
    public let details: [String: ActionValue]
    public init(_ code: String, _ message: String, details: [String: ActionValue] = [:]) {
        self.code = code; self.message = message; self.details = details
    }
    public var errorDescription: String? { message }

    public static func invalid(_ message: String) -> ActionError { ActionError("invalid_argument", message) }
    public static let notPlaying = ActionError("not_playing", "没有正在播放的内容")
}

public struct ActionParameter: Sendable {
    public enum Kind: String, Sendable { case bool, number, integer, string }
    public let name: String
    public let kind: Kind
    public let isRequired: Bool
    public let help: String
    public let range: ClosedRange<Double>?
    public let options: [String]?

    public init(_ name: String, _ kind: Kind, isRequired: Bool = false, help: String, range: ClosedRange<Double>? = nil,
                options: [String]? = nil) {
        self.name = name; self.kind = kind; self.isRequired = isRequired; self.help = help; self.range = range; self.options = options
    }

    func check(_ value: ActionValue) throws {
        switch kind {
        case .bool:
            guard value.bool != nil else { throw ActionError.invalid("参数 \(name) 应为 true 或 false") }
        case .number, .integer:
            guard let number = value.number, number.isFinite else { throw ActionError.invalid("参数 \(name) 应为数字") }
            if kind == .integer, Int(exactly: number) == nil { throw ActionError.invalid("参数 \(name) 应为整数") }
            if let range, !range.contains(number) {
                throw ActionError.invalid("参数 \(name) 应在 \(Self.text(range.lowerBound)) 到 \(Self.text(range.upperBound)) 之间")
            }
        case .string:
            guard let text = value.string, !text.isEmpty else { throw ActionError.invalid("参数 \(name) 应为文字，不能为空") }
            if let options, !options.contains(text) {
                throw ActionError.invalid("参数 \(name) 只能是 \(options.joined(separator: "、"))")
            }
        }
    }

    private static func text(_ number: Double) -> String { Int(exactly: number).map(String.init) ?? String(number) }

    var described: ActionValue {
        var out: [String: ActionValue] = ["name": .string(name), "type": .string(kind.rawValue), "required": .bool(isRequired),
                                          "help": .string(help)]
        if let range { out["min"] = .number(range.lowerBound); out["max"] = .number(range.upperBound) }
        if let options { out["options"] = .array(options.map(ActionValue.string)) }
        return .object(out)
    }
}

/// Something the app can be told to do by name.
public struct PlayerAction {
    public typealias Arguments = [String: ActionValue]
    public let name: String
    public let summary: String
    public let parameters: [ActionParameter]
    /// Who registered it; it goes when they go.
    public var owner = ""
    /// What `status` says about it.
    public let state: (@MainActor () -> ActionValue)?
    let run: @MainActor (Arguments) async throws -> ActionValue

    public init(_ name: String, summary: String, parameters: [ActionParameter] = [], state: (@MainActor () -> ActionValue)? = nil,
                run: @escaping @MainActor (Arguments) async throws -> ActionValue) {
        self.name = name; self.summary = summary; self.parameters = parameters; self.state = state; self.run = run
    }

    func check(_ arguments: Arguments) throws {
        for name in arguments.keys.sorted() where !parameters.contains(where: { $0.name == name }) {
            throw ActionError.invalid("没有参数 \(name)")
        }
        for parameter in parameters {
            if let value = arguments[parameter.name], value != .null {
                try parameter.check(value)
            } else if parameter.isRequired {
                throw ActionError.invalid("缺少参数 \(parameter.name)")
            }
        }
    }
}

/// The one entrance for whoever controls the player by name. It only looks things up: nothing runs until it is called.
/// What the player itself does is here from the start; the window and the modules add theirs while they are there.
@MainActor
public final class PlayerActions {
    public static let shared = PlayerActions()
    private var actions: [String: PlayerAction] = [:]

    init() { for action in Self.basics(self) { actions[action.name] = action } }

    /// A name belongs to whoever has it. False: somebody else does.
    @discardableResult
    public func register(_ action: PlayerAction) -> Bool {
        if let known = actions[action.name], known.owner != action.owner { return false }
        actions[action.name] = action
        return true
    }

    public func remove(owner: String) {
        guard !owner.isEmpty else { return }
        actions = actions.filter { $0.value.owner != owner }
    }

    public var list: [PlayerAction] { actions.values.sorted { $0.name < $1.name } }
    public func has(_ name: String) -> Bool { actions[name] != nil }

    /// Throws what `perform` would say about these arguments.
    public func check(_ name: String, _ arguments: PlayerAction.Arguments) throws { try find(name).check(arguments) }

    public func perform(_ name: String, _ arguments: PlayerAction.Arguments = [:]) async throws -> ActionValue {
        let action = try find(name)
        try action.check(arguments)
        return try await action.run(arguments)
    }

    private func find(_ name: String) throws -> PlayerAction {
        guard let action = actions[name] else {
            throw ActionError("unavailable", "动作 \(name) 不可用：没有这个动作，或者它所属的模块没有开启")
        }
        return action
    }
}

// MARK: - The player's own

private extension PlayerActions {
    static func basics(_ table: PlayerActions) -> [PlayerAction] {
        [
            PlayerAction("play", summary: "继续播放") { _ in try steer { $0.play() } },
            PlayerAction("pause", summary: "暂停") { _ in try steer { $0.pause() } },
            PlayerAction("toggle", summary: "在播放和暂停之间切换") { _ in try steer { $0.togglePause() } },
            PlayerAction("seek", summary: "跳到某处", parameters: [
                ActionParameter("position", .number, isRequired: true, help: "位置，单位秒", range: 0...1e7),
            ]) { arguments in
                let position = arguments["position"]?.number ?? 0
                return try steer(started: true) { model in
                    if model.duration > 0, position > model.duration {
                        throw ActionError.invalid("位置超出片长，片长为 \(Int(model.duration)) 秒")
                    }
                    model.seek(to: position)
                }
            },
            PlayerAction("skip", summary: "向前或向后跳", parameters: [
                ActionParameter("seconds", .number, isRequired: true, help: "秒数，负数向后跳", range: -1e7...1e7),
            ]) { arguments in
                try steer(started: true) { $0.seek(by: arguments["seconds"]?.number ?? 0) }
            },
            PlayerAction("speed", summary: "设置倍速", parameters: [
                ActionParameter("value", .number, isRequired: true, help: "倍速，1 为原速", range: 0.25...4),
            ]) { arguments in
                try steer(started: true) { $0.setSpeed(arguments["value"]?.number ?? 1) }
            },
            PlayerAction("next", summary: "播放下一集") { _ in
                try await move(1, PlaybackLauncher.shared.hasNext, "no_next", "没有下一集")
            },
            PlayerAction("previous", summary: "播放上一集") { _ in
                try await move(-1, PlaybackLauncher.shared.hasPrevious, "no_previous", "没有上一集")
            },
            PlayerAction("screenshot", summary: "截取当前画面，存到截图文件夹", parameters: [
                ActionParameter("subtitles", .bool, help: "是否包含字幕，不填时按应用的设置"),
            ]) { arguments in
                let model = try open(started: true)
                let file = if let subtitles = arguments["subtitles"]?.bool {
                    await model.screenshot(includeSubtitles: subtitles)
                } else {
                    await model.screenshot()
                }
                guard let file else {
                    // macOS shows no frame then, so there is none to take.
                    let isHidden = !model.isAudioOnly && model.surface?.window?.occlusionState.contains(.visible) == false
                    throw ActionError("screenshot_failed", isHidden ? "播放窗口被完全遮住、已最小化或不在当前桌面，无法截图" : "截图失败")
                }
                return .object(["file": .string(file.path)])
            },
            PlayerAction("status", summary: "查询当前状态") { [unowned table] _ in table.status() },
            PlayerAction("list", summary: "列出现在能用的动作") { [unowned table] _ in
                .object(["actions": .array(table.list.map { action in
                    .object(["name": .string(action.name), "summary": .string(action.summary),
                             "parameters": .array(action.parameters.map(\.described))])
                })])
            },
        ]
    }

    static func open(started: Bool = false) throws -> PlayerModel {
        let model = PlayerModel.shared
        guard model.isActive else { throw ActionError.notPlaying }
        if started {
            if model.isFailed { throw ActionError("playback_failed", "当前内容无法播放") }
            guard model.session.started else { throw ActionError("not_ready", "影片还在载入") }
        }
        return model
    }

    /// In a room the command goes to the room, which decides and then moves this player: that is no result yet. While the
    /// room's time is unknown, commands reach only this player.
    static func steer(started: Bool = false, _ act: (PlayerModel) throws -> Void) throws -> ActionValue {
        let model = try open(started: started)
        if model.isFailed { throw ActionError("playback_failed", "当前内容无法播放") }
        let toRoom = model.steering?.position != nil
        try act(model)
        return .object(["sentToRoom": .bool(toRoom)])
    }

    static func move(_ offset: Int, _ isThere: Bool, _ code: String, _ message: String) async throws -> ActionValue {
        _ = try open()
        guard isThere else { throw ActionError(code, message) }
        let opening: PlaybackLauncher.Opening
        do { opening = try await PlaybackLauncher.shared.step(offset) } catch let error as ActionError { throw error } catch {
            throw ActionError.opening(error, server: nil)
        }
        if opening == .superseded { throw ActionError.interrupted }
        return .object(["sentToRoom": .bool(opening == .room)])
    }

    func status() -> ActionValue {
        let model = PlayerModel.shared
        var out: [String: ActionValue] = ["playing": .bool(model.isActive), "inRoom": .bool(model.room != nil)]
        var states: [String: ActionValue] = [:]
        for action in actions.values { if let state = action.state { states[action.name] = state() } }
        out["states"] = .object(states)
        guard let request = model.request else { return .object(out) }
        let item = request.item, isEpisode = item?.kind == .episode
        out["phase"] = .string(model.phase.name)
        out["title"] = .string(request.title)
        out["id"] = ActionValue(item?.id)
        out["season"] = ActionValue(isEpisode ? item?.parentIndex : nil)
        out["episode"] = ActionValue(isEpisode ? item?.index : nil)
        out["episodeTitle"] = ActionValue(isEpisode ? item?.title : nil)
        out["position"] = ActionValue(model.position)
        out["duration"] = model.duration > 0 ? ActionValue(model.duration) : .null
        out["paused"] = .bool(model.isPaused)
        out["speed"] = ActionValue(model.speed)
        out["hasNext"] = .bool(PlaybackLauncher.shared.hasNext)
        out["hasPrevious"] = .bool(PlaybackLauncher.shared.hasPrevious)
        return .object(out)
    }
}

private extension PlayerPhase {
    /// Without the reason of a failure, which can name an address.
    var name: String {
        switch self {
        case .idle: "idle"
        case .loading: "loading"
        case .playing: "playing"
        case .paused: "paused"
        case .buffering: "buffering"
        case .ended: "ended"
        case .failed: "failed"
        }
    }
}

public extension ActionError {
    /// For what a server or library says when it is asked for something to play. `server`: a name without an address.
    static func opening(_ error: any Error, server: String?) -> ActionError {
        let name = server.map { "「\($0)」" } ?? "服务器"
        switch CatalogTrouble(error) {
        case .gone: return ActionError("not_found", "这部内容已经不在\(name)里")
        case .unreachable:
            return ActionError("server_unreachable", "连不上\(name)", details: server.map { ["servers": .array([.string($0)])] } ?? [:])
        case .other: return ActionError("playback_failed", "\(name)没有给出可以播放的地址")
        }
    }

    internal static let interrupted = ActionError("interrupted", "播放已被取消，或者改为播放其他内容")
}

public extension PlaybackLauncher {
    /// Plays an item for somebody who wants to know whether it worked: returns once it runs. True as soon as a room has been
    /// told, because the room decides what follows. After `deadline` it does not begin to play any more; what the viewer
    /// picked meanwhile is left alone.
    func playAndWait(_ item: MediaItem, at position: Double?, until deadline: ContinuousClock.Instant) async throws -> Bool {
        let model = PlayerModel.shared, late = ActionError("timeout", "影片在限定时间内没有开始播放")
        var isLate = false
        let opening = Task { try await open(item, at: position, if: { !isLate }) }
        let limit = Task {
            try await Task.sleep(until: deadline)
            isLate = true
            opening.cancel()
        }
        defer { limit.cancel() }
        let result: Opening
        do {
            result = try await withTaskCancellationHandler { try await opening.value } onCancel: { opening.cancel() }
        } catch { throw isLate ? late : error }
        switch result {
        case .superseded: throw isLate ? late : ActionError.interrupted
        case .room: return true
        case .here(let load):
            while true {
                // First: giving up on a film that hangs ends its load as well.
                if model.isFailed, model.request?.item?.ref == item.ref {
                    throw ActionError("playback_failed", "无法播放，原因见 Aroha 里的提示")
                }
                // Closed, or something else was picked meanwhile.
                guard model.isActive, model.session.loadToken == load else { throw ActionError.interrupted }
                if model.session.started { return false }
                if isLate {
                    // Whatever is still being resolved by now is somebody else's.
                    model._stop(keepingPendingStart: true)
                    throw late
                }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}
