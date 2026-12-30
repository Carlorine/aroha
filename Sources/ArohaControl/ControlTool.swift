import Foundation

/// The command line tool. It lives inside the app and talks to that app alone.
public struct ControlTool {
    let app: URL
    let bundleID: String

    /// `executable`: with symlinks resolved, `Aroha.app/Contents/Helpers/aroha`.
    public init(executable: URL) throws {
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        app = contents.deletingLastPathComponent()
        guard let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              let id = info["CFBundleIdentifier"] as? String else {
            throw ControlFailure("not_installed", "找不到 Aroha：这个命令要留在 Aroha 应用里，用链接调用")
        }
        bundleID = id
    }

    /// Where this process was started from, whatever link led here.
    public static var executable: URL {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(getpid(), &path, UInt32(path.count))
        let text = length > 0 ? String(decoding: path[..<Int(length)].map(UInt8.init(bitPattern:)), as: UTF8.self) : CommandLine.arguments[0]
        return URL(fileURLWithPath: text).resolvingSymlinksInPath()
    }

    private var isEnabled: Bool {
        CFPreferencesAppSynchronize(bundleID as CFString)
        return CFPreferencesCopyAppValue("plugin.\(ControlChannel.moduleID).enabled" as CFString, bundleID as CFString) as? Bool ?? false
    }

    /// The app's answer, as it came.
    public func run(_ command: ControlCommand) throws -> Data {
        try requireModule()
        let end = ContinuousClock.now + .seconds(command.timeout)
        let path = ControlChannel.socket(bundleID: bundleID).path
        let socket = try connect(path, launching: command.launches, until: end)
        defer { close(socket) }
        var arguments = command.arguments
        let left = max(ContinuousClock.now.duration(to: end) / .seconds(1), 1)
        if command.launches { arguments["timeout"] = left }
        let request = try JSONSerialization.data(withJSONObject: ["action": command.action, "arguments": arguments])
        guard request.count <= ControlChannel.largestRequest else { throw ControlFailure("invalid_argument", "参数太长") }
        // An app with too much to do answers without reading: the answer is there even when this fails.
        ControlChannel.writeLine(socket, request, seconds: 5)
        // The app keeps to the time itself and says why; this is for one that hangs.
        switch ControlChannel.readLine(socket, limit: ControlChannel.largestReply, seconds: left + 5) {
        case .line(let reply): return reply
        case .late: throw ControlFailure("timeout", "Aroha 没有在限定时间内答复")
        case .tooLong, .broken: throw ControlFailure("not_running", "Aroha 没有答复就断开了")
        }
    }

    /// Passes on what the app says, line by line, until it hangs up. Returns the exit status.
    func watch() throws -> Int32 {
        try requireModule()
        let socket = try connect(ControlChannel.socket(bundleID: bundleID).path, launching: false, until: .now)
        defer { close(socket) }
        ControlChannel.writeLine(socket, Data(#"{"action":"\#(ControlChannel.watch)"}"#.utf8), seconds: 5)
        var first = Data(), isFirst = true, chunk = [UInt8](repeating: 0, count: 16 << 10)
        while true {
            let count = recv(socket, &chunk, chunk.count, 0)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            let data = Data(chunk[..<count])
            // Not `print`: that keeps lines back when the output is a pipe.
            try FileHandle.standardOutput.write(contentsOf: data)
            guard isFirst else { continue }
            first += data.prefix { $0 != 10 }
            isFirst = !data.contains(10)
        }
        guard !first.isEmpty else { throw ControlFailure("not_running", "Aroha 没有答复就断开了") }
        return Self.status(of: first)
    }

    private func requireModule() throws {
        guard isEnabled else {
            throw ControlFailure("module_disabled", "「终端与 Agent 控制」没有开启，请先在 Aroha 的「模块」页打开")
        }
    }

    private static func status(of reply: Data) -> Int32 {
        guard let answer = try? JSONSerialization.jsonObject(with: reply) as? [String: Any], answer["ok"] as? Bool != true else { return 0 }
        return ControlFailure.status((answer["error"] as? [String: Any])?["code"] as? String ?? "")
    }

    private func connect(_ path: String, launching: Bool, until end: ContinuousClock.Instant) throws -> Int32 {
        var hasLaunched = false
        while true {
            switch ControlChannel.connect(path) {
            case .success(let socket): return socket
            case .failure(let error) where error.code == .ENAMETOOLONG:
                throw ControlFailure("socket_failed", "个人文件夹的路径太长，无法建立控制通道")
            case .failure:
                guard launching else { throw ControlFailure("not_running", "Aroha 没有运行") }
                if !hasLaunched { try launch(); hasLaunched = true }
                guard ContinuousClock.now < end else { throw ControlFailure("not_ready", "Aroha 没有在限定时间内启动好") }
                usleep(100_000)
            }
        }
    }

    /// In the background: whatever the user is doing keeps the focus.
    private func launch() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var arguments = ["-g", "-a", app.path]
        // A copy for checks has its data elsewhere, and is found there by this tool too.
        if let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] { arguments += ["--env", "CFFIXED_USER_HOME=\(home)"] }
        process.arguments = arguments + ["--args", ControlChannel.openDirectly]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw ControlFailure("not_running", "无法启动 Aroha") }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ControlFailure("not_running", "无法启动 Aroha") }
    }

    /// Runs the tool and returns its exit status.
    public static func main(_ words: [String]) -> Int32 {
        if ["help", "--help", "-h"].contains(words.first) {
            print(ControlCommand.help)
            return 0
        }
        do {
            let tool = try ControlTool(executable: executable), command = try ControlCommand.parse(words)
            if command.action == ControlChannel.watch { return try tool.watch() }
            let reply = try tool.run(command)
            print(String(decoding: reply, as: UTF8.self))
            return status(of: reply)
        } catch {
            let failure = error as? ControlFailure ?? ControlFailure("failed", "命令没有完成")
            let data = (try? JSONSerialization.data(withJSONObject: failure.json, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
            print(String(decoding: data, as: UTF8.self))
            return ControlFailure.status(failure.code)
        }
    }
}
