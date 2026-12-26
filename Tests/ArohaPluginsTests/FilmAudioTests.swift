import Foundation
import Testing
@testable import ArohaCore
@testable import ArohaPlayer

/// Films with a tone at known seconds.
enum ToneFilms {
    static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aroha-tones-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// Sound alone, `loud` in seconds.
    static func wav(_ name: String, seconds: Double, loud: [ClosedRange<Double>]) throws -> URL {
        let rate = Double(WaveFile.rate)
        let samples = (0..<Int(seconds * rate)).map { index -> Int16 in
            let time = Double(index) / rate
            return loud.contains { $0.contains(time) } ? Int16(12000 * sin(2 * .pi * 440 * time)) : 0
        }
        let url = folder.appendingPathComponent(name)
        try WaveFile.data(samples).write(to: url)
        return url
    }

    static let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: FileManager.default.isExecutableFile)

    /// `seconds` of picture; the sound begins at 3 s and has its tone 27 s before the end, at 13 s. `isStreamed`: written
    /// without an index.
    static func film(_ format: String, isStreamed: Bool = false, seconds: Int = 40, more: [String] = []) throws -> URL {
        try make("film-\(isStreamed)-\(seconds).\(format)", [
            "-f", "lavfi", "-i", "testsrc=size=64x64:rate=10:duration=\(seconds)", "-itsoffset", "3", "-f", "lavfi",
            "-i", "aevalsrc='if(between(t,\(seconds - 30),\(seconds - 30)+0.5),0.5*sin(2*PI*1000*t),0)':s=48000:d=\(seconds - 10):c=5.1",
            "-c:v", "mpeg4", "-g", "20", "-c:a", "aac",
        ] + more, isStreamed: isStreamed)
    }

    /// Two sound tracks, the first with its tone at 5 s and the second at 20 s.
    static func twoSounds() throws -> URL {
        let sounds = [5, 20].flatMap { ["-f", "lavfi", "-i", "aevalsrc='if(between(t,\($0),\($0)+0.5),0.5*sin(2*PI*1000*t),0)':s=48000:d=30"] }
        return try make("two.mkv", sounds + ["-map", "0", "-map", "1", "-c:a", "aac"])
    }

    private static func make(_ name: String, _ arguments: [String], isStreamed: Bool = false) throws -> URL {
        let url = folder.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try #require(ffmpeg))
        process.arguments = ["-v", "error", "-y"] + arguments + (isStreamed ? ["-f", "matroska", "pipe:1"] : [url.path])
        process.standardInput = FileHandle.nullDevice
        if isStreamed { process.standardOutput = try FileHandle(forWritingTo: url) }
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return url
    }
}

@Suite struct FilmAudioTests {
    private static func track(_ id: Int, _ title: String? = nil, selected: Bool = false, isDefault: Bool = false, external: Bool = false) -> Track {
        Track(id: id, kind: .audio, title: title, language: nil, codec: nil, isExternal: external, isSelected: selected, isDefault: isDefault)
    }

    private func audio(_ url: URL, headers: [String: String] = [:]) throws -> FilmAudio {
        var request = PlaybackRequest(url: url, title: "x")
        request.headers = headers
        return try FilmAudio(request, tracks: [Self.track(1)], startTime: nil)
    }

    /// Second of the film at which the first loud sample is.
    private func onset(_ stretch: FilmAudio.Stretch) -> Double? {
        stretch.samples.firstIndex { abs(Int($0)) > 3000 }.map { stretch.from + Double($0) / Double(WaveFile.rate) }
    }

    // MARK: Time

    @Test func stretchesFollowEachOther() async throws {
        let film = try audio(ToneFilms.wav("follow.wav", seconds: 60, loud: [5...5.2, 20...20.5, 50...50.5]))
        var from = 0.0, onsets: [Double] = [], stretches: [FilmAudio.Stretch] = []
        while stretches.last?.isLast != true, stretches.count < 10 {
            let next = try await film.read(from: from, length: 15)
            #expect(next.from == from && next.to > from && next.to <= from + 15.01)
            if let onset = onset(next) { onsets.append(onset) }
            from = next.to
            stretches.append(next)
        }
        #expect(abs(from - 60) < 0.05)
        #expect(onsets.count == 3 && zip(onsets, [5, 20, 50]).allSatisfy { abs($0 - $1) < 0.02 }, "\(onsets)")
        // Past the end there is nothing, and that is no error.
        let over = try await film.read(from: 70, length: 10)
        #expect(over.isLast && over.samples.isEmpty)
        // And back.
        #expect(abs((onset(try await film.read(from: 18, length: 10)) ?? 0) - 20) < 0.02)
    }

    @Test(.enabled(if: ToneFilms.ffmpeg != nil), arguments: ["mkv", "mp4", "ts"])
    func lateSoundIsWhereItIsHeard(format: String) async throws {
        for from in [0.0, 12.0, 6.5] {
            let film = try audio(ToneFilms.film(format))
            let stretch = try await film.read(from: from, length: 14)
            #expect(abs((onset(stretch) ?? 0) - 13) < 0.06, "\(format) from \(from): \(onset(stretch) ?? -1)")
        }
    }

    @Test(.enabled(if: ToneFilms.ffmpeg != nil)) func filmWithoutIndex() async throws {
        let film = try audio(ToneFilms.film("mkv", isStreamed: true))
        #expect(abs((onset(try await film.read(from: 12, length: 10)) ?? 0) - 13) < 0.06)
    }

    /// The player takes its own start time off, whatever FFmpeg thinks the start is.
    @Test func thePlayersStartTimeCounts() async throws {
        let request = PlaybackRequest(url: try ToneFilms.wav("start.wav", seconds: 20, loud: [10...10.5]), title: "x")
        let film = try FilmAudio(request, tracks: [Self.track(1)], startTime: 2)
        #expect(abs((onset(try await film.read(from: 0, length: 15)) ?? 0) - 8) < 0.02)
    }

    // MARK: Cutting

    @Test func cutsInThePause() async throws {
        let film = try audio(ToneFilms.wav("cut.wav", seconds: 60, loud: [0...25, 26...60]))
        let first = try await film.read(from: 0, length: 30)
        #expect(first.to > 25.1 && first.to < 25.9, "\(first.to)")
        #expect(!first.isLast && !first.isSilent)
        #expect(first.isQuiet(25.1, first.to) && !first.isQuiet(24, 25.2))
    }

    @Test func silence() async throws {
        let film = try audio(ToneFilms.wav("silence.wav", seconds: 20, loud: []))
        let all = try await film.read(from: 0, length: 60)
        #expect(all.isSilent && all.isLast && abs(all.to - 20) < 0.05)
    }

    // MARK: The network

    @Test func remoteFilm() async throws {
        let data = try Data(contentsOf: ToneFilms.wav("remote.wav", seconds: 40, loud: [20...20.5]))
        let web = try await LocalWeb { .file(data, for: $0) }
        defer { web.stop() }
        let url = try #require(URL(string: web.address + "/videos/1/stream.wav?static=true&PlaySessionId=abc&api_key=k%2B"))
        let film = try audio(url, headers: ["User-Agent": "Aroha-Test", "X-Token": "t"])
        #expect(abs((onset(try await film.read(from: 15, length: 10)) ?? 0) - 20) < 0.02)
        #expect(!web.requests.isEmpty)
        for request in web.requests {
            #expect(request.target == "/videos/1/stream.wav?static=true&api_key=k%2B")
            #expect(request.headers["user-agent"] == "Aroha-Test" && request.headers["x-token"] == "t")
        }
    }

    /// A TS film has no index: the place is found by trying, not by reading everything.
    @Test(.enabled(if: ToneFilms.ffmpeg != nil)) func aPlaceInALongRecordingIsFoundQuickly() async throws {
        let data = try Data(contentsOf: ToneFilms.film("ts", seconds: 240, more: ["-muxrate", "1M"]))
        let web = try await LocalWeb { .file(data, for: $0) }
        defer { web.stop() }
        let film = try audio(try #require(URL(string: web.address + "/a.ts")))
        #expect(abs((onset(try await film.read(from: 205, length: 12)) ?? 0) - 213) < 0.06)
        #expect(web.sent < data.count / 2, "\(web.sent) of \(data.count)")
    }

    @Test func aStalledReadCanBeCancelled() async throws {
        let data = try Data(contentsOf: ToneFilms.wav("stall.wav", seconds: 40, loud: [20...20.5]))
        let web = try await LocalWeb {
            var answer = LocalWeb.Answer.file(data, for: $0)
            answer.stalls = true
            return answer
        }
        defer { web.stop() }
        let film = try audio(try #require(URL(string: web.address + "/a.wav")))
        let reading = Task { try await film.read(from: 0, length: 40) }
        try await Task.sleep(for: .milliseconds(700))
        let start = ContinuousClock.now
        reading.cancel()
        await #expect(throws: CancellationError.self) { try await reading.value }
        #expect(start.duration(to: .now) < .seconds(3))
    }

    @Test func missingFilm() async throws {
        let web = try await LocalWeb { _ in LocalWeb.Answer(status: 404) }
        defer { web.stop() }
        let film = try audio(try #require(URL(string: web.address + "/a.mkv")))
        await #expect(throws: FilmAudio.Problem.unreadable) { try await film.read(from: 0, length: 40) }
    }

    /// While the server converts the film, that stream belongs to the player.
    @Test func convertedFilmIsReadFromTheOriginal() throws {
        let item = MediaItem(ref: ItemRef(serverId: "s", itemId: "1"), kind: .movie, title: "x")
        let url = try #require(URL(string: "https://m.example/emby/videos/1/master.m3u8?DeviceId=d&PlaySessionId=p&api_key=k&VideoCodec=h264"))
        var source = PlaybackSource(item: item, url: url)
        source.isDirectPlay = false
        source.mediaSourceId = "ms"
        var request = PlaybackRequest(url: url, title: "x")
        request.source = source
        #expect(FilmAudio.source(of: request) == "https://m.example/emby/videos/1/stream?static=true&MediaSourceId=ms&DeviceId=d&api_key=k")
    }

    /// The converted stream has a clock of its own and only the sound the server chose.
    @Test(.enabled(if: ToneFilms.ffmpeg != nil), arguments: [("&AudioStreamIndex=2", 20.0, "日语 · jpn"), ("", 5.0, "国语")])
    func convertedFilmGoesByTheServersTracks(query: String, tone: Double, name: String) async throws {
        let data = try Data(contentsOf: ToneFilms.twoSounds())
        let web = try await LocalWeb { .file(data, for: $0) }
        defer { web.stop() }
        let url = try #require(URL(string: web.address + "/videos/1/master.m3u8?api_key=k" + query))
        var source = PlaybackSource(item: MediaItem(ref: ItemRef(serverId: "s", itemId: "1"), kind: .movie, title: "x"), url: url)
        source.isDirectPlay = false
        source.mediaSourceId = "ms"
        var first = MediaStream(index: 1, kind: .audio), second = MediaStream(index: 2, kind: .audio), beside = MediaStream(index: 0, kind: .audio)
        (first.title, first.isDefault, second.title, second.language, beside.isExternal) = ("国语", true, "日语", "jpn", true)
        source.streams = [second, MediaStream(index: 3, kind: .subtitle), first, beside]
        var request = PlaybackRequest(url: url, title: "x")
        request.source = source
        let film = try FilmAudio(request, tracks: [Self.track(1, selected: true)], startTime: 1.4)
        #expect(film.track == name)
        #expect(abs((onset(try await film.read(from: 0, length: 30)) ?? 0) - tone) < 0.06)
    }

    // MARK: Which track

    @Test func dialogueFirst() {
        let track = Self.track
        #expect(FilmAudio.dialogue([track(1, "日语", true, true, false), track(2, "人声", false, false, false)])?.id == 2)
        #expect(FilmAudio.dialogue([track(1, "Dialogue only", false, false, false), track(2, "Japanese", true, true, false)])?.id == 1)
        #expect(FilmAudio.dialogue([track(1, nil, false, true, false), track(2, nil, true, false, false)])?.id == 2)
        #expect(FilmAudio.dialogue([track(1, "Audio Commentary", true, true, false), track(2, "5.1", false, false, false)])?.id == 2)
        #expect(FilmAudio.dialogue([track(1, "解说评论音轨", true, false, false)])?.id == 1)
        #expect(FilmAudio.dialogue([]) == nil)
    }

    /// What was heard on one track must not go on with another.
    @Test func tracksOfTheSameNameAreToldApart() throws {
        let request = PlaybackRequest(url: URL(fileURLWithPath: "/nowhere.mkv"), title: "x")
        func name(_ tracks: Track...) throws -> String { try FilmAudio(request, tracks: tracks, startTime: nil).track }
        #expect(try name(Self.track(1, selected: true), Self.track(2)) == "#1")
        #expect(try name(Self.track(1), Self.track(2, selected: true)) == "#2")
        #expect(try name(Self.track(1, "日语"), Self.track(2, "日语", selected: true)) == "日语 · #2")
        #expect(try name(Self.track(1)) == "")
    }

    @Test func pictureWithoutSound() throws {
        var request = PlaybackRequest(url: URL(fileURLWithPath: "/nowhere.mkv"), title: "x")
        #expect(throws: FilmAudio.Problem.noSound) { try FilmAudio(request, tracks: [], startTime: nil) }
        request.externalSubtitles = [ExternalTrack(kind: .audio, url: URL(fileURLWithPath: "/nowhere.mka"), title: "声音")]
        #expect(try FilmAudio(request, tracks: [], startTime: nil).track == "声音")
    }
}
