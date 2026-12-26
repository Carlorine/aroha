import Foundation
import Libavcodec
import Libavformat
import Libavutil
import ArohaCore

public extension Track {
    /// Drawn as pictures (Blu-ray, DVD, television): there is no text to read.
    var isPictureSubtitle: Bool {
        kind == .subtitle && ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "dvb_teletext", "xsub", "arib_caption"].contains(codec ?? "")
    }
}

public enum SubtitleProblem: LocalizedError, Equatable {
    case picture, unreadable, empty, gone

    public var errorDescription: String? {
        switch self {
        case .picture: "不支持图片字幕"
        case .unreadable: "读不到这条字幕"
        case .empty: "这条字幕里没有文字"
        case .gone: "找不到这条字幕"
        }
    }
}

public extension PlayerModel {
    /// The text of a subtitle track, in seconds of the film. Playback goes on undisturbed: it comes first where both need
    /// the network. Ends with a `CancellationError` when another film comes.
    func subtitleCues(_ id: Int) async throws -> [SubtitleCue] {
        guard let request, let track = tracks.first(where: { $0.kind == .subtitle && $0.id == id }) else { throw SubtitleProblem.gone }
        if let own = session.generated.cues(of: track) { return own }
        guard !track.isPictureSubtitle else { throw SubtitleProblem.picture }
        let tracks = tracks, token = session.loadToken
        // mpv takes this off every time stamp.
        let startTime = track.isExternal ? 0 : await property("demuxer-start-time").flatMap(Double.init)
        guard session.loadToken == token else { throw CancellationError() }
        let ticket = UUID(), gate = ReadGate()
        let watch = giveWay { gate.isHeld = $0 }
        let read = Task { try await FilmSubtitles.cues(of: track, in: request, tracks: tracks, startTime: startTime, gate: gate) }
        session.reads[ticket] = read
        defer {
            session.reads[ticket] = nil
            watch?.cancel()
        }
        let cues = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
        guard session.loadToken == token else { throw CancellationError() }
        guard !cues.isEmpty else { throw SubtitleProblem.empty }
        return cues
    }
}

/// Reads whole subtitles, from their own file, from the media server or out of the film.
enum FilmSubtitles {
    private static let maxBytes = 50 << 20
    /// Which stream of a file: by FFmpeg's number, or by its place among the subtitles, from 0.
    private enum Place { case stream(Int), subtitle(Int) }

    static func cues(of track: Track, in request: PlaybackRequest, tracks: [Track], startTime: Double?,
                     gate: ReadGate = ReadGate()) async throws -> [SubtitleCue] {
        let access = FilmAccess(request)
        if track.isExternal {
            guard let file = track.file else { throw SubtitleProblem.gone }
            let isRemote = file.contains("://")
            guard let url = isRemote ? URL(string: file) : URL(fileURLWithPath: file) else { throw SubtitleProblem.unreadable }
            if let cues = SubtitleText.cues(try await load(url, access)) { return cues }
            // One of the rarer formats, which FFmpeg knows.
            return try await extract(url.isFileURL ? "file:" + url.path : access.address(file), access.headers, .subtitle(0), 0, gate)
        }
        if let url = served(track, in: request, tracks) {
            do {
                if let cues = SubtitleText.cues(try await load(url, access)), !cues.isEmpty { return cues }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Log.info("subtitles", "the server did not hand out the subtitle, reading the film")
            }
        }
        // The stream a server makes has its own clock and numbers, and the original is read.
        let isConverted = FilmAudio.isConverted(request)
        guard let film = FilmAudio.source(of: request),
              let place = isConverted ? original(track, in: request, tracks).map({ Place.subtitle($0.place) }) : track.stream.map(Place.stream)
        else { throw SubtitleProblem.unreadable }
        return try await extract(access.address(film), access.headers, place, isConverted ? nil : startTime, gate)
    }

    /// Where the media server has an embedded track as a file.
    static func served(_ track: Track, in request: PlaybackRequest, _ tracks: [Track]) -> URL? {
        original(track, in: request, tracks)?.stream.extractURL
    }

    /// An embedded track as the media server lists it. Servers number streams their own way, so both lists are matched by
    /// their order, and only when they agree.
    private static func original(_ track: Track, in request: PlaybackRequest, _ tracks: [Track]) -> (place: Int, stream: MediaStream)? {
        let own = tracks.filter { $0.kind == .subtitle && !$0.isExternal }.sorted { $0.id < $1.id }
        let theirs = (request.source?.streams ?? []).filter { $0.kind == .subtitle && !$0.isExternal }.sorted { $0.index < $1.index }
        guard own.count == theirs.count, let place = own.firstIndex(where: { $0.id == track.id }) else { return nil }
        let same = zip(own, theirs).allSatisfy { $0.language == nil || $1.language == nil || $0.language == $1.language }
        return same ? (place, theirs[place]) : nil
    }

    // MARK: Files

    /// Servers take a subtitle out of a film while we wait, which can last minutes.
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 180
        cfg.timeoutIntervalForResource = 300
        return URLSession(configuration: cfg)
    }()

    private static func load(_ url: URL, _ access: FilmAccess) async throws -> Data {
        if url.isFileURL {
            return try await Task.detached(priority: .userInitiated) {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= maxBytes else { throw SubtitleProblem.unreadable }
                return try Data(contentsOf: url)
            }.value
        }
        var get = URLRequest(url: url)
        for (name, value) in access.headers { get.setValue(value, forHTTPHeaderField: name) }
        do {
            let (data, response) = try await session.data(for: get, delegate: FilmSignIn(access))
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= maxBytes else { throw SubtitleProblem.unreadable }
            return data
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is URLError {
            // Its words can name the address, and that holds a key.
            throw SubtitleProblem.unreadable
        }
    }

    // MARK: FFmpeg

    private static func extract(_ address: String, _ headers: [String: String], _ place: Place, _ startTime: Double?,
                                _ gate: ReadGate) async throws -> [SubtitleCue] {
        let ticket = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<[SubtitleCue], any Error>) in
                DispatchQueue.global(qos: .utility).async {
                    gate.begin(ticket)
                    defer { gate.end(ticket) }
                    done.resume(with: Result { try read(address, headers, place, startTime, gate) })
                }
            }
        } onCancel: { gate.cancel(ticket) }
    }

    private static func read(_ address: String, _ headers: [String: String], _ place: Place, _ startTime: Double?, _ gate: ReadGate) throws -> [SubtitleCue] {
        var film = avformat_alloc_context()
        film?.pointee.interrupt_callback = gate.interruption
        var packet = av_packet_alloc()
        defer {
            gate.film = nil
            gate.allow(2)
            av_packet_free(&packet)
            avformat_close_input(&film)
        }
        func failure() -> any Error { gate.isCancelled ? CancellationError() : SubtitleProblem.unreadable }

        var options: OpaquePointer?
        defer { av_dict_free(&options) }
        if address.hasPrefix("http") {
            av_dict_set(&options, "headers", headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined(), 0)
            for (name, value) in [("reconnect", "1"), ("reconnect_on_network_error", "1"), ("reconnect_delay_max", "4")] {
                av_dict_set(&options, name, value, 0)
            }
        }
        gate.allow(40)
        guard avformat_open_input(&film, address, nil, &options) >= 0, let film else { throw failure() }
        gate.film = film
        // A container that names its streams at once needs no look into the film.
        if film.pointee.nb_streams == 0 || startTime == nil {
            guard avformat_find_stream_info(film, nil) >= 0 else { throw failure() }
        }
        let streams = (0..<Int(film.pointee.nb_streams)).compactMap { film.pointee.streams[$0] }
        let subtitles = streams.filter { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_SUBTITLE }
        let found = switch place {
        case .stream(let index): subtitles.first { Int($0.pointee.index) == index }
        case .subtitle(let number): subtitles.dropFirst(number).first
        }
        guard let chosen = found else { throw SubtitleProblem.gone }
        for other in streams where other.pointee.index != chosen.pointee.index { other.pointee.discard = AVDISCARD_ALL }
        let codec = chosen.pointee.codecpar.pointee.codec_id, base = chosen.pointee.time_base
        guard base.den > 0 else { throw SubtitleProblem.unreadable }
        let unit = Double(base.num) / Double(base.den), none = Int64.min
        let origin = startTime ?? (film.pointee.start_time == none ? 0 : Double(film.pointee.start_time) / Double(AV_TIME_BASE))

        var cues: [SubtitleCue] = []
        var openEnded: [Int] = []
        while true {
            gate.allow(30)
            guard av_read_frame(film, packet) >= 0 else {
                // Half a subtitle is none: the connection broke, or it was stopped.
                if gate.mustStop || film.pointee.pb.map({ $0.pointee.error < 0 }) == true { throw failure() }
                break
            }
            defer { av_packet_unref(packet) }
            guard let packet, packet.pointee.stream_index == chosen.pointee.index, packet.pointee.pts != none,
                  let bytes = packet.pointee.data, packet.pointee.size > 0 else { continue }
            var data = Data(bytes: bytes, count: Int(packet.pointee.size))
            let text: String?
            switch codec {
            case AV_CODEC_ID_ASS, AV_CODEC_ID_SSA: text = SubtitleText.assPacket(String(decoding: data, as: UTF8.self))
            case AV_CODEC_ID_WEBVTT: text = SubtitleText.vtt(String(decoding: data, as: UTF8.self))
            case AV_CODEC_ID_MOV_TEXT:
                // Two bytes of length, then the text, then its looks.
                guard data.count > 2 else { continue }
                let count = Int(data[0]) << 8 | Int(data[1])
                data = data.dropFirst(2).prefix(count)
                text = SubtitleText.srt(String(decoding: data, as: UTF8.self))
            default: text = SubtitleText.srt(String(decoding: data, as: UTF8.self))
            }
            guard let text, !text.isEmpty else { continue }
            let start = Double(packet.pointee.pts) * unit - origin
            if packet.pointee.duration <= 0 { openEnded.append(cues.count) }
            cues.append(SubtitleCue(start: max(start, 0), end: start + Double(packet.pointee.duration) * unit, text: text))
        }
        // Without a length a line stays until the next one, but not for ever.
        for index in openEnded {
            let next = index + 1 < cues.count ? cues[index + 1].start : .infinity
            cues[index].end = min(next, cues[index].start + 5)
        }
        return SubtitleText.tidy(cues)
    }
}
