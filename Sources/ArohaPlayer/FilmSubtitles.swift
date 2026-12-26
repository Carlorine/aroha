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
    /// The text of a subtitle track, in seconds of the film. Playback goes on undisturbed. Ends with a `CancellationError`
    /// when another film comes.
    func subtitleCues(_ id: Int) async throws -> [SubtitleCue] {
        guard let request, let track = tracks.first(where: { $0.kind == .subtitle && $0.id == id }) else { throw SubtitleProblem.gone }
        if let own = session.generated.cues(of: track) { return own }
        guard !track.isPictureSubtitle else { throw SubtitleProblem.picture }
        let tracks = tracks, token = session.loadToken
        // mpv takes this off every time stamp.
        let startTime = track.isExternal ? 0 : await property("demuxer-start-time").flatMap(Double.init)
        guard session.loadToken == token else { throw CancellationError() }
        let ticket = UUID()
        let read = Task { try await FilmSubtitles.cues(of: track, in: request, tracks: tracks, startTime: startTime) }
        session.reads[ticket] = read
        defer { session.reads[ticket] = nil }
        let cues = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
        guard session.loadToken == token else { throw CancellationError() }
        guard !cues.isEmpty else { throw SubtitleProblem.empty }
        return cues
    }
}

/// Reads whole subtitles, from their own file, from the media server or out of the film.
enum FilmSubtitles {
    private static let maxBytes = 50 << 20

    static func cues(of track: Track, in request: PlaybackRequest, tracks: [Track], startTime: Double?) async throws -> [SubtitleCue] {
        if track.isExternal {
            guard let file = track.file else { throw SubtitleProblem.gone }
            let isRemote = file.contains("://")
            guard let url = isRemote ? URL(string: file) : URL(fileURLWithPath: file) else { throw SubtitleProblem.unreadable }
            if let cues = SubtitleText.cues(try await load(url, request)) { return cues }
            // One of the rarer formats, which FFmpeg knows.
            return try await extract(url.isFileURL ? "file:" + url.path : file, headers(for: url, request), nil, 0)
        }
        if let url = served(track, in: request, tracks) {
            do {
                if let cues = SubtitleText.cues(try await load(url, request)), !cues.isEmpty { return cues }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Log.info("subtitles", "the server did not hand out the subtitle, reading the film")
            }
        }
        guard let film = FilmAudio.source(of: request), let stream = track.stream else { throw SubtitleProblem.unreadable }
        return try await extract(film, request.headers, stream, startTime)
    }

    /// Where the media server has an embedded track as a file. Servers number streams their own way, so both lists are
    /// matched by their order, and only when they agree.
    static func served(_ track: Track, in request: PlaybackRequest, _ tracks: [Track]) -> URL? {
        let own = tracks.filter { $0.kind == .subtitle && !$0.isExternal }.sorted { $0.id < $1.id }
        let theirs = (request.source?.streams ?? []).filter { $0.kind == .subtitle && !$0.isExternal }.sorted { $0.index < $1.index }
        guard own.count == theirs.count, let place = own.firstIndex(where: { $0.id == track.id }) else { return nil }
        let same = zip(own, theirs).allSatisfy { $0.language == nil || $1.language == nil || $0.language == $1.language }
        return same ? theirs[place].extractURL : nil
    }

    // MARK: Files

    /// The film's headers may hold a password: they go to its own server only.
    private static func headers(for url: URL, _ request: PlaybackRequest) -> [String: String] {
        url.host == request.url.host && url.port == request.url.port && url.scheme == request.url.scheme ? request.headers : [:]
    }

    /// Servers take a subtitle out of a film while we wait, which can last minutes.
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 180
        cfg.timeoutIntervalForResource = 300
        return URLSession(configuration: cfg)
    }()

    private static func load(_ url: URL, _ request: PlaybackRequest) async throws -> Data {
        if url.isFileURL {
            return try await Task.detached(priority: .userInitiated) {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= maxBytes else { throw SubtitleProblem.unreadable }
                return try Data(contentsOf: url)
            }.value
        }
        var get = URLRequest(url: url)
        for (name, value) in headers(for: url, request) { get.setValue(value, forHTTPHeaderField: name) }
        do {
            let (data, response) = try await session.data(for: get)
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

    /// `stream` nil: the first subtitle there is.
    private static func extract(_ address: String, _ headers: [String: String], _ stream: Int?, _ startTime: Double?) async throws -> [SubtitleCue] {
        let stop = Stop()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<[SubtitleCue], any Error>) in
                DispatchQueue.global(qos: .utility).async {
                    done.resume(with: Result { try read(address, headers, stream, startTime, stop) })
                }
            }
        } onCancel: { stop.cancel() }
    }

    /// What FFmpeg asks while it waits for the network.
    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var deadline = DispatchTime.distantFuture

        func cancel() { lock.withLock { cancelled = true } }
        /// The next call into FFmpeg may take this long.
        func allow(_ seconds: Double) { lock.withLock { deadline = .now() + seconds } }
        var isCancelled: Bool { lock.withLock { cancelled } }
        var isDue: Bool { lock.withLock { cancelled || DispatchTime.now() > deadline } }
    }

    private static func read(_ address: String, _ headers: [String: String], _ wanted: Int?, _ startTime: Double?, _ stop: Stop) throws -> [SubtitleCue] {
        var film = avformat_alloc_context()
        film?.pointee.interrupt_callback = AVIOInterruptCB(callback: { stop in
            stop.map { Unmanaged<Stop>.fromOpaque($0).takeUnretainedValue().isDue } == true ? 1 : 0
        }, opaque: Unmanaged.passUnretained(stop).toOpaque())
        var packet = av_packet_alloc()
        defer {
            stop.allow(2)
            av_packet_free(&packet)
            avformat_close_input(&film)
        }
        func failure() -> any Error { stop.isCancelled ? CancellationError() : SubtitleProblem.unreadable }

        var options: OpaquePointer?
        defer { av_dict_free(&options) }
        if address.hasPrefix("http") {
            av_dict_set(&options, "headers", headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined(), 0)
            for (name, value) in [("reconnect", "1"), ("reconnect_on_network_error", "1"), ("reconnect_delay_max", "4")] {
                av_dict_set(&options, name, value, 0)
            }
        }
        stop.allow(40)
        guard avformat_open_input(&film, address, nil, &options) >= 0, let film else { throw failure() }
        // A container that names its streams at once needs no look into the film.
        if film.pointee.nb_streams == 0 || startTime == nil {
            guard avformat_find_stream_info(film, nil) >= 0 else { throw failure() }
        }
        let streams = (0..<Int(film.pointee.nb_streams)).compactMap { film.pointee.streams[$0] }
        guard let chosen = streams.first(where: {
            $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_SUBTITLE && (wanted == nil || Int($0.pointee.index) == wanted)
        }) else { throw SubtitleProblem.gone }
        for other in streams where other.pointee.index != chosen.pointee.index { other.pointee.discard = AVDISCARD_ALL }
        let codec = chosen.pointee.codecpar.pointee.codec_id, base = chosen.pointee.time_base
        guard base.den > 0 else { throw SubtitleProblem.unreadable }
        let unit = Double(base.num) / Double(base.den), none = Int64.min
        let origin = startTime ?? (film.pointee.start_time == none ? 0 : Double(film.pointee.start_time) / Double(AV_TIME_BASE))

        var cues: [SubtitleCue] = []
        var openEnded: [Int] = []
        while true {
            stop.allow(30)
            guard av_read_frame(film, packet) >= 0 else {
                if stop.isDue { throw failure() }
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
