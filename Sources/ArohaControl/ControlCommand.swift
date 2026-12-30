import Foundation

/// An error the tool reports by itself, in the same form as the app's.
public struct ControlFailure: Error, Equatable {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }

    public var json: [String: Any] { ["ok": false, "error": ["code": code, "message": message]] }

    /// The exit status for an error code. Codes this version doesn't know end with 1.
    public static func status(_ code: String) -> Int32 {
        switch code {
        case "invalid_argument", "invalid_request", "unavailable": 2
        case "module_disabled": 3
        case "not_running", "not_ready", "timeout", "busy": 4
        case "not_found", "ambiguous", "episode_required", "episode_not_found", "no_next", "no_previous", "no_track": 5
        case "server_unreachable": 6
        case "not_playing": 7
        case "history_not_allowed": 8
        default: 1
        }
    }
}

/// What was typed after `aroha`, as an action of the app.
public struct ControlCommand {
    public var action: String
    public var arguments: [String: Any] = [:]
    /// Worth starting the app for.
    public var launches = false
    public var timeout = ControlChannel.defaultTimeout

    public static let help = """
    用法：aroha <命令> [参数]

    开播
      play <片名> [--season N] [--episode N] [--at 位置] [窗口参数] [--timeout 秒]
      play --id <编号> [同上]        编号来自 search 或候选列表
      search <片名> [--limit N]

    控制
      play | pause | toggle | next | previous | close
      seek <位置>                    秒数，或 12:30、1:02:03
      forward [秒] | back [秒]       不填为 10 秒
      speed <倍速>                   0.25 到 4
      volume <音量>                  0 到 150，+10 或 -10 为增减
      mute on|off
      subtitles on|off
      track subtitle|audio <编号>    编号见 status 的 states.track
      screenshot [--subtitles on|off]
      danmaku on|off | upscaling on|off | interpolation on|off
      window [窗口参数]

    窗口参数
      --width N --height N --x N --y N --fullscreen on|off
      --place center|top-left|top-right|bottom-left|bottom-right

    查询
      status | actions | history [--days N] [--limit N]
      watch                          状态每次变化时输出一行，直到按 Ctrl+C

    其他
      run <动作> [名称=值 ...]       直接调用 actions 列出的动作
      help

    结果是一个 JSON，watch 每行一个。成功时退出码为 0。
    """

    public init(action: String, arguments: [String: Any] = [:]) { self.action = action; self.arguments = arguments }

    public static func parse(_ words: [String]) throws -> ControlCommand {
        guard let verb = words.first else { throw invalid("缺少命令，用 aroha help 查看用法") }
        var rest = try Words(Array(words.dropFirst()))
        var command: ControlCommand
        switch verb {
        case "play" where rest.plain.isEmpty && rest.options.isEmpty, "pause", "toggle", "next", "previous", "close", "status",
             ControlChannel.watch:
            command = ControlCommand(action: verb)
        case "play":
            command = ControlCommand(action: "open")
            command.launches = true
            if let id = rest.take("id") { command.arguments["id"] = id } else { command.arguments["title"] = try rest.word("片名") }
            if let season = rest.take("season") { command.arguments["season"] = try whole(season, "season") }
            if let episode = rest.take("episode") { command.arguments["episode"] = try whole(episode, "episode") }
            if let position = rest.take("at") { command.arguments["position"] = try time(position) }
            try rest.window(into: &command.arguments)
            if let timeout = rest.take("timeout") {
                command.timeout = try number(timeout, "timeout")
                guard (1...600).contains(command.timeout) else { throw invalid("timeout 应在 1 到 600 之间") }
            }
        case "search":
            command = ControlCommand(action: "search", arguments: ["title": try rest.word("片名")])
            if let limit = rest.take("limit") { command.arguments["limit"] = try whole(limit, "limit") }
        case "seek":
            command = ControlCommand(action: "seek", arguments: ["position": try time(try rest.word("位置"))])
        case "forward", "back":
            let seconds = rest.plain.isEmpty ? 10 : try number(try rest.word("秒数"), "秒数")
            guard seconds >= 0 else { throw invalid("秒数不能是负数") }
            command = ControlCommand(action: "skip", arguments: ["seconds": verb == "back" ? -seconds : seconds])
        case "speed":
            command = ControlCommand(action: "speed", arguments: ["value": try number(try rest.word("倍速"), "倍速")])
        case "volume":
            let text = try rest.word("音量"), value = try number(text, "音量")
            command = ControlCommand(action: verb, arguments: [text.hasPrefix("+") || text.hasPrefix("-") ? "by" : "value": value])
        case "track":
            let kind = try rest.word("subtitle 或 audio")
            command = ControlCommand(action: verb, arguments: ["kind": kind, "id": try whole(try rest.word("编号"), "编号")])
        case "screenshot":
            command = ControlCommand(action: verb)
            if let subtitles = rest.take("subtitles") { command.arguments["subtitles"] = try flag(subtitles, "subtitles") }
        case "danmaku", "upscaling", "interpolation", "mute", "subtitles":
            command = ControlCommand(action: verb, arguments: ["on": try flag(try rest.word("on 或 off"), verb)])
        case "window":
            command = ControlCommand(action: verb)
            try rest.window(into: &command.arguments)
        case "actions":
            command = ControlCommand(action: "list")
        case "history":
            command = ControlCommand(action: verb)
            if let days = rest.take("days") { command.arguments["days"] = try whole(days, "days") }
            if let limit = rest.take("limit") { command.arguments["limit"] = try whole(limit, "limit") }
        case "run":
            command = ControlCommand(action: try rest.word("动作"))
            while !rest.plain.isEmpty {
                let pair = try rest.word("参数").split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard pair.count == 2, !pair[0].isEmpty else { throw invalid("run 的参数写成 名称=值") }
                command.arguments[pair[0]] = value(pair[1])
            }
        default:
            throw invalid("没有命令 \(verb)，用 aroha help 查看用法")
        }
        if let left = rest.plain.first { throw invalid("多余的参数 \(left)") }
        if let left = rest.options.keys.sorted().first { throw invalid("\(verb) 没有参数 --\(left)") }
        return command
    }

    private struct Words {
        var plain: [String] = []
        var options: [String: String] = [:]

        init(_ words: [String]) throws {
            var words = words[...]
            while let word = words.popFirst() {
                // After it everything is meant literally, for a title that begins with dashes.
                if word == "--" { plain += words; break }
                guard word.hasPrefix("--") else { plain.append(word); continue }
                let parts = word.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard let value = parts.count == 2 ? parts[1] : words.popFirst() else { throw invalid("--\(parts[0]) 缺少值") }
                guard options.updateValue(value, forKey: parts[0]) == nil else { throw invalid("--\(parts[0]) 重复了") }
            }
        }

        mutating func take(_ name: String) -> String? { options.removeValue(forKey: name) }

        mutating func word(_ what: String) throws -> String {
            guard !plain.isEmpty else { throw invalid("缺少\(what)") }
            return plain.removeFirst()
        }

        mutating func window(into arguments: inout [String: Any]) throws {
            for name in ["width", "height", "x", "y"] {
                if let value = take(name) { arguments[name] = try number(value, name) }
            }
            if let place = take("place") { arguments["place"] = place }
            if let full = take("fullscreen") { arguments["fullscreen"] = try flag(full, "fullscreen") }
        }
    }

    private static func invalid(_ message: String) -> ControlFailure { ControlFailure("invalid_argument", message) }

    private static func number(_ text: String, _ name: String) throws -> Double {
        guard let value = Double(text), value.isFinite else { throw invalid("\(name) 应为数字") }
        return value
    }

    private static func whole(_ text: String, _ name: String) throws -> Int {
        guard let value = Int(text) else { throw invalid("\(name) 应为整数") }
        return value
    }

    private static func flag(_ text: String, _ name: String) throws -> Bool {
        switch text.lowercased() {
        case "on", "true", "yes": return true
        case "off", "false", "no": return false
        default: throw invalid("\(name) 应为 on 或 off")
        }
    }

    /// Seconds, or minutes and hours with colons.
    static func time(_ text: String) throws -> Double {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
        let wrong = invalid("位置应为秒数，或 12:30、1:02:03 这样的时间")
        guard (1...3).contains(parts.count) else { throw wrong }
        var seconds = 0.0
        for (index, part) in parts.enumerated() {
            guard let part, part.isFinite, part >= 0, index == 0 || part < 60 else { throw wrong }
            seconds = seconds * 60 + part
        }
        return seconds
    }

    private static func value(_ text: String) -> Any {
        if text == "true" { return true }
        if text == "false" { return false }
        if let number = Double(text), number.isFinite { return number }
        return text
    }
}
