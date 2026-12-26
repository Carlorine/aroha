import Foundation
import Testing
@testable import ArohaCore
@testable import ArohaPlayer

struct SubtitleTextTests {
    private func cues(_ text: String) -> [SubtitleCue] { SubtitleText.cues(Data(text.utf8)) ?? [] }

    @Test func subRip() {
        let found = cues("""
        1\r
        00:00:01,500 --> 00:00:03,000\r
        <i>你好</i>{\\an8}\r
        <font color="#fff">second</font> <3\r
        \r
        2\r
        00:00:04,000 --> 00:00:05,000\r
        no empty line\r
        3\r
        01:00:06.25 --> 01:00:07.000 X1:1\r
        42\r

        """)
        #expect(found == [SubtitleCue(start: 1.5, end: 3, text: "你好\nsecond <3"), SubtitleCue(start: 4, end: 5, text: "no empty line"),
                          SubtitleCue(start: 3606.25, end: 3607, text: "42")])
    }

    @Test func webVTT() {
        let found = cues("""
        WEBVTT

        STYLE
        ::cue { color: red }

        intro
        00:01.000 --> 00:02.500 line:0 align:start
        <v Ann>Tom &amp; Jerry</v> <c.loud>&lt;3</c>

        NOTE nothing

        00:03.000 --> 00:04.000
        <ruby>漢<rt>かん</rt></ruby>字
        """)
        #expect(found == [SubtitleCue(start: 1, end: 2.5, text: "Tom & Jerry <3"), SubtitleCue(start: 3, end: 4, text: "漢字")])
    }

    @Test func assKeepsDialogueAndDropsEffects() {
        let found = cues("""
        [Script Info]
        ScriptType: v4.00+

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:05.00,0:00:07.00,Default,,0,0,0,,{\\an8\\pos(10,20)}Hello, world\\Nagain\\hhere
        Dialogue: 0,0:00:01.00,0:00:02.00,Sign,,0,0,0,,{\\p1}m 0 0 l 10 10{\\p0}
        Dialogue: 0,0:00:01.00,0:00:02.00,Sign,,0,0,0,,{\\p1}m 0 0{\\p0}shop
        Dialogue: 1,0:00:10.00,0:00:10.04,Sign,,0,0,0,,{\\pos(1,1)}moving
        Dialogue: 0,0:00:10.00,0:00:10.04,Sign,,0,0,0,,{\\pos(1,1)}moving
        Dialogue: 1,0:00:10.04,0:00:10.08,Sign,,0,0,0,,{\\pos(2,1)}moving
        Dialogue: 0,0:00:20.00,0:00:20.20,OP,,0,0,0,fx,{\\k20}ko
        Dialogue: 0,0:00:20.20,0:00:20.40,OP,,0,0,0,fx,{\\k20}e
        Comment: 0,0:00:20.00,0:00:23.00,OP,,0,0,0,karaoke,{\\k20}ko{\\k20}e
        Comment: 0,0:00:30.00,0:00:31.00,Default,,0,0,0,,left out
        """)
        #expect(found == [
            SubtitleCue(start: 1, end: 2, text: "shop"), SubtitleCue(start: 5, end: 7, text: "Hello, world\nagain here"),
            SubtitleCue(start: 10, end: 10.08, text: "moving"), SubtitleCue(start: 20, end: 23, text: "koe"),
        ])
    }

    @Test func theSameWordsLaterStayTwoLines() {
        let found = cues("1\n00:00:01,000 --> 00:00:02,000\nNo!\n\n2\n00:00:02,500 --> 00:00:03,000\nNo!\n")
        #expect(found.count == 2)
    }

    @Test(arguments: [CFStringEncodings.GB_18030_2000, .big5, .shiftJIS]) func legacyEncodings(_ encoding: CFStringEncodings) throws {
        let words = encoding == .shiftJIS ? "これは字幕です。ありがとうございました、先生" : encoding == .big5 ? "這是繁體中文的字幕，謝謝大家觀看" : "这是简体中文的字幕，谢谢大家观看"
        let lines = (1...8).map { "\($0)\n00:00:0\($0),000 --> 00:00:0\($0),900\n\(words)\($0)\n" }.joined(separator: "\n")
        let native = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
        let data = try #require(lines.data(using: native))
        let found = try #require(SubtitleText.cues(data))
        #expect(found.count == 8 && found.first?.text == words + "1")
    }

    @Test func utf16WithAndWithoutItsMark() throws {
        let text = "1\n00:00:01,000 --> 00:00:02,000\n字幕\n"
        for (mark, encoding) in [([0xFF, 0xFE], String.Encoding.utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian), ([], .utf16LittleEndian), ([], .utf16BigEndian)] {
            let data = Data(mark.map { UInt8($0) }) + (try #require(text.data(using: encoding)))
            #expect(SubtitleText.cues(data) == [SubtitleCue(start: 1, end: 2, text: "字幕")])
        }
    }

    // MARK: Out of a film

    private func number(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
    private func element(_ id: Int, _ content: Data) -> Data {
        let name = number(id, id > 0xFFFFFF ? 4 : id > 0xFFFF ? 3 : id > 0xFF ? 2 : 1)
        return name + number(content.count | 1 << 56, 8) + content
    }

    /// A Matroska file with an ASS and a picture track. Its clock begins at ten seconds, as recordings do.
    private func matroska() throws -> URL {
        func track(_ id: Int, _ codec: String, _ setup: String) -> Data {
            element(0xAE, element(0xD7, number(id, 1)) + element(0x73C5, number(id, 1)) + element(0x83, number(0x11, 1))
                    + element(0x86, Data(codec.utf8)) + element(0x63A2, Data(setup.utf8)))
        }
        func block(_ id: Int, _ time: Int, _ length: Int, _ text: String) -> Data {
            element(0xA0, element(0xA1, Data([UInt8(0x80 | id)]) + number(time, 2) + Data([0]) + Data(text.utf8)) + element(0x9B, number(length, 2)))
        }
        let header = "[Script Info]\nScriptType: v4.00+\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
        let film = element(0x1A45DFA3, element(0x4282, Data("matroska".utf8)))
            + element(0x18538067, element(0x1549A966, element(0x2AD7B1, number(1_000_000, 4)))
                      + element(0x1654AE6B, track(1, "S_TEXT/ASS", header) + track(2, "S_HDMV/PGS", ""))
                      + element(0x1F43B675, element(0xE7, number(10_000, 2)) + block(1, 0, 1000, "0,0,Default,,0,0,0,,{\\i1}first, line")
                                + block(2, 500, 1000, "xx") + block(1, 2500, 1500, "1,0,Default,,0,0,0,,second")
                                + block(1, 5000, 100, "2,0,Default,,0,0,0,fx,syl")))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-subtitle-test.mkv")
        try film.write(to: url)
        return url
    }

    @Test func embeddedTrackCountsFromTheFilmsOwnStart() async throws {
        var request = PlaybackRequest(url: try matroska(), title: "film")
        request.headers = [:]
        var track = Track(id: 1, kind: .subtitle, title: nil, language: nil, codec: "ass", isExternal: false, isSelected: true, isDefault: true)
        track.stream = 0
        let own = try await FilmSubtitles.cues(of: track, in: request, tracks: [track], startTime: nil)
        #expect(own == [SubtitleCue(start: 0, end: 1, text: "first, line"), SubtitleCue(start: 2.5, end: 4, text: "second")])
        // mpv's own word on where the film begins counts.
        let told = try await FilmSubtitles.cues(of: track, in: request, tracks: [track], startTime: 9)
        #expect(told.map(\.start) == [1, 3.5])
    }

    /// The stream a server makes has its own clock and numbers, the original is read.
    @Test func convertedFilmGoesByTheOriginal() async throws {
        let film = try Data(contentsOf: matroska())
        let web = try await LocalWeb { .file(film, for: $0) }
        defer { web.stop() }
        let url = try #require(URL(string: web.address + "/videos/1/master.m3u8?api_key=k"))
        var source = PlaybackSource(item: MediaItem(ref: ItemRef(serverId: "s", itemId: "1"), kind: .movie, title: "x"), url: url)
        source.isDirectPlay = false
        source.mediaSourceId = "ms"
        source.streams = [MediaStream(index: 7, kind: .subtitle)]
        var request = PlaybackRequest(url: url, title: "x")
        request.source = source
        var track = Track(id: 1, kind: .subtitle, title: nil, language: nil, codec: "ass", isExternal: false, isSelected: true, isDefault: true)
        track.stream = 4
        let cues = try await FilmSubtitles.cues(of: track, in: request, tracks: [track], startTime: 9)
        #expect(cues.map(\.start) == [0, 2.5])
        // Without knowing which one it is there, nothing is read rather than the wrong one.
        source.streams = []
        request.source = source
        let unknown = request, wanted = track
        await #expect(throws: SubtitleProblem.unreadable) { try await FilmSubtitles.cues(of: wanted, in: unknown, tracks: [wanted], startTime: 9) }
    }

    /// FFmpeg frees a film that it can't open, and the gate must not look at it any more.
    @Test func aFilmThatDoesNotOpenIsUnreadable() async throws {
        let start = try Data(contentsOf: matroska()).prefix(45)
        let web = try await LocalWeb { request in
            // One breaks off, the other is no film at all.
            request.target == "/broken" ? .init(headers: ["Content-Length": "1000000"], body: start) : .init(body: Data("no film\n".utf8) + Data(count: 5000))
        }
        defer { web.stop() }
        var track = Track(id: 1, kind: .subtitle, title: nil, language: nil, codec: "ass", isExternal: false, isSelected: true, isDefault: true)
        track.stream = 0
        for path in ["/broken", "/other"] {
            let request = PlaybackRequest(url: try #require(URL(string: web.address + path)), title: "film")
            await #expect(throws: SubtitleProblem.unreadable, "\(path)") {
                try await FilmSubtitles.cues(of: track, in: request, tracks: [track], startTime: 0)
            }
        }
    }

    @Test func readingWaitsForThePlayer() async throws {
        let request = PlaybackRequest(url: try matroska(), title: "film"), gate = ReadGate()
        var track = Track(id: 1, kind: .subtitle, title: nil, language: nil, codec: "ass", isExternal: false, isSelected: true, isDefault: true)
        track.stream = 0
        let wanted = track
        func read() -> Task<TimeInterval, any Error> {
            let begun = Date()
            return Task {
                let cues = try await FilmSubtitles.cues(of: wanted, in: request, tracks: [wanted], startTime: 10, gate: gate)
                #expect(cues.count == 2)
                return Date().timeIntervalSince(begun)
            }
        }
        gate.isHeld = true
        let first = read()
        try await Task.sleep(for: .milliseconds(600))
        gate.isHeld = false
        #expect(try await first.value >= 0.6)

        gate.isHeld = true
        let second = read()
        try await Task.sleep(for: .milliseconds(200))
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
    }

    @Test func timeHeldDoesNotCount() {
        let gate = ReadGate()
        gate.begin(UUID())
        gate.allow(0.3)
        gate.isHeld = true
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.7) { gate.isHeld = false }
        #expect(!gate.interrupts())
        Thread.sleep(forTimeInterval: 0.4)
        #expect(gate.interrupts())
    }

    @Test @MainActor func aPlayerShortOfDataComesFirst() async throws {
        let model = PlayerModel(), gate = ReadGate()
        model.request = PlaybackRequest(url: URL(fileURLWithPath: "/film.mkv"), title: "film")
        #expect(model.giveWay { gate.isHeld = $0 } == nil)
        model.request = PlaybackRequest(url: try #require(URL(string: "http://127.0.0.1:9/film.mkv")), title: "film")
        (model.duration, model.buffered) = (600, 2)
        let watch = try #require(model.giveWay { gate.isHeld = $0 })
        #expect(await TestRoom.until(3) { gate.isHeld })
        model.buffered = 30
        #expect(await TestRoom.until(3) { !gate.isHeld })
        // Everything up to the end is there.
        (model.buffered, model.position) = (2, 598)
        try await Task.sleep(for: .milliseconds(400))
        #expect(!gate.isHeld)
        model.isBuffering = true
        #expect(await TestRoom.until(3) { gate.isHeld })
        watch.cancel()
        #expect(await TestRoom.until(3) { !gate.isHeld })
    }

    @Test func serverHandsOutTheTrackAtTheSamePlace() {
        func stream(_ index: Int, _ language: String, external: Bool = false) -> MediaStream {
            var stream = MediaStream(index: index, kind: .subtitle)
            stream.language = language
            stream.isExternal = external
            stream.extractURL = external ? nil : URL(string: "https://e/\(index)")
            return stream
        }
        var source = PlaybackSource(item: MediaItem(ref: ItemRef(serverId: "s", itemId: "i"), kind: .episode, title: "t"), url: URL(string: "https://e/film")!)
        source.streams = [stream(3, "jpn"), stream(2, "chi"), stream(4, "eng", external: true)]
        var request = PlaybackRequest(url: source.url, title: "t")
        request.source = source
        func track(_ id: Int, _ language: String?, external: Bool = false) -> Track {
            Track(id: id, kind: .subtitle, title: nil, language: language, codec: "ass", isExternal: external, isSelected: false, isDefault: false)
        }
        let tracks = [track(1, "chi"), track(2, "jpn"), track(3, "eng", external: true)]
        #expect(FilmSubtitles.served(tracks[1], in: request, tracks)?.path == "/3")
        #expect(FilmSubtitles.served(tracks[1], in: request, [track(1, "jpn"), tracks[1]]) == nil)
        #expect(FilmSubtitles.served(tracks[0], in: request, [tracks[0]]) == nil)
    }
}
