// Run via bash Tools/test-ffmpeg-804.sh.
// Exercises libmpv playback (HW + SW), FilmAudio, FilmSubtitles, ReadGate,
// software screenshots (PNG/JPEG), A/V filters, and HTTP range-request streaming.
import AppKit
import ArohaCore
import Foundation
import ImageIO

@main @MainActor
enum FFmpeg804Regression {
    struct Failure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    static func wait(_ label: String, timeout: Duration = .seconds(8), until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { throw Failure(message: "timeout waiting for \(label)") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    static func main() async {
        _ = NSApplication.shared
        guard ArohaPaths.logs.path.contains("aroha-ffmpeg804-test.") else {
            print("FAIL refusing to run without isolated CFFIXED_USER_HOME")
            exit(2)
        }
        guard CommandLine.arguments.count >= 3 else {
            print("usage: check <media-dir> <http-base-url>")
            exit(2)
        }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let httpBase = CommandLine.arguments[2]
        let shotDir = dir.appendingPathComponent("shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: shotDir, withIntermediateDirectories: true)

        var passed = 0
        func ok(_ label: String) {
            passed += 1
            print("PASS \(label)")
            fflush(stdout)
        }

        do {
            try await runVideoCodecs(dir: dir, ok: ok)
            try await runAudioCodecs(dir: dir, ok: ok)
            try await runSubtitles(dir: dir, ok: ok)
            try await runScreenshots(dir: dir, shotDir: shotDir, ok: ok)
            try await runFilters(dir: dir, ok: ok)
            try await runHTTPAndReadGate(dir: dir, httpBase: httpBase, ok: ok)
            try verifyLogs()
            print("ALL PASSED (\(passed) checks)")
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    // MARK: - Helpers

    static func makePlayer(hwdec: String = "no", extraOptions: [String: String] = [:]) -> PlayerModel {
        var opts: [String: String] = [
            "vo": "null",
            "ao": "null",
            "hwdec": hwdec,
            "hwdec-software-fallback": "yes",
        ]
        for (k, v) in extraOptions { opts[k] = v }
        PlayerModel.engineOptionOverrides = opts
        PlayerModel.isRehearsal = true
        return PlayerModel()
    }

    static func stopPlayer(_ player: PlayerModel) async {
        player.stop()
        try? await Task.sleep(for: .milliseconds(120))
    }

    static func playAndSeek(
        url: URL,
        title: String,
        hwdec: String,
        seekTo: Double? = nil,
        headers: [String: String] = [:],
        expectCodecContains: String? = nil,
        expectHwdecPrefix: String? = nil,
        extraOptions: [String: String] = [:]
    ) async throws -> (codec: String, hwdec: String, tracks: [Track]) {
        let player = makePlayer(hwdec: hwdec, extraOptions: extraOptions)
        var req = PlaybackRequest(url: url, title: title)
        req.headers = headers
        player.load(req)
        try await wait("\(title) playing") {
            if case .failed(let msg) = player.phase { _ = msg; return true }
            return player.phase == .playing && !player.isPaused
        }
        if case .failed(let msg) = player.phase {
            await stopPlayer(player)
            throw Failure(message: "\(title) failed: \(msg)")
        }
        if let seekTo {
            player.seek(to: seekTo)
            try await wait("\(title) seek to \(seekTo)") {
                player.position >= seekTo - 0.35 && player.position <= seekTo + 1.5
            }
        } else {
            try await wait("\(title) advance") { player.position >= 0.35 || player.phase == .ended }
        }
        let videoFormat = await player.property("video-format") ?? ""
        let codec = await player.property("video-codec") ?? player.video.codec ?? ""
        let currentHwdec = await player.property("hwdec-current") ?? player.video.hwdec ?? ""
        let tracks = player.tracks
        await stopPlayer(player)

        if let expectCodecContains,
           !videoFormat.lowercased().contains(expectCodecContains.lowercased()),
           !codec.lowercased().contains(expectCodecContains.lowercased()) {
            throw Failure(message: "\(title) expected format/codec containing '\(expectCodecContains)', got format='\(videoFormat)', codec='\(codec)'")
        }
        if let expectHwdecPrefix, !currentHwdec.lowercased().hasPrefix(expectHwdecPrefix.lowercased()) {
            throw Failure(message: "\(title) expected hwdec starting with '\(expectHwdecPrefix)', got '\(currentHwdec)'")
        }
        return (videoFormat.isEmpty ? codec : videoFormat, currentHwdec, tracks)
    }

    static func audioTrack(_ id: Int = 1) -> Track {
        Track(id: id, kind: .audio, title: nil, language: nil, codec: nil, isExternal: false, isSelected: true, isDefault: true)
    }

    static func onset(of stretch: FilmAudio.Stretch) -> Double? {
        stretch.samples.firstIndex { abs(Int($0)) > 2500 }.map { stretch.from + Double($0) / Double(WaveFile.rate) }
    }

    // MARK: - 1. Video Codecs (SW & HW)

    static func runVideoCodecs(dir: URL, ok: (String) -> Void) async throws {
        // Test SW decode under vo=null and real VideoToolbox HW decode under Aroha's vo=avfoundation.
        let cases: [(file: String, label: String, codec: String, testVT: Bool)] = [
            ("h264.mp4", "H.264", "h264", true),
            ("hevc10.mkv", "HEVC 10-bit", "hevc", true),
            ("av1.mkv", "AV1", "av1", true),
            ("vp9.webm", "VP9", "vp9", true),
            ("mpeg2_slices.ts", "MPEG-2 multi-slice", "mpeg2", false),
        ]
        for item in cases {
            let url = dir.appendingPathComponent(item.file)
            let sw = try await playAndSeek(
                url: url, title: "\(item.label) SW", hwdec: "no", seekTo: 1.5, expectCodecContains: item.codec
            )
            ok("video SW \(item.label) (codec=\(sw.codec), hwdec=\(sw.hwdec))")

            if item.testVT {
                let hw = try await playAndSeek(
                    url: url, title: "\(item.label) VT", hwdec: "videotoolbox", seekTo: 1.5,
                    expectCodecContains: item.codec, expectHwdecPrefix: "videotoolbox",
                    extraOptions: ["vo": "avfoundation"]
                )
                ok("video HW \(item.label) (codec=\(hw.codec), hwdec=\(hw.hwdec))")
            }
        }
        // Verify Aroha's default `hwdec=videotoolbox` falls back cleanly under vo=null.
        let fb = try await playAndSeek(url: dir.appendingPathComponent("h264.mp4"), title: "H.264 vo=null fallback", hwdec: "videotoolbox", seekTo: 1.0)
        ok("video hwdec=videotoolbox vo=null fallback (hwdec=\(fb.hwdec))")

        // Verify AV1 software decode uses libdav1d (not missing/disabled).
        let av1Player = makePlayer(hwdec: "no", extraOptions: ["vd": "libdav1d"])
        av1Player.load(PlaybackRequest(url: dir.appendingPathComponent("av1.mkv"), title: "AV1 libdav1d"))
        try await wait("AV1 libdav1d playing") {
            if case .failed = av1Player.phase { return true }
            return av1Player.phase == .playing && av1Player.position >= 0.4
        }
        if case .failed(let msg) = av1Player.phase {
            await stopPlayer(av1Player)
            throw Failure(message: "AV1 libdav1d failed: \(msg)")
        }
        let av1Codec = await av1Player.property("video-codec") ?? ""
        await stopPlayer(av1Player)
        ok("video AV1 libdav1d forced SW (video-codec=\(av1Codec))")

        // Verify HEVC 10-bit pixel format is preserved as 10-bit in SW decode.
        let p = makePlayer(hwdec: "no")
        p.load(PlaybackRequest(url: dir.appendingPathComponent("hevc10.mkv"), title: "HEVC 10-bit fmt"))
        try await wait("HEVC 10-bit fmt playing") { p.phase == .playing }
        let pixfmt = await p.property("video-params/pixelformat") ?? ""
        await stopPlayer(p)
        guard pixfmt == "yuv420p10le" || pixfmt == "yuv420p10" else {
            throw Failure(message: "HEVC 10-bit unexpected pixelformat '\(pixfmt)'")
        }
        ok("video HEVC 10-bit pixelformat=\(pixfmt)")
    }

    // MARK: - 2. Audio Codecs & FilmAudio

    static func runAudioCodecs(dir: URL, ok: (String) -> Void) async throws {
        let codecs = [
            ("audio_aac.mp4", "AAC"),
            ("audio_flac.mkv", "FLAC"),
            ("audio_opus.mkv", "Opus"),
            ("audio_vorbis.mkv", "Vorbis"),
            ("audio_ac3.mkv", "AC-3"),
            ("audio_eac3.mkv", "E-AC-3 5.1"),
        ]
        for (file, label) in codecs {
            let url = dir.appendingPathComponent(file)
            // Direct FFmpeg decode + swr_convert in FilmAudio (exercises NEON MDCT 0042 for AAC/AC-3/E-AC-3/Vorbis/Opus).
            let req = PlaybackRequest(url: url, title: label)
            let film = try FilmAudio(req, tracks: [audioTrack()], startTime: nil)
            let stretch = try await film.read(from: 0, length: 5.0)
            guard stretch.samples.count >= WaveFile.rate * 4 else {
                throw Failure(message: "FilmAudio \(label) too few samples: \(stretch.samples.count)")
            }
            guard !stretch.isSilent else { throw Failure(message: "FilmAudio \(label) unexpectedly silent") }
            guard stretch.isQuiet(0.2, 1.5) else { throw Failure(message: "FilmAudio \(label) expected silence at 0.2..1.5s") }
            guard !stretch.isQuiet(2.0, 2.5) else { throw Failure(message: "FilmAudio \(label) missing tone at 2.0..2.5s") }
            let hit = onset(of: stretch) ?? -1
            guard (1.80...2.20).contains(hit) else {
                throw Failure(message: "FilmAudio \(label) tone onset \(hit)s out of 1.80..2.20s")
            }

            // Also verify libmpv playback reaches EOF or advances cleanly.
            let player = makePlayer(hwdec: "no")
            player.load(req)
            try await wait("mpv audio \(label) playing") {
                if case .failed = player.phase { return true }
                return player.phase == .playing && (player.position >= 0.5 || player.phase == .ended)
            }
            if case .failed(let msg) = player.phase {
                await stopPlayer(player)
                throw Failure(message: "mpv audio \(label) failed: \(msg)")
            }
            await stopPlayer(player)
            ok("audio \(label) (FilmAudio onset=\(String(format: "%.3f", hit))s, samples=\(stretch.samples.count), mpv ok)")
        }
    }

    // MARK: - 3. Subtitles & FilmSubtitles

    static func runSubtitles(dir: URL, ok: (String) -> Void) async throws {
        let cases: [(file: String, label: String, expectedWord: String, streamIndex: Int)] = [
            ("subs_ass.mkv", "MKV ASS", "ASS", 2),
            ("subs_srt.mkv", "MKV SRT", "SRT", 2),
            ("subs_zlib.mks", "MKV zlib SRT", "Zlib", 0),
            ("subs_movtext.mp4", "MP4 mov_text", "MOVTEXT", 2),
            ("subs_webvtt.webm", "WebM WebVTT", "WEBVTT", 2),
        ]
        for item in cases {
            let url = dir.appendingPathComponent(item.file)
            let req = PlaybackRequest(url: url, title: item.label)
            var track = Track(id: 1, kind: .subtitle, title: item.label, language: "eng", codec: nil,
                              isExternal: false, isSelected: true, isDefault: true)
            track.stream = item.streamIndex
            let cues = try await FilmSubtitles.cues(of: track, in: req, tracks: [track], startTime: 0)
            guard cues.count == 2, cues[0].text.contains(item.expectedWord), cues[1].text.contains("Second") else {
                throw Failure(message: "FilmSubtitles \(item.label) unexpected cues: \(cues)")
            }
            guard abs(cues[0].start - 1.0) < 0.15, abs(cues[1].start - 3.0) < 0.15 else {
                throw Failure(message: "FilmSubtitles \(item.label) unexpected timings: \(cues)")
            }

            // Confirm libmpv discovers the embedded subtitle track too (except standalone .mks where mpv opens with no video/audio).
            if item.file != "subs_zlib.mks" {
                let player = makePlayer(hwdec: "no")
                player.load(req)
                try await wait("mpv sub \(item.label)") {
                    if case .failed = player.phase { return true }
                    return player.phase == .playing && player.tracks.contains { $0.kind == .subtitle }
                }
                if case .failed(let msg) = player.phase {
                    await stopPlayer(player)
                    throw Failure(message: "mpv sub \(item.label) failed: \(msg)")
                }
                let subCodec = player.tracks.first { $0.kind == .subtitle }?.codec ?? "?"
                await stopPlayer(player)
                ok("subtitle \(item.label) (cues=\(cues.count), mpv codec=\(subCodec))")
            } else {
                // Also verify libmpv parses zlib-compressed Matroska subtitle via sub-add on h264.mp4.
                let player = makePlayer(hwdec: "no")
                var videoReq = PlaybackRequest(url: dir.appendingPathComponent("h264.mp4"), title: "zlib-sub")
                videoReq.externalSubtitles = [ExternalTrack(kind: .subtitle, url: url, title: "Zlib", select: true)]
                player.load(videoReq)
                try await wait("mpv sub-add zlib") {
                    player.phase == .playing && player.tracks.contains { $0.kind == .subtitle && $0.isExternal }
                }
                await stopPlayer(player)
                ok("subtitle \(item.label) (cues=\(cues.count), zlib ok, mpv sub-add ok)")
            }
        }

        // External WebVTT via FilmSubtitles.
        let vttURL = dir.appendingPathComponent("subs.vtt")
        let req = PlaybackRequest(url: dir.appendingPathComponent("h264.mp4"), title: "VTT")
        var extTrack = Track(id: 1, kind: .subtitle, title: "VTT", language: "eng", codec: "webvtt",
                             isExternal: true, isSelected: true, isDefault: true)
        extTrack.file = vttURL.path
        let vttCues = try await FilmSubtitles.cues(of: extTrack, in: req, tracks: [extTrack], startTime: 0)
        guard vttCues.count == 2, vttCues[0].text.contains("WEBVTT") else {
            throw Failure(message: "external WebVTT unexpected cues: \(vttCues)")
        }
        ok("subtitle external WebVTT (cues=\(vttCues.count))")
    }

    // MARK: - 4. Slimming Boundary: Software Screenshots (PNG & JPEG)

    static func runScreenshots(dir: URL, shotDir: URL, ok: (String) -> Void) async throws {
        let formats: [(ext: String, mpvFormat: String, magic: [UInt8])] = [
            ("png", "png", [0x89, 0x50, 0x4E, 0x47]),
            ("jpg", "jpg", [0xFF, 0xD8, 0xFF]),
        ]
        for fmt in formats {
            let out = shotDir.appendingPathComponent("sw_shot.\(fmt.ext)")
            try? FileManager.default.removeItem(at: out)
            // Use the real vo=avfoundation path with hwdec=no so libswscale + FFmpeg png/mjpeg encoders run.
            let player = makePlayer(hwdec: "no", extraOptions: ["vo": "avfoundation", "screenshot-format": fmt.mpvFormat])
            player.load(PlaybackRequest(url: dir.appendingPathComponent("h264.mp4"), title: "shot-\(fmt.ext)"))
            try await wait("shot-\(fmt.ext) playing") { player.phase == .playing }
            player.seek(to: 1.0)
            try await wait("shot-\(fmt.ext) seek") { player.position >= 0.85 }
            let done = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                guard let engine = player.engine else { return cont.resume(returning: false) }
                engine.command(["screenshot-to-file", out.path, "video"]) { cont.resume(returning: $0) }
            }
            await stopPlayer(player)
            guard done, let data = try? Data(contentsOf: out), data.count > 200 else {
                throw Failure(message: "screenshot \(fmt.ext) failed or empty at \(out.path)")
            }
            let head = Array(data.prefix(fmt.magic.count))
            guard head == fmt.magic else {
                throw Failure(message: "screenshot \(fmt.ext) bad magic bytes: \(head)")
            }
            guard let src = CGImageSourceCreateWithURL(out as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  img.width == 320, img.height == 180 else {
                throw Failure(message: "screenshot \(fmt.ext) failed CGImage decode at 320x180")
            }
            ok("screenshot SW \(fmt.ext.uppercased()) (\(data.count) bytes, \(img.width)x\(img.height))")
        }
    }

    // MARK: - 5. Slimming Boundary: Audio/Video Filters

    static func runFilters(dir: URL, ok: (String) -> Void) async throws {
        // @aroha-room:scaletempo2
        let audioPlayer = makePlayer(hwdec: "no")
        audioPlayer.load(PlaybackRequest(url: dir.appendingPathComponent("h264.mp4"), title: "scaletempo2"))
        try await wait("scaletempo2 playing") { audioPlayer.phase == .playing }
        audioPlayer.engine?.keepTempo(true)
        audioPlayer.engine?.setRate(1.25, around: 1.25)
        try await wait("scaletempo2 active") { audioPlayer.position >= 1.0 }
        let af = await audioPlayer.property("af") ?? ""
        await stopPlayer(audioPlayer)
        guard af.contains("scaletempo2") else {
            throw Failure(message: "expected af containing scaletempo2, got '\(af)'")
        }
        ok("filter audio @aroha-room:scaletempo2 (af=\(af))")

        // deinterlace=ivtc (fieldmatch + decimate) and bwdif
        let videoFilters = [
            ("ivtc (fieldmatch+decimate)", "lavfi=[fieldmatch,decimate]", ["fieldmatch", "decimate"]),
            ("bwdif", "lavfi=[bwdif]", ["bwdif"]),
        ]
        for (label, vfValue, expected) in videoFilters {
            let p = makePlayer(hwdec: "no", extraOptions: ["vf": vfValue])
            p.load(PlaybackRequest(url: dir.appendingPathComponent("interlaced.mp4"), title: label))
            try await wait("\(label) playing") {
                if case .failed = p.phase { return true }
                return p.phase == .playing && p.position >= 0.6
            }
            if case .failed(let msg) = p.phase {
                await stopPlayer(p)
                throw Failure(message: "filter \(label) failed: \(msg)")
            }
            let vf = await p.property("vf") ?? ""
            await stopPlayer(p)
            for token in expected where !vf.contains(token) {
                throw Failure(message: "filter \(label) missing '\(token)' in vf='\(vf)'")
            }
            ok("filter video \(label) (vf=\(vf))")
        }
    }

    // MARK: - 6. HTTP Range-Request Streaming, Reconnect Options, and ReadGate

    static func runHTTPAndReadGate(dir: URL, httpBase: String, ok: (String) -> Void) async throws {
        let headers = ["X-Aroha-Test": "ffmpeg804"]
        let videoURL = URL(string: "\(httpBase)/h264.mp4")!
        _ = try await playAndSeek(
            url: videoURL, title: "HTTP H.264 range seek", hwdec: "no", seekTo: 2.5, headers: headers, expectCodecContains: "h264"
        )

        // FilmAudio over HTTP (exercises reconnect / reconnect_on_network_error / reconnect_delay_max / headers).
        var audioReq = PlaybackRequest(url: URL(string: "\(httpBase)/audio_aac.mp4")!, title: "HTTP AAC")
        audioReq.headers = headers
        let film = try FilmAudio(audioReq, tracks: [audioTrack()], startTime: nil)
        let stretch = try await film.read(from: 0, length: 5.0)
        let hit = onset(of: stretch) ?? -1
        guard (1.80...2.20).contains(hit) else {
            throw Failure(message: "HTTP FilmAudio onset \(hit)s out of 1.80..2.20s")
        }
        ok("HTTP FilmAudio reconnect/headers (onset=\(String(format: "%.3f", hit))s)")

        // FilmSubtitles over HTTP (exercises reconnect options + ReadGate bytes_read tracking).
        var subReq = PlaybackRequest(url: URL(string: "\(httpBase)/subs_ass.mkv")!, title: "HTTP ASS")
        subReq.headers = headers
        var subTrack = Track(id: 1, kind: .subtitle, title: "ASS", language: "eng", codec: "ass",
                             isExternal: false, isSelected: true, isDefault: true)
        subTrack.stream = 2
        let cues = try await FilmSubtitles.cues(of: subTrack, in: subReq, tracks: [subTrack], startTime: 0, gate: ReadGate())
        guard cues.count == 2, cues[0].text.contains("ASS") else {
            throw Failure(message: "HTTP FilmSubtitles unexpected cues: \(cues)")
        }
        ok("HTTP FilmSubtitles reconnect/ReadGate (cues=\(cues.count))")

        // ReadGate hold/release test.
        let heldFilm = try FilmAudio(audioReq, tracks: [audioTrack()], startTime: nil)
        heldFilm.isHeld = true
        let readTask = Task { try await heldFilm.read(from: 0, length: 3.0) }
        try await Task.sleep(for: .milliseconds(350))
        // Still held: task must not have completed yet.
        var finishedEarly = false
        let probe = Task { @MainActor in
            _ = try? await readTask.value
            finishedEarly = true
        }
        try await Task.sleep(for: .milliseconds(100))
        guard !finishedEarly else {
            probe.cancel()
            throw Failure(message: "ReadGate failed to hold FilmAudio read")
        }
        heldFilm.isHeld = false
        let heldStretch = try await readTask.value
        probe.cancel()
        guard heldStretch.samples.count >= WaveFile.rate * 2 else {
            throw Failure(message: "ReadGate released read too short: \(heldStretch.samples.count)")
        }
        ok("ReadGate hold and release")

        // ReadGate cancellation test.
        let cancelFilm = try FilmAudio(audioReq, tracks: [audioTrack()], startTime: nil)
        cancelFilm.isHeld = true
        let cancelTask = Task { try await cancelFilm.read(from: 0, length: 3.0) }
        try await Task.sleep(for: .milliseconds(150))
        cancelTask.cancel()
        var cancelled = false
        do { _ = try await cancelTask.value } catch is CancellationError { cancelled = true }
        guard cancelled else { throw Failure(message: "ReadGate cancellation did not throw CancellationError") }
        ok("ReadGate cancel while held")

        // Check Python HTTP server stats for Range requests and custom header delivery.
        let (statsData, _) = try await URLSession.shared.data(from: URL(string: "\(httpBase)/__stats")!)
        guard let stats = try JSONSerialization.jsonObject(with: statsData) as? [String: Any],
              let rangeCount = stats["range_requests"] as? Int, rangeCount >= 1,
              let headerSeen = stats["custom_header_seen"] as? Bool, headerSeen else {
            throw Failure(message: "HTTP stats check failed: \(String(decoding: statsData, as: UTF8.self))")
        }
        ok("HTTP Range-request streaming & custom headers (range_requests=\(rangeCount))")
    }

    // MARK: - 7. Log Sanity Check

    static func verifyLogs() throws {
        guard let files = try? FileManager.default.contentsOfDirectory(at: ArohaPaths.logs, includingPropertiesForKeys: nil) else {
            return
        }
        let forbidden = ["No filter", "Option reconnect not found", "Could not find codec"]
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for needle in forbidden where text.contains(needle) {
                throw Failure(message: "forbidden mpv/ffmpeg log line matching '\(needle)' in \(file.lastPathComponent)")
            }
        }
    }
}
