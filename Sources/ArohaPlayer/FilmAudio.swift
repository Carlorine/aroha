import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Libswresample
import ArohaCore

/// The dialogue of the film that plays, a stretch at a time, as sound for speech recognition: 16 kHz, mono, 16 bit.
///
/// It has its own connection and decoder, so playback never notices. Nothing is read ahead of what is asked for, and
/// `isHeld` stops it while the player needs the network for itself. All seconds are mpv's `time-pos`.
public final class FilmAudio: @unchecked Sendable {
    public enum Problem: LocalizedError, Equatable {
        case noSound, live, unreadable, stalled

        public var errorDescription: String? {
            switch self {
            case .noSound: "这部影片没有声音"
            case .live: "直播没法识别"
            case .unreadable: "读不到这部影片的声音"
            case .stalled: "读取影片太久没有反应，请检查网络"
            }
        }
    }

    public struct Stretch: Sendable {
        public let from: Double
        public let to: Double
        /// The sound ends here.
        public let isLast: Bool
        public let samples: [Int16]
        /// Loudness of every `Loudness.hop` samples.
        private let levels: [Float]

        init(from: Double, isLast: Bool, samples: [Int16]) {
            self.from = from; self.isLast = isLast; self.samples = samples
            to = from + Double(samples.count) / Double(WaveFile.rate)
            levels = Loudness.levels(samples[...])
        }

        /// Nothing in it that could be speech.
        public var isSilent: Bool { Loudness.peak(levels[...]) < Loudness.silence }

        /// Is it quiet between these seconds of the film?
        public func isQuiet(_ start: Double, _ end: Double) -> Bool {
            let perSecond = Double(WaveFile.rate) / Double(Loudness.hop)
            let first = min(max(Int((start - from) * perSecond), 0), levels.count)
            let last = min(max(Int(((end - from) * perSecond).rounded(.up)), first), levels.count)
            return Loudness.peak(levels[first..<last]) < Loudness.quiet
        }
    }

    /// Which track it reads: its title and language, and its number where another has the same. Empty when a film's only
    /// track has neither.
    public let track: String

    private let address: String
    private let headers: [String: String]
    private let number: Int
    private let startTime: Double?
    private let gate = ReadGate()
    private let queue = DispatchQueue(label: "aroha.film-audio", qos: .utility)
    /// Both only on `queue`.
    private var reader: Reader?
    private var uses = 0

    /// Opens nothing yet. `startTime`: mpv's `demuxer-start-time`, which it takes off every time stamp.
    public init(_ request: PlaybackRequest, tracks: [Track], startTime: Double?) throws {
        let access = FilmAccess(request)
        let own = Self.sounds(of: request, tracks)
        if let track = Self.dialogue(own) {
            guard let source = Self.source(of: request) else { throw Problem.live }
            number = own.firstIndex(of: track) ?? 0
            (address, headers) = (access.address(source), access.headers)
            self.startTime = Self.isConverted(request) ? nil : startTime
            let names = own.map { [$0.title, $0.language].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ") }
            let name = names[number]
            self.track = names.count { $0 == name } == 1 ? name : (name.isEmpty ? "" : name + " · ") + "#\(number + 1)"
        } else if let file = request.externalSubtitles.first(where: { $0.kind == .audio }) {
            // A picture without sound, and the sound in a file of its own.
            number = 0
            (address, headers) = (access.address(Self.address(file.url)), access.headers)
            self.startTime = nil
            track = file.title
        } else {
            throw Problem.noSound
        }
    }

    deinit { queue.async { [reader] in withExtendedLifetime(reader) {} } }

    /// Both read the same track of the same file.
    public func isSame(as other: FilmAudio) -> Bool { address == other.address && number == other.number }

    // MARK: Which track, which address

    /// The server makes a new stream out of the film, with a clock and tracks of its own.
    static func isConverted(_ request: PlaybackRequest) -> Bool { request.source?.isDirectPlay == false }

    /// The sound tracks of the file that is read, in its order: the player's, or while the server converts the film the
    /// ones the server lists, of which its address names the one that is heard.
    private static func sounds(of request: PlaybackRequest, _ tracks: [Track]) -> [Track] {
        let theirs = isConverted(request) ? (request.source?.streams ?? []).filter { $0.kind == .audio && !$0.isExternal } : []
        guard !theirs.isEmpty else { return tracks.filter { $0.kind == .audio && !$0.isExternal }.sorted { $0.id < $1.id } }
        let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems
        let heard = query?.first { $0.name.lowercased() == "audiostreamindex" }?.value.flatMap { Int($0) }
        return theirs.sorted { $0.index < $1.index }.map {
            Track(id: $0.index, kind: .audio, title: $0.title, language: $0.language, codec: $0.codec, isExternal: false,
                  isSelected: $0.index == heard, isDefault: $0.isDefault)
        }
    }

    /// The track with the voices alone, else the one that is heard, else the default. A commentary only when there is
    /// nothing else.
    static func dialogue(_ tracks: [Track]) -> Track? {
        let commentary = /(?i)comment|解说|解説|评论|評論|コメンタリー|导评|旁述|audio description|descriptive/
        let voices = /(?i)\bdialog|\bvocals?\b|\bspeech\b|人声|人聲|台词|台詞|对白|對白|セリフ/
        let films = tracks.filter { !($0.title ?? "").contains(commentary) }
        let usable = films.isEmpty ? tracks : films
        let spoken = usable.filter { ($0.title ?? "").contains(voices) }
        let best = spoken.isEmpty ? usable : spoken
        return best.first(where: \.isSelected) ?? best.first(where: \.isDefault) ?? best.first
    }

    /// The film without the number of this playback: a second reader is no second viewer. While the server converts the
    /// film, its stream belongs to the player alone, so the original file is read instead.
    static func source(of request: PlaybackRequest) -> String? {
        let url = request.url
        guard !url.isFileURL, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return address(url) }
        if isConverted(request) {
            guard let film = parts.path.firstMatch(of: /^.*\/(?i:videos)\/[^\/]+(?=\/)/), let id = request.source?.mediaSourceId else { return nil }
            parts.path = String(film.output) + "/stream"
            let kept = (parts.queryItems ?? []).filter { ["api_key", "apikey", "deviceid"].contains($0.name.lowercased()) }
            parts.queryItems = [URLQueryItem(name: "static", value: "true"), URLQueryItem(name: "MediaSourceId", value: id)] + kept
        } else if let query = parts.percentEncodedQuery {
            // The rest stays as it is written: signed addresses break when they are written anew.
            let kept = query.split(separator: "&").filter { !$0.lowercased().hasPrefix("playsessionid=") }
            parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        }
        return parts.string
    }

    private static func address(_ url: URL) -> String { url.isFileURL ? "file:" + url.path : url.absoluteString }

    // MARK: Reading

    /// Set while the player is short of data.
    public var isHeld: Bool {
        get { gate.isHeld }
        set { gate.isHeld = newValue }
    }

    /// At most `length` seconds from `from` on. Ends where it is quietest in its last part, unless the film ends first.
    /// One at a time; the next one goes on without looking for the place again.
    public func read(from: Double, length: Double) async throws -> Stretch {
        let ticket = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Stretch, any Error>) in
                queue.async { [self] in done.resume(with: Result { try stretch(from: from, length: length, ticket) }) }
            }
        } onCancel: { gate.cancel(ticket) }
    }

    /// Lets go of the film. A later `read` opens it again.
    public func close() { queue.async { [self] in reader = nil } }

    private func stretch(from: Double, length: Double, _ ticket: UUID) throws -> Stretch {
        gate.begin(ticket)
        defer { gate.end(ticket) }
        uses += 1
        do {
            let reader = try self.reader ?? Reader(address, headers, number, startTime, gate)
            self.reader = reader
            try reader.go(to: from)
            try reader.fill(until: from + length)
            var count = min(reader.samples.count, Int(length * Double(WaveFile.rate)))
            let isLast = reader.isAtEnd && count == reader.samples.count
            if !isLast { count = Loudness.quietest(reader.samples[..<count], last: min(30, length / 3)) }
            let use = uses
            // Not a minute longer than it is needed: the server keeps the connection open for it.
            queue.asyncAfter(deadline: .now() + 60) { [weak self] in if let self, uses == use { self.reader = nil } }
            return Stretch(from: from, isLast: isLast, samples: Array(reader.samples[..<count]))
        } catch {
            // Whatever state it is in after half a read.
            reader = nil
            if gate.isCancelled(ticket) { throw CancellationError() }
            throw error
        }
    }
}

// MARK: - Loudness

enum Loudness {
    /// 20 ms.
    static let hop = WaveFile.rate / 50
    /// −55 dB and −45 dB of full scale.
    static let silence: Float = 58, quiet: Float = 184

    static func levels(_ samples: ArraySlice<Int16>) -> [Float] {
        stride(from: samples.startIndex, to: samples.endIndex, by: hop).map { start in
            let part = samples[start..<min(start + hop, samples.endIndex)]
            return (part.reduce(Float(0)) { $0 + Float($1) * Float($1) } / Float(part.count)).squareRoot()
        }
    }

    /// Of the loudest tenth of a second: a single click is no voice.
    static func peak(_ levels: ArraySlice<Float>) -> Float {
        guard levels.count > 5 else { return levels.reduce(0, +) / Float(max(levels.count, 1)) }
        return (levels.startIndex...(levels.endIndex - 5)).reduce(0) { max($0, levels[$1..<($1 + 5)].reduce(0, +) / 5) }
    }

    /// How many samples to keep so that the cut is in the quietest 0.3 s of the last seconds, the latest of equals.
    static func quietest(_ samples: ArraySlice<Int16>, last seconds: Double) -> Int {
        let width = 15, area = samples.suffix(Int(seconds * Double(WaveFile.rate)))
        let levels = levels(area)
        guard levels.count > width else { return samples.count }
        var best = 0, least = Float.infinity
        for start in 0...(levels.count - width) {
            let sum = levels[start..<(start + width)].reduce(0, +)
            if sum <= least { (best, least) = (start, sum) }
        }
        return samples.count - area.count + min((best + width / 2) * hop, area.count)
    }
}

// MARK: - FFmpeg

private let noTimestamp = Int64.min
private let endOfFile: Int32 = -0x20464F45 // AVERROR_EOF

/// One open film. Only used on the queue of its `FilmAudio`.
private final class Reader: @unchecked Sendable {
    /// From `start` on, without holes.
    private(set) var samples: [Int16] = []
    private(set) var isAtEnd = false
    private var start = 0.0

    private let gate: ReadGate
    private var film: UnsafeMutablePointer<AVFormatContext>?
    private var decoder: UnsafeMutablePointer<AVCodecContext>?
    private var resampler: OpaquePointer?
    private var layout = AVChannelLayout()
    private var format: (rate: Int32, kind: Int32) = (0, 0)
    private var packet = av_packet_alloc()
    private var frame = av_frame_alloc()
    private var stream: Int32 = 0
    /// The stream to look for a place in: the index is usually that of the picture.
    private var guide: Int32 = 0
    private var origin = 0.0
    private var isFresh = true
    /// Samples of the resampler still to be thrown away.
    private var surplus = 0

    init(_ address: String, _ headers: [String: String], _ number: Int, _ startTime: Double?, _ gate: ReadGate) throws {
        self.gate = gate
        film = avformat_alloc_context()
        film?.pointee.interrupt_callback = gate.interruption

        var options: OpaquePointer?
        defer { av_dict_free(&options) }
        if address.hasPrefix("http") {
            // The same as the player sends.
            let lines = headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
            av_dict_set(&options, "headers", lines, 0)
            // The connection waits while the last stretch is being recognised, and servers hang up on it.
            for (name, value) in [("reconnect", "1"), ("reconnect_on_network_error", "1"), ("reconnect_delay_max", "4")] {
                av_dict_set(&options, name, value, 0)
            }
        }
        gate.allow(40)
        guard avformat_open_input(&film, address, nil, &options) >= 0 else { throw problem }
        guard avformat_find_stream_info(film, nil) >= 0, let film else { throw problem }

        let streams = (0..<Int(film.pointee.nb_streams)).compactMap { film.pointee.streams[$0] }
        let audio = streams.filter { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO }
        guard !audio.isEmpty else { throw FilmAudio.Problem.noSound }
        let chosen = audio[min(number, audio.count - 1)]
        stream = chosen.pointee.index
        guide = streams.first {
            $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_VIDEO && $0.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0
        }?.pointee.index ?? stream
        for other in streams where other.pointee.index != stream { other.pointee.discard = AVDISCARD_ALL }
        origin = startTime ?? (film.pointee.start_time == noTimestamp ? 0 : Double(film.pointee.start_time) / Double(AV_TIME_BASE))

        guard let codec = avcodec_find_decoder(chosen.pointee.codecpar.pointee.codec_id) else { throw FilmAudio.Problem.unreadable }
        decoder = avcodec_alloc_context3(codec)
        guard avcodec_parameters_to_context(decoder, chosen.pointee.codecpar) >= 0 else { throw FilmAudio.Problem.unreadable }
        decoder?.pointee.pkt_timebase = chosen.pointee.time_base
        guard avcodec_open2(decoder, codec, nil) >= 0 else { throw FilmAudio.Problem.unreadable }
    }

    deinit {
        // Nothing of it may wait for a server any more.
        gate.allow(2)
        swr_free(&resampler)
        av_channel_layout_uninit(&layout)
        av_frame_free(&frame)
        av_packet_free(&packet)
        avcodec_free_context(&decoder)
        avformat_close_input(&film)
    }

    private var problem: FilmAudio.Problem { gate.mustStop ? .stalled : .unreadable }
    private var end: Double { start + Double(samples.count) / Double(WaveFile.rate) }

    // MARK: Place

    /// Afterwards the samples begin at `place`.
    func go(to place: Double) throws {
        if !isFresh, place >= start, place <= end + 5 {
            try fill(until: place)
            samples.removeFirst(min(max(Int(((place - start) * Double(WaveFile.rate)).rounded()), 0), samples.count))
            start = place
            return
        }
        samples = []
        start = place
        surplus = 0
        swr_free(&resampler)
        if isFresh, place < 2 { isFresh = false; return }
        isFresh = false
        isAtEnd = false
        avcodec_flush_buffers(decoder)
        // Decoders need a moment to get going.
        let target = place + origin - 1
        gate.allow(40)
        for index in guide == stream ? [stream] : [guide, stream] {
            // Without an index the place is found by reading this very stream, and one that is left out can't be read.
            let looked = film?.pointee.streams[Int(index)]
            looked?.pointee.discard = AVDISCARD_DEFAULT
            defer { if index != stream { looked?.pointee.discard = AVDISCARD_ALL } }
            let time = timestamp(target, index)
            if avformat_seek_file(film, index, .min, time, time, 0) >= 0 { return }
            if gate.mustStop { throw problem }
        }
        // No index: from the beginning, what comes before is thrown away.
        guard av_seek_frame(film, stream, timestamp(origin, stream), AVSEEK_FLAG_BACKWARD) >= 0
                || avformat_seek_file(film, -1, .min, 0, .max, AVSEEK_FLAG_BYTE) >= 0 else { throw problem }
    }

    private func timestamp(_ seconds: Double, _ index: Int32) -> Int64 {
        guard let base = film?.pointee.streams[Int(index)]?.pointee.time_base, base.num > 0 else { return 0 }
        return Int64(seconds * Double(base.den) / Double(base.num))
    }

    private func seconds(_ timestamp: Int64) -> Double? {
        guard timestamp != noTimestamp, let base = film?.pointee.streams[Int(stream)]?.pointee.time_base else { return nil }
        return Double(timestamp) * Double(base.num) / Double(base.den) - origin
    }

    // MARK: Decoding

    func fill(until target: Double) throws {
        var failures = 0
        while !isAtEnd, end < target {
            gate.waitWhileHeld()
            if gate.isCancelled { throw CancellationError() }
            gate.allow(30)
            let status = av_read_frame(film, packet)
            guard status >= 0 else {
                if gate.mustStop { throw problem }
                if status == endOfFile {
                    decode(nil)
                    drain()
                    isAtEnd = true
                } else {
                    failures += 1
                    if failures > 20 { throw FilmAudio.Problem.unreadable }
                }
                continue
            }
            defer { av_packet_unref(packet) }
            guard let packet, packet.pointee.stream_index == stream else { continue }
            if samples.isEmpty, let time = seconds(packet.pointee.pts), time < start - 2 { continue }
            decode(packet)
        }
    }

    /// nil: whatever the decoder still holds. A damaged packet is a hole, and holes are filled with silence.
    private func decode(_ packet: UnsafeMutablePointer<AVPacket>?) {
        guard avcodec_send_packet(decoder, packet) >= 0, let frame else { return }
        while avcodec_receive_frame(decoder, frame) >= 0 {
            take(frame)
            av_frame_unref(frame)
        }
    }

    private func take(_ frame: UnsafeMutablePointer<AVFrame>) {
        let count = frame.pointee.nb_samples, rate = frame.pointee.sample_rate
        guard count > 0, rate > 0 else { return }
        let held = resampler.map { Double(swr_get_delay($0, Int64(WaveFile.rate))) / Double(WaveFile.rate) } ?? 0
        let expected = end + held - Double(surplus) / Double(WaveFile.rate)
        let time = seconds(frame.pointee.best_effort_timestamp) ?? expected
        if samples.isEmpty, resampler == nil, time + Double(count) / Double(rate) <= start { return }
        let gap = time - expected
        // More than half an hour is no silence but a clock that started anew.
        if gap > 0.04, gap < 1800 {
            drain()
            samples.append(contentsOf: repeatElement(0, count: Int((gap * Double(WaveFile.rate)).rounded())))
        } else if gap < -0.04, gap > -5 {
            surplus += Int((-gap * Double(WaveFile.rate)).rounded())
        }
        guard prepare(frame) else { return }
        frame.pointee.extended_data.withMemoryRebound(to: UnsafePointer<UInt8>?.self, capacity: Int(frame.pointee.ch_layout.nb_channels)) {
            convert($0, count)
        }
    }

    /// The format can change in the middle of a film, at an advertisement for example.
    private func prepare(_ frame: UnsafeMutablePointer<AVFrame>) -> Bool {
        let new = (rate: frame.pointee.sample_rate, kind: frame.pointee.format)
        if resampler != nil, new == format, av_channel_layout_compare(&layout, &frame.pointee.ch_layout) == 0 { return true }
        drain()
        format = new
        av_channel_layout_uninit(&layout)
        av_channel_layout_copy(&layout, &frame.pointee.ch_layout)
        var from = AVChannelLayout(), mono = AVChannelLayout()
        defer { av_channel_layout_uninit(&from); av_channel_layout_uninit(&mono) }
        if layout.order == AV_CHANNEL_ORDER_UNSPEC { av_channel_layout_default(&from, layout.nb_channels) } else { av_channel_layout_copy(&from, &layout) }
        av_channel_layout_default(&mono, 1)
        guard swr_alloc_set_opts2(&resampler, &mono, AV_SAMPLE_FMT_S16, Int32(WaveFile.rate), &from, AVSampleFormat(rawValue: new.kind), new.rate,
                                  0, nil) >= 0, swr_init(resampler) >= 0 else {
            swr_free(&resampler)
            return false
        }
        return true
    }

    /// Takes what the resampler still holds and closes it.
    private func drain() {
        guard resampler != nil else { return }
        convert(nil, 0)
        swr_free(&resampler)
    }

    private func convert(_ input: UnsafePointer<UnsafePointer<UInt8>?>?, _ count: Int32) {
        let room = swr_get_out_samples(resampler, count)
        guard room > 0 else { return }
        var made: Int32 = 0
        let new = [Int16](unsafeUninitializedCapacity: Int(room)) { buffer, filled in
            buffer.withMemoryRebound(to: UInt8.self) { bytes in
                var target = bytes.baseAddress
                made = swr_convert(resampler, &target, room, input, count)
            }
            filled = Int(max(made, 0))
        }
        let skipped = min(surplus, new.count)
        surplus -= skipped
        samples.append(contentsOf: new[skipped...])
    }
}
