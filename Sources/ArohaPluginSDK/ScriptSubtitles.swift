import CryptoKit
import Foundation
@preconcurrency import JavaScriptCore
import Observation
import SwiftUI
import ArohaCore
import ArohaDesign
import ArohaPlayer

/// A tab that a module has in the player's subtitle popover (`aroha.subtitles.panel`).
public struct SubtitlePanel: Identifiable {
    /// The module's id: each has one at most.
    public var id: String { pluginId }
    public var pluginId = ""
    public var title: String
    public var content: @MainActor () -> AnyView
}

/// `aroha.subtitles`: reads the subtitles of the film that plays, adds others, and has a tab where they are chosen.
@MainActor
final class ScriptSubtitles {
    static let panelId = "Subtitles", panelWidth = 276.0, maxPanels = 3
    private static let maxCues = 20_000, maxBytes = 8 << 20, maxTracks = 8

    private let module: String
    private let player: PlayerModel
    private var handlers: [() -> Void] = []
    private var isWatching = false
    /// Tracks waiting for their turn: each is replaced once a second at most, and the last one counts.
    private var waiting: [String: Track] = [:]
    private var turns: [String: Task<Void, Never>] = [:]
    private var own: Set<String> = []
    private var film = -1

    private struct Track { var title: String; var language: String?; var cues: [SubtitleCue]; var slot: SubtitleSlot? }

    init(module: String, player: PlayerModel = .shared) { self.module = module; self.player = player }

    func close() {
        handlers = []
        checkFilm()
        drop()
        for id in own { player.removeSubtitle(key(id)) }
        own = []
    }

    private func drop() {
        turns.values.forEach { $0.cancel() }
        turns = [:]
        waiting = [:]
    }

    private func key(_ id: String) -> String { module + "/" + id }

    // MARK: The list

    /// Numbers of tracks change when a growing one is replaced; the names of those that modules made don't.
    private func name(_ track: ArohaPlayer.Track) -> String { player.subtitleKey(of: track) ?? String(track.id) }

    var list: [[String: Any]] {
        player.tracks.filter { $0.kind == .subtitle }.map { track in
            let key = player.subtitleKey(of: track), prefix = module + "/"
            var entry: [String: Any] = ["id": key ?? String(track.id), "text": !track.isPictureSubtitle, "external": track.isExternal,
                                        "selected": track.isSelected, "secondary": track.id == player.secondarySubtitleId]
            entry["title"] = track.title ?? NSNull() as Any
            entry["language"] = track.language ?? NSNull() as Any
            entry["codec"] = track.codec ?? NSNull() as Any
            entry["own"] = key.flatMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil } ?? NSNull() as Any
            return entry
        }
    }

    func read(_ id: String) async throws -> [String: Any] {
        guard let track = player.tracks.first(where: { $0.kind == .subtitle && name($0) == id }) else { throw SubtitleProblem.gone }
        let cues: [SubtitleCue]
        do { cues = try await player.subtitleCues(track.id) } catch is CancellationError { throw ScriptLibrary.Failure("已取消") }
        return ["cues": cues.map { ["start": Self.rounded($0.start), "end": Self.rounded($0.end), "text": $0.text] as [String: Any] },
                "language": track.language ?? NSNull() as Any, "title": track.title ?? NSNull() as Any]
    }

    /// A millisecond is as fine as subtitles get, and 0.1 + 0.2 looks odd in a script.
    private static func rounded(_ seconds: Double) -> Double { (seconds * 1000).rounded() / 1000 }

    // MARK: Adding

    /// Throws in words for the module's author.
    func add(_ json: String) throws {
        func wrong(_ what: String) -> ScriptLibrary.Failure { ScriptLibrary.Failure("subtitles.add：" + what) }
        guard json.utf8.count <= Self.maxBytes else { throw wrong("内容超过 8 MB") }
        guard let object = ScriptPlugin.json(json) as? [String: Any], let id = object["id"] as? String, !id.isEmpty, id.count <= 80,
              let title = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title.count <= 80,
              let list = object["cues"] as? [[String: Any]] else { throw wrong("要有 id、title 和 cues") }
        guard list.count <= Self.maxCues else { throw wrong("最多 20000 行") }
        let cues = try list.map { cue in
            guard let start = cue["start"] as? Double, let end = cue["end"] as? Double, let text = cue["text"] as? String,
                  start.isFinite, end.isFinite, text.count <= 2000 else { throw wrong("每行要有 start、end 和 text") }
            return SubtitleCue(start: start, end: end, text: text, note: (cue["note"] as? String).map { String($0.prefix(2000)) })
        }
        guard player.request != nil else { return }
        checkFilm()
        guard own.contains(id) || own.count < Self.maxTracks else { throw wrong("一个模块最多 8 条字幕") }
        own.insert(id)
        // One that still waits keeps the place it asked for.
        let slot = (object["select"] as? String).flatMap(SubtitleSlot.init) ?? waiting[id]?.slot
        waiting[id] = Track(title: title, language: (object["language"] as? String).map { String($0.prefix(20)) }, cues: cues, slot: slot)
        if turns[id] == nil { put(id) }
    }

    private func put(_ id: String) {
        guard let track = waiting.removeValue(forKey: id) else { return turns[id] = nil }
        do { try player.putSubtitle(key(id), title: track.title, language: track.language, cues: track.cues, slot: track.slot) } catch {
            Log.warn("script.\(module)", "subtitle not written: \(error.localizedDescription)")
        }
        turns[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            checkFilm()
            if turns[id] != nil { put(id) }
        }
    }

    func remove(_ id: String) {
        checkFilm()
        guard own.remove(id) != nil else { return }
        waiting[id] = nil
        turns.removeValue(forKey: id)?.cancel()
        player.removeSubtitle(key(id))
    }

    /// What was made for one film never gets into the next.
    private func checkFilm() {
        guard film != player.loadId else { return }
        film = player.loadId
        drop()
        own = []
    }

    // MARK: Changes

    func onChange(_ handler: @escaping () -> Void) {
        handlers.append(handler)
        if !isWatching { isWatching = true; watch() }
    }

    private struct State: Equatable { var tracks: [ArohaPlayer.Track]; var secondary: Int?; var film: String? }

    private func watch() {
        let state: @MainActor @Sendable () -> State = { [player] in
            State(tracks: player.tracks.filter { $0.kind == .subtitle }, secondary: player.secondarySubtitleId, film: player.request.map(Self.film))
        }
        let seen = state()
        withObservationTracking { _ = state() } onChange: { [weak self] in
            // This runs just before the change.
            Task { @MainActor in
                guard let self, !self.handlers.isEmpty else { return }
                if state() != seen { self.handlers.forEach { $0() } }
                self.watch()
            }
        }
    }

    // MARK: The film

    /// The same film from the same source always gets the same text. It gives nothing away of an address or a path.
    static func film(_ request: PlaybackRequest) -> String {
        if let ref = request.item?.ref { return ref.description }
        let place = request.url.isFileURL ? request.url.standardizedFileURL.path : request.url.absoluteString
        return "file/" + SHA256.hash(data: Data(place.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

extension ScriptPlugin {
    private var canSubtitle: Bool { jsContext != nil && manifest.requires?.contains("subtitles") == true }
    private static let notRequired = "manifest.json 的 requires 里没有 \"subtitles\""

    func installSubtitles(_ def: (String, Any) -> Void) {
        let list: @convention(block) () -> String? = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.canSubtitle, let data = try? JSONSerialization.data(withJSONObject: self.subtitles.list) else { return nil }
                return String(decoding: data, as: UTF8.self)
            }
        }
        def("subtitlesList", list)

        let read: @convention(block) (JSValue, JSValue, JSValue) -> Void = { [weak self] id, resolve, reject in
            MainActor.assumeIsolated {
                let id = Self.text(id) ?? ""
                self?.answer(resolve, reject) { plugin in
                    guard plugin.canSubtitle else { throw ScriptLibrary.Failure(Self.notRequired) }
                    let found = try await plugin.subtitles.read(id)
                    return String(decoding: try JSONSerialization.data(withJSONObject: found), as: UTF8.self)
                }
            }
        }
        def("subtitlesRead", read)

        // Answers with what is wrong, or "".
        let add: @convention(block) (JSValue) -> String = { [weak self] track in
            MainActor.assumeIsolated {
                guard let self, self.canSubtitle else { return Self.notRequired }
                do { try self.subtitles.add(Self.text(track) ?? "") } catch { return error.localizedDescription }
                return ""
            }
        }
        def("subtitlesAdd", add)

        let remove: @convention(block) (JSValue) -> Void = { [weak self] id in
            MainActor.assumeIsolated { if let self, self.canSubtitle, let id = Self.text(id) { self.subtitles.remove(id) } }
        }
        def("subtitlesRemove", remove)

        let onChange: @convention(block) (JSValue) -> Void = { [weak self] fn in
            MainActor.assumeIsolated {
                guard let self, self.canSubtitle else { return }
                self.subtitles.onChange { [weak self] in self?.call(fn, []) }
            }
        }
        def("subtitlesOnChange", onChange)

        let panel: @convention(block) (JSValue, JSValue, JSValue, JSValue) -> Void = { [weak self] _, title, _, event in
            MainActor.assumeIsolated { self?.addPanel(title: Self.text(title), event) }
        }
        def("subtitlesPanel", panel)
    }

    private func addPanel(title: String?, _ event: JSValue) {
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard canSubtitle else { return refuse("subtitles.panel: \"subtitles\" is missing in requires") }
        guard isStarting, panel == nil, let context, (1...4).contains(title.count), title.unicodeScalars.count <= 16 else {
            return refuse("subtitles.panel: needs a title of at most 4 characters, once, only while the script starts")
        }
        let page = makePage(ScriptSubtitles.panelId, event, width: ScriptSubtitles.panelWidth)
        panel = page
        let artwork = artwork
        context.add(SubtitlePanel(title: title) { AnyView(ScriptPanelView(page: page, artwork: artwork).id(ObjectIdentifier(page))) })
    }
}

/// The module's tab. It is always dark, like the popover it is in.
struct ScriptPanelView: View {
    let page: ScriptPage
    let artwork: ScriptArtwork

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = page.error {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(error).font(.system(size: FontSize.footnote)).foregroundStyle(Theme.secondaryText).lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重试") { page.reload() }
                        .buttonStyle(.plain).font(.system(size: FontSize.footnote, weight: .medium)).foregroundStyle(Theme.accent)
                }
            }
            if let shown = page.content {
                PagePanel(shown.parts) { page.send(shown.revision, $0, $1) }
            } else if page.error == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .frame(width: ScriptSubtitles.panelWidth, alignment: .leading)
        .environment(\.pageArtwork, artwork)
        .environment(\.pageAttempt, page.attempt)
        .environment(\.colorScheme, .dark)
        .onAppear { page.appear(width: ScriptSubtitles.panelWidth) }
        .onDisappear { page.disappear() }
    }
}
