import AppKit
import Observation
import ArohaControl
import ArohaCore
import ArohaPlayer
import ArohaPluginSDK

/// 终端与 Agent 控制: lets the user's own programs call the actions of `PlayerActions` through a socket file, and adds the
/// ones that need the catalog: opening something by name, searching, and the viewing history.
@MainActor
final class ControlPlugin: BuiltinPlugin {
    static let manifest = PluginManifest(
        id: ControlChannel.moduleID, name: "终端与 Agent 控制",
        summary: "让终端和你的 AI 助手用命令打开影片、控制播放。只接受这台 Mac 上当前用户的命令，不开放网络端口",
        symbol: "terminal", tint: "#8E8E93", enabledByDefault: false, category: "工具")

    /// What the settings page shows.
    @MainActor @Observable final class State {
        static let shared = State()
        var isListening = false
        var problem: String?
    }

    static var settings: PluginSettings { PluginSettings(pluginId: ControlChannel.moduleID) }
    /// Whether the user lets commands read what was watched. Only the settings page writes it.
    static var allowsHistory: Bool {
        get { settings.bool("allowsHistory") }
        set { settings.set("allowsHistory", newValue) }
    }

    private static weak var live: ControlPlugin?
    private var server: ControlServer?

    init() {}

    func activate(_ context: PluginContext) async {
        for action in ControlActions().all { context.add(action) }
        let id = Bundle.main.bundleIdentifier ?? "win.aroha.player2"
        let file = ControlChannel.socket(bundleID: id, support: ArohaPaths.appSupport)
        let server = ControlServer(file: file, changes: { await PlayerActions.shared.changes() }) { name, arguments in
            try await PlayerActions.shared.perform(name, arguments)
        }
        do {
            try server.start()
            self.server = server
            Self.live = self
            State.shared.isListening = true
            State.shared.problem = nil
        } catch {
            State.shared.problem = error.localizedDescription
            Log.warn("control", "not listening: \(error.localizedDescription)")
        }
    }

    func deactivate() {
        server?.stop()
        server = nil
        State.shared.isListening = false
        State.shared.problem = nil
    }

    /// The app is about to quit.
    static func close() { live?.deactivate() }
}
