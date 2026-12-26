import Foundation
import ArohaCore

/// One line of a subtitle, in seconds of the film.
public struct SubtitleCue: Sendable, Hashable {
    public var start: Double
    public var end: Double
    public var text: String
    /// A smaller line above `text`: the original in a bilingual subtitle.
    public var note: String?
    public init(start: Double, end: Double, text: String, note: String? = nil) {
        self.start = start; self.end = end; self.text = text; self.note = note
    }
}

public enum SubtitleSlot: String, Sendable { case primary, secondary }

/// The subtitles that modules make while a film plays. To the viewer they are ordinary tracks. A track that grows is a
/// new file each time, which takes the place of the one before once mpv has read it, so what is on screen never goes away.
struct GeneratedSubtitles {
    struct Entry {
        /// Its place in the list: a new file would otherwise move the track to the end each time.
        let order: Int
        /// The file on its way into mpv, and the one mpv shows.
        var coming: ExternalTrack?
        var current: String?
        /// Where it goes once `coming` is there; nil: where it is now.
        var slot: SubtitleSlot?
        var cues: [SubtitleCue] = []
    }

    private(set) var entries: [String: Entry] = [:]
    private var made = 0
    /// Files that were replaced or removed, and whether mpv was told. It may list them for a moment more.
    private var retired: [String: Bool] = [:]

    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-subtitles", isDirectory: true)

    func isGenerated(_ track: Track?) -> Bool { key(of: track) != nil }

    func key(of track: Track?) -> String? {
        guard let file = track?.file else { return nil }
        return entries.first { $0.value.current == file || $0.value.coming?.url.path == file }?.key
    }

    /// Its files are gone as soon as mpv has them, so the lines are kept.
    func cues(of track: Track) -> [SubtitleCue]? {
        key(of: track).flatMap { entries[$0]?.cues }.map(SubtitleText.tidy)
    }

    /// Writes the file for `sub-add`.
    mutating func put(_ key: String, title: String, language: String?, _ cues: [SubtitleCue], noteSize: Int, slot: SubtitleSlot?) throws -> ExternalTrack {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let file = Self.folder.appendingPathComponent(UUID().uuidString + ".srt")
        try Data(Self.srt(cues, noteSize: noteSize).utf8).write(to: file)
        made += 1
        var entry = entries[key] ?? Entry(order: made)
        if let late = entry.coming { discard(late.url) }
        // Text that comes right after doesn't undo it.
        entry.slot = slot ?? entry.slot
        let track = ExternalTrack(kind: .subtitle, url: file, title: title, language: language)
        entry.coming = track
        entry.cues = cues
        entries[key] = entry
        return track
    }

    /// Those given before the film ran.
    var waiting: [ExternalTrack] { entries.values.sorted { $0.order < $1.order }.compactMap(\.coming) }

    mutating func remove(_ key: String) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        if let late = entry.coming { discard(late.url) }
        if let current = entry.current { retired[current] = false }
    }

    mutating func clear() {
        for file in waiting { try? FileManager.default.removeItem(at: file.url) }
        entries = [:]
        retired = [:]
    }

    private mutating func discard(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        retired[file.path] = false
    }

    struct Arrival {
        var track: Track
        /// The track whose place it takes.
        var old: Track?
        var slot: SubtitleSlot?
    }

    /// What has come with this track list.
    mutating func arrivals(in tracks: [Track]) -> [Arrival] {
        var arrived: [Arrival] = []
        for (key, entry) in entries.sorted(by: { $0.value.order < $1.value.order }) {
            guard let coming = entry.coming?.url, let track = tracks.first(where: { $0.file == coming.path }) else { continue }
            let old = entry.current.flatMap { file in tracks.first { $0.file == file } }
            arrived.append(Arrival(track: track, old: old, slot: entry.slot))
            // mpv has it open and never asks for the name again.
            try? FileManager.default.removeItem(at: coming)
            if let file = entry.current { retired[file] = false }
            entries[key]?.coming = nil
            entries[key]?.current = coming.path
            entries[key]?.slot = nil
        }
        return arrived
    }

    /// The list as the viewer should see it, and the tracks mpv has to drop now. Each is named once: its number may soon
    /// belong to another track.
    mutating func tidy(_ tracks: [Track]) -> (shown: [Track], dropped: [Track]) {
        var shown: [Track] = [], own: [(order: Int, track: Track)] = [], dropped: [Track] = []
        for track in tracks {
            if let file = track.file, let told = retired[file] {
                if !told { dropped.append(track) }
                retired[file] = true
            } else if let key = key(of: track), let order = entries[key]?.order {
                own.append((order, track))
            } else {
                shown.append(track)
            }
        }
        return (shown + own.sorted { $0.order < $1.order }.map(\.track), dropped)
    }

    // MARK: Text

    /// SubRip, because only there the viewer's own font, size and colour count. FFmpeg turns `<font size>` into an ASS tag
    /// that `sub-scale` still enlarges.
    static func srt(_ cues: [SubtitleCue], noteSize: Int) -> String {
        var out = ""
        var number = 0
        for cue in cues.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            let text = escaped(cue.text), note = escaped(cue.note ?? "")
            guard cue.start.isFinite, cue.end.isFinite, cue.end > max(cue.start, 0), !(text.isEmpty && note.isEmpty) else { continue }
            number += 1
            out += "\(number)\n\(time(cue.start)) --> \(time(cue.end))\n"
            if !note.isEmpty { out += text.isEmpty ? note : "<font size=\"\(noteSize)\">\(note)</font>\n" }
            out += text + "\n\n"
        }
        return out
    }

    private static func time(_ seconds: Double) -> String {
        let ms = Int((min(max(seconds, 0), 359_999) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// Keeps a cue's own characters from being read as markup: by SubRip (an empty line, `<b>`), by FFmpeg (`{\an8}`,
    /// `{y:i}`) or by libass (`\N`, `{…}`). U+2060 is what mpv itself puts after a backslash; it has no width.
    static func escaped(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out = ""
        for character in lines.joined(separator: "\n").unicodeScalars {
            switch character {
            case "\\": out += "\\\u{2060}"
            case "{": out += "\\{\u{2060}"
            case "}": out += "\\}"
            case "<": out += "<\u{2060}"
            case "\0": break
            default: out.unicodeScalars.append(character)
            }
        }
        // A line of times would begin the next cue.
        return out.replacingOccurrences(of: "-->", with: "--\u{2060}>")
    }
}

public extension PlayerModel {
    /// Adds a subtitle a module made, or replaces the one it gave the same `key`. It goes away with the film. `slot`: where
    /// it is shown from now on; nil leaves things as they are, on or off.
    func putSubtitle(_ key: String, title: String, language: String?, cues: [SubtitleCue], slot: SubtitleSlot? = nil) throws {
        guard request != nil else { return }
        let track = try session.generated.put(key, title: title, language: language, cues, noteSize: Self.noteSize, slot: slot)
        // Before that mpv has no film to add it to.
        if session.started { addExternal(track) }
    }

    func removeSubtitle(_ key: String) {
        session.generated.remove(key)
        settleGeneratedSubtitles()
    }

    /// The `key` of a track that a module made.
    func subtitleKey(of track: Track) -> String? { session.generated.key(of: track) }

    /// Another one each time something is loaded.
    var loadId: Int { session.loadToken }
}

extension PlayerModel {
    /// `sub-font-size` counts 720 units to the height of the picture, a SubRip tag 288.
    private static var noteSize: Int {
        let own = MpvUserConfig.parse(Settings.string(.mpvConf, default: "")).last { $0.0 == "sub-font-size" }.flatMap { Double($0.1) }
        return max(1, Int(((own ?? 38) * 288 / 720 * 0.62).rounded()))
    }

    /// After every new track list.
    func settleGeneratedSubtitles() {
        for arrival in session.generated.arrivals(in: tracks) {
            let id = arrival.track.id
            let slot = arrival.slot ?? arrival.old.flatMap { old -> SubtitleSlot? in
                old.isSelected ? .primary : old.id == secondarySubtitleId ? .secondary : nil
            }
            switch slot {
            case .primary:
                engine?.setProperty("sid", string: String(id))
                tracks = tracks.map { track in
                    var track = track
                    if track.kind == .subtitle { track.isSelected = track.id == id }
                    return track
                }
            case .secondary:
                showSecondary(id)
                secondarySubtitleId = id
            case nil: continue
            }
            if isPaused { redrawPausedFrame() }
        }
        let (shown, dropped) = session.generated.tidy(tracks)
        guard shown != tracks else { return }
        tracks = shown
        for track in dropped {
            // mpv takes it off the picture by itself.
            if track.id == secondarySubtitleId { secondarySubtitleId = nil }
            engine?.command(["sub-remove", String(track.id)])
            if track.isSelected, isPaused { redrawPausedFrame() }
        }
    }

    /// Before the track goes there: mpv strips the upper subtitle of its looks, and a small line would come out large.
    func showSecondary(_ id: Int?) {
        if let id, !MpvUserConfig.parse(Settings.string(.mpvConf, default: "")).contains(where: { $0.0 == "secondary-sub-ass-override" }) {
            let isOwn = session.generated.isGenerated(tracks.first { $0.kind == .subtitle && $0.id == id })
            engine?.setProperty("secondary-sub-ass-override", string: isOwn ? "scale" : "strip")
        }
        engine?.setProperty("secondary-sid", string: id.map(String.init) ?? "no")
    }

    /// What the viewer chose for the show. A subtitle that exists only until the film ends is no choice to keep.
    func rememberSubtitles(editingPrimary: Bool) {
        let primary = selectedSubtitle, secondary = secondarySubtitle, own = session.generated
        guard !own.isGenerated(editingPrimary ? primary : secondary) else { return }
        session.subtitleSelection.remember(primary: own.isGenerated(primary) ? nil : primary,
                                           secondary: own.isGenerated(secondary) ? nil : secondary, editingPrimary: editingPrimary)
    }
}
