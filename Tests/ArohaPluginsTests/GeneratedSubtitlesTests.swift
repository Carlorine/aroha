import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
@testable import ArohaCore
@testable import ArohaPlayer

/// Subtitles that modules make, in the real mpv, without a window.
@MainActor @Suite(.serialized) struct GeneratedSubtitlesTests {
    /// Half a minute of grey, one picture a second.
    static func film(_ name: String = "grey", width: Int = 640, height: Int = 360, rate: Int = 1) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-subtitle-test-\(name).y4m")
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        let frame = Data("FRAME\n".utf8) + Data(repeating: 60, count: width * height) + Data(repeating: 128, count: width * height / 2)
        var data = Data("YUV4MPEG2 W\(width) H\(height) F\(rate):1 Ip A1:1 C420jpeg\n".utf8)
        for _ in 0..<30 * rate { data += frame }
        try data.write(to: url)
        return url
    }

    static func playing(_ url: URL? = nil) async throws -> PlayerModel {
        TestFilms.rehearse()
        let model = PlayerModel()
        model.load(PlaybackRequest(url: try url ?? film(), title: "grey"))
        try #require(await TestRoom.until(20) { model.session.started })
        model._setPaused(true)
        return model
    }

    private func line(_ text: String, note: String? = nil) -> [SubtitleCue] { [SubtitleCue(start: 0, end: 30, text: text, note: note)] }

    private func own(_ model: PlayerModel) -> [Track] { model.tracks.filter { model.subtitleKey(of: $0) != nil } }

    /// Heights of the lines of text in the picture, from the top, and where the first begins (0–1).
    private func textLines(_ model: PlayerModel) async throws -> (heights: [Int], top: Double) {
        model.seek(to: 5)
        try await Task.sleep(for: .milliseconds(600))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-shot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        model.command(["screenshot-to-file", file.path, "subtitles"])
        try #require(await TestRoom.until(5) { CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } != nil })
        let image = try #require(CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        var heights: [Int] = [], top: Int?, wasText = false
        for row in 0..<image.height {
            let isText = pixels[(row * image.width)..<((row + 1) * image.width)].contains { $0 > 170 }
            if isText { heights = wasText ? heights.dropLast() + [heights.last! + 1] : heights + [1]; top = top ?? row }
            wasText = isText
        }
        return (heights, Double(top ?? 0) / Double(image.height))
    }

    @Test func noteIsSmallerInBothSlotsAndFollowsTheViewersSize() async throws {
        let model = try await Self.playing()
        defer { model.stop() }
        for slot in [SubtitleSlot.primary, .secondary] {
            for scale in ["1", "2"] {
                model.setProperty("sub-scale", scale)
                try model.putSubtitle("a", title: "中文", language: "zh", cues: line("HHHH", note: "HHHH"), slot: slot)
                try #require(await TestRoom.until(5) { own(model).count == 1 })
                let (heights, top) = try await textLines(model)
                try #require(heights.count == 2, "\(slot) \(scale): \(heights)")
                #expect(Double(heights[0]) < Double(heights[1]) * 0.75, "\(slot) \(scale): \(heights)")
                #expect(heights[1] > (scale == "1" ? 8 : 18), "\(slot) \(scale): \(heights)")
                #expect(slot == .primary ? top > 0.6 : top < 0.2)
                model.removeSubtitle("a")
                try #require(await TestRoom.until(5) { own(model).isEmpty })
            }
        }
    }

    @Test func replacingKeepsTheSlotAndLeavesNothingBehind() async throws {
        let model = try await Self.playing()
        defer { model.stop() }
        try model.putSubtitle("low", title: "低", language: "zh", cues: line("one"), slot: .primary)
        try model.putSubtitle("high", title: "高", language: "ja", cues: line("two"), slot: .secondary)
        try #require(await TestRoom.until(5) { own(model).count == 2 && model.secondarySubtitle != nil && model.selectedSubtitle != nil })
        for round in 1...4 {
            let before = own(model).map(\.id)
            try model.putSubtitle("low", title: "低", language: "zh", cues: line("one \(round)"))
            try model.putSubtitle("high", title: "高", language: "ja", cues: line("two \(round)"))
            try #require(await TestRoom.until(5) { Set(own(model).map(\.id)).isDisjoint(with: before) })
            #expect(own(model).map(\.title) == ["低", "高"])
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.selectedSubtitle.flatMap(model.subtitleKey) == "low")
        #expect(model.secondarySubtitle.flatMap(model.subtitleKey) == "high")
        model.seek(to: 5)
        try await Task.sleep(for: .milliseconds(500))
        #expect(await model.property("sub-text") == "one 4")
        #expect(await model.property("secondary-sub-text") == "two 4")
        #expect(PlayerModel.parseTracks(await model.property("track-list")).filter { $0.kind == .subtitle }.count == 2)

        // Switched off by the viewer: new text doesn't bring it back.
        model.selectTrack(.subtitle, id: nil)
        let before = own(model).map(\.id)
        try model.putSubtitle("low", title: "低", language: "zh", cues: line("one 5"))
        try #require(await TestRoom.until(5) { own(model).map(\.id) != before })
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.selectedSubtitle == nil)
        #expect(model.secondarySubtitle.flatMap(model.subtitleKey) == "high")

        // One that mpv never got to see.
        try model.putSubtitle("late", title: "晚", language: nil, cues: line("three"))
        model.stop()
        #expect(try FileManager.default.contentsOfDirectory(atPath: GeneratedSubtitles.folder.path) == [])
    }

    @Test func askingForASlotAgainPutsTheTrackThere() async throws {
        let model = try await Self.playing()
        defer { model.stop() }
        func isShown(_ primary: String?, _ secondary: String?) -> Bool {
            model.selectedSubtitle.flatMap(model.subtitleKey) == primary && model.secondarySubtitle.flatMap(model.subtitleKey) == secondary
        }
        try model.putSubtitle("a", title: "A", language: nil, cues: line("one"), slot: .primary)
        try #require(await TestRoom.until(5) { isShown("a", nil) })
        model.selectTrack(.subtitle, id: nil)
        // More text on its heels, before mpv has the first.
        try model.putSubtitle("a", title: "A", language: nil, cues: line("two"), slot: .primary)
        try model.putSubtitle("a", title: "A", language: nil, cues: line("three"))
        try #require(await TestRoom.until(5) { isShown("a", nil) })
        model.seek(to: 5)
        try await Task.sleep(for: .milliseconds(500))
        #expect(await model.property("sub-text") == "three")
        // From one slot to the other.
        try model.putSubtitle("a", title: "A", language: nil, cues: line("four"), slot: .secondary)
        try #require(await TestRoom.until(5) { isShown(nil, "a") })
        try await Task.sleep(for: .milliseconds(500))
        #expect(await model.property("secondary-sub-text") == "four")
        // It was asked for once, not for good.
        model.selectSecondarySubtitle(nil)
        let before = own(model).map(\.id)
        try model.putSubtitle("a", title: "A", language: nil, cues: line("five"))
        try #require(await TestRoom.until(5) { own(model).map(\.id) != before })
        #expect(isShown(nil, nil))
    }

    private func answered(_ model: PlayerModel) async -> Bool { await TestRoom.until(5) { model.session.slotRequests.isEmpty } }

    @Test func switchedOffStaysOffWhateverIsStillOnItsWay() async throws {
        let model = try await Self.playing()
        defer { model.stop() }
        try model.putSubtitle("a", title: "A", language: nil, cues: line("1"), slot: .primary)
        try #require(await TestRoom.until(5) { model.selectedSubtitle != nil })
        try #require(await answered(model))
        #expect(model.selectedSubtitle.flatMap(model.subtitleKey) == "a")
        let list = try #require(await model.property("track-list"))
        model.selectTrack(.subtitle, id: nil)
        // Made before mpv got to it.
        model.handle(.properties(["track-list": MpvValue(string: list)]))
        #expect(model.selectedSubtitle == nil)
        let first = own(model).map(\.id)
        try model.putSubtitle("a", title: "A", language: nil, cues: line("2"))
        try #require(await TestRoom.until(5) { own(model).map(\.id) != first })
        try #require(await answered(model))
        #expect(model.selectedSubtitle == nil)
        #expect(await model.property("sid") == "no")

        // Asked for by the module, switched off before mpv had the file.
        try model.putSubtitle("b", title: "B", language: nil, cues: line("1"), slot: .primary)
        model.selectTrack(.subtitle, id: nil)
        try #require(await TestRoom.until(5) { own(model).count == 2 })
        try #require(await answered(model))
        #expect(model.selectedSubtitle == nil)
        #expect(await model.property("sid") == "no")

        // The upper slot.
        let id = try #require(own(model).first).id
        model.selectSecondarySubtitle(id)
        try #require(await answered(model))
        #expect(model.secondarySubtitle?.id == id)
        model.selectSecondarySubtitle(nil)
        model.handle(.properties(["secondary-sid": MpvValue(string: String(id))]))
        #expect(model.secondarySubtitle == nil)
        try #require(await answered(model))
        #expect(model.secondarySubtitle == nil)
    }

    @Test func aRequestEndsWithoutTheTrackToo() async throws {
        let model = try await Self.playing()
        defer { model.stop() }
        try model.putSubtitle("a", title: "A", language: nil, cues: line("1"))
        try #require(await TestRoom.until(5) { own(model).count == 1 })
        let id = own(model)[0].id
        // No such track.
        for slot in [SubtitleSlot.primary, .secondary] {
            model.showSubtitle(id + 50, in: slot)
            #expect(model.session.slotRequests[slot] != nil)
            try #require(await answered(model))
        }
        #expect(model.selectedSubtitle == nil && model.secondarySubtitle == nil)
        // Another film before the answer.
        model.showSubtitle(id, in: .primary)
        model.load(PlaybackRequest(url: try Self.film(), title: "grey"))
        #expect(model.session.slotRequests.isEmpty)
        try #require(await TestRoom.until(20) { model.session.started })
        #expect(model.tracks.allSatisfy { $0.kind != .subtitle } && model.selectedSubtitle == nil)
    }

    /// A show whose films have an English and a Japanese subtitle, and what is remembered for it.
    @MainActor private final class Show {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-choice-\(UUID().uuidString)", isDirectory: true)
        let request: PlaybackRequest

        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let film = folder.appendingPathComponent("film.y4m")
            try FileManager.default.copyItem(at: GeneratedSubtitlesTests.film(), to: film)
            var request = PlaybackRequest(url: film, title: "grey")
            for language in ["en", "ja"] {
                let file = folder.appendingPathComponent(language + ".srt")
                try Data("1\n00:00:00,000 --> 00:00:30,000\n\(language)\n".utf8).write(to: file)
                request.externalSubtitles.append(ExternalTrack(kind: .subtitle, url: file, title: language, language: language))
            }
            self.request = request
            TestFilms.rehearse()
        }

        func end() {
            forget()
            try? FileManager.default.removeItem(at: folder)
        }

        var key: String {
            "subtitle.pair." + Data(SHA256.hash(data: Data(request.url.standardizedFileURL.path.utf8))).base64EncodedString()
        }

        func forget() { Settings.defaults.removeObject(forKey: key) }

        private func saved() -> SubtitleSelection {
            PlayerModel.isRehearsal = false
            defer { PlayerModel.isRehearsal = true }
            return SubtitleSelection(request: request)
        }

        /// What the next episode shows, where mpv itself takes the Japanese subtitle. nil: nothing is remembered.
        func next() -> [String?]? {
            let tracks = ["en", "ja"].enumerated().map { place, language in
                Track(id: place + 1, kind: .subtitle, title: language, language: language, codec: "subrip", isExternal: true,
                      isSelected: language == "ja", isDefault: false)
            }
            var selection = saved()
            guard let shown = selection.restore(tracks: tracks) else { return nil }
            return [shown.primary, shown.secondary].map { id in tracks.first { $0.id == id }?.language }
        }

        /// Plays a film where mpv takes `main`, with a module's track in `slot`, and lets the viewer choose.
        func next(main: String? = "ja", module slot: SubtitleSlot? = nil, _ choose: (PlayerModel, _ en: Int, _ ja: Int) -> Void) async throws -> [String?]? {
            forget()
            let model = PlayerModel()
            defer { model.stop() }
            model.load(request)
            func id(_ language: String?) -> Int? { model.tracks.first { $0.kind == .subtitle && $0.language == language }?.id }
            try #require(await TestRoom.until(20) { model.session.started && id("en") != nil && id("ja") != nil })
            model._setPaused(true)
            model._setPropertyString("sid", main.flatMap(id).map(String.init) ?? "no")
            try #require(await TestRoom.until(5) { model.selectedSubtitle?.language == main })
            model.session.subtitleSelection = saved()
            if let slot {
                try model.putSubtitle("a", title: "A", language: nil, cues: [SubtitleCue(start: 0, end: 30, text: "1")], slot: slot)
                try #require(await TestRoom.until(5) { (slot == .primary ? model.selectedSubtitle : model.secondarySubtitle).flatMap(model.subtitleKey) == "a" })
            }
            choose(model, try #require(id("en")), try #require(id("ja")))
            return next()
        }
    }

    @Test func aModulesTrackIsNoChoiceForTheShow() async throws {
        let show = try Show()
        defer { show.end() }
        // The original above the translation.
        #expect(try await show.next(module: .primary) { model, en, _ in model.selectSecondarySubtitle(en) } == ["ja", "en"])
        #expect(try await show.next(module: .primary) { model, en, _ in
            model.selectSecondarySubtitle(en)
            model.selectSecondarySubtitle(nil)
        } == ["ja", nil])
        // And below it.
        #expect(try await show.next(module: .secondary) { model, en, _ in model.selectTrack(.subtitle, id: en) } == ["en", nil])
        // Only the translation was switched off.
        #expect(try await show.next(module: .primary) { model, _, _ in model.selectTrack(.subtitle, id: nil) } == nil)
    }

    /// The expected values are what the code of 2.2.0 answered.
    @Test func withoutAModuleChoicesAreKeptAsIn220() async throws {
        let show = try Show()
        defer { show.end() }
        #expect(try await show.next { model, _, _ in model.selectTrack(.subtitle, id: nil) } == [nil, nil])
        #expect(try await show.next(main: nil) { model, en, _ in model.selectSecondarySubtitle(en) } == [nil, "en"])
        #expect(try await show.next { model, en, _ in model.selectSecondarySubtitle(en) } == ["ja", "en"])
        #expect(try await show.next { model, en, _ in
            model.selectSecondarySubtitle(en)
            model.selectTrack(.subtitle, id: en)
        } == ["en", nil])
        for (main, expected) in [("ja", ["ja", nil]), (nil, [nil, nil])] as [(String?, [String?])] {
            #expect(try await show.next(main: main) { model, en, _ in
                model.selectSecondarySubtitle(en)
                model.selectSecondarySubtitle(nil)
            } == expected)
        }
        #expect(try await show.next { model, en, _ in
            model.selectSecondarySubtitle(en)
            model.selectTrack(.subtitle, id: nil)
            model.resetSubtitleSelection()
        } == nil)

        // Saved by 2.2.0 itself.
        let en = #"{"track":{"_0":{"codec":"subrip","title":"29OknQ2Qa07ZIWtzMw0vsIDvL3WMEvOIUGgiLl4XFRw=","language":"en","external":true,"signsOnly":false}}}"#
        for (saved, expected) in [(#"{"bottom":{"off":{}},"top":\#(en)}"#, [nil, "en"]), (#"{"top":{"off":{}},"bottom":\#(en)}"#, ["en", nil]),
                                  (#"{"bottom":{"off":{}},"top":{"off":{}}}"#, [nil, nil])] as [(String, [String?])] {
            Settings.defaults.set(Data(saved.utf8), forKey: show.key)
            #expect(show.next() == expected)
        }
    }

    @Test func textOnTheHeelsOfTheFirstStaysOn() async throws {
        let model = try await Self.playing()
        defer { model.stop() }
        for slot in [SubtitleSlot.primary, .secondary] {
            func shown() -> Track? { slot == .primary ? model.selectedSubtitle : model.secondarySubtitle }
            for round in 0..<15 {
                let key = "\(slot)\(round)"
                try model.putSubtitle(key, title: key, language: nil, cues: line("1"), slot: slot)
                for text in ["2", "3"] {
                    try #require(await TestRoom.until(5) { shown().flatMap(model.subtitleKey) == key })
                    try model.putSubtitle(key, title: key, language: nil, cues: line(text))
                }
                try await Task.sleep(for: .milliseconds(150))
                #expect(shown().flatMap(model.subtitleKey) == key)
                let id = await model.property(slot == .primary ? "sid" : "secondary-sid")
                #expect(id == shown().map { String($0.id) }, "\(key)")
                model.removeSubtitle(key)
            }
        }
    }

    /// What mpv itself says while the text grows during playback.
    @Test func aGrowingTrackIsNeverGone() async throws {
        let model = try await Self.playing(Self.film("smooth", width: 160, height: 90, rate: 25))
        defer { model.stop() }
        try model.putSubtitle("a", title: "A", language: nil, cues: line("0"), slot: .primary)
        try #require(await TestRoom.until(5) { model.selectedSubtitle != nil })
        model.seek(to: 1)
        model._setPaused(false)
        try await Task.sleep(for: .milliseconds(500))
        var texts: [String?] = [], tracks: [String?] = []
        let watched = [model.observe("sub-text") { texts.append($0) }, model.observe("sid") { tracks.append($0) }]
        defer { watched.forEach(model.unobserve) }
        var gone = 0
        for round in 1...12 {
            let before = own(model).map(\.id)
            try model.putSubtitle("a", title: "A", language: nil, cues: line("\(round)"))
            _ = await TestRoom.until(3) {
                if model.selectedSubtitle == nil { gone += 1 }
                return own(model).map(\.id) != before
            }
            for _ in 0..<30 {
                if model.selectedSubtitle == nil { gone += 1 }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(gone == 0)
        #expect(!tracks.contains("no"), "\(tracks)")
        #expect(!texts.contains(""), "\(texts)")
        #expect(texts.last == "12", "\(texts)")
    }

    @Test func whatACueContainsIsShownAsItIs() async throws {
        let model = try await Self.playing()
        defer { model.stop() }
        let odd = "a{\\an8}b <b>c</b> <3 {y:i}d \\N e} {f}\n\n7\n00:00:01,000 --> 00:00:02,000\nx"
        try model.putSubtitle("odd", title: "怪", language: nil, cues: line(odd), slot: .primary)
        try #require(await TestRoom.until(5) { model.selectedSubtitle != nil })
        model.seek(to: 5)
        try await Task.sleep(for: .milliseconds(500))
        let shown = try #require(await model.property("sub-text/ass"))
        let bare = shown.replacingOccurrences(of: "\u{2060}", with: "")
        #expect(bare == "a\\{\\an8\\}b <b>c</b> <3 \\{y:i\\}d \\N e\\} \\{f\\}\\N7\\N00:00:01,000 --> 00:00:02,000\\Nx")
        // Unescaped, each of these would be a command.
        #expect(!shown.contains("\\an8") && !shown.contains("{\\") && !shown.contains("\\N e"))
        // What a module reads back is what it gave.
        let id = try #require(model.selectedSubtitle?.id)
        #expect(try await model.subtitleCues(id).map(\.text).first?.hasPrefix("a{\\an8}b <b>c</b>") == true)
    }

    @Test func anotherFilmEndsAReadAndTakesTheTracksAway() async throws {
        let model = try await Self.playing()
        defer { model.stop() }
        let server = try SlowServer()
        defer { server.stop() }
        model.addExternal(ExternalTrack(kind: .subtitle, url: Bundle.fixture("a.srt", "1\n00:00:01,000 --> 00:00:02,000\nhi\n"), title: "a"))
        try #require(await TestRoom.until(5) { model.tracks.contains { $0.kind == .subtitle } })
        try model.putSubtitle("own", title: "自", language: nil, cues: line("x"))
        try #require(await TestRoom.until(5) { own(model).count == 1 })
        // The same track, as if it came from a server that never answers.
        model.tracks = model.tracks.map { track in
            var track = track
            if track.title == "a" { track.file = "http://127.0.0.1:\(server.port)/a.srt" }
            return track
        }
        let id = try #require(model.tracks.first { $0.title == "a" }?.id)
        let read = Task { try await model.subtitleCues(id) }
        try #require(await TestRoom.until(5) { server.isAsked })
        model.load(PlaybackRequest(url: try Self.film(), title: "next"))
        #expect(own(model).isEmpty)
        await #expect(throws: CancellationError.self) { try await read.value }
        try #require(await TestRoom.until(20) { model.session.started })
        #expect(own(model).isEmpty)
    }
}

extension Bundle {
    static func fixture(_ name: String, _ text: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-fixture-" + name)
        try? Data(text.utf8).write(to: url)
        return url
    }
}

/// Takes connections on this Mac and says nothing.
final class SlowServer: @unchecked Sendable {
    private let socket: Int32
    let port: UInt16
    private let lock = NSLock()
    private var clients: [Int32] = []

    var isAsked: Bool { lock.withLock { !clients.isEmpty } }

    init() throws {
        socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let fd = socket
        let isBound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && listen(fd, 8) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        guard isBound else { throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0, let self else { return }
                lock.withLock { clients.append(client) }
            }
        }
    }

    func stop() {
        shutdown(socket, SHUT_RDWR)
        close(socket)
        lock.withLock { clients.forEach { close($0) }; clients = [] }
    }
}
