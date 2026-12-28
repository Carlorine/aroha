// Run via bash Tools/test-joint-stack.sh.
// Layer 1: compile-time vs runtime FFmpeg + libmpv ABI/version lockstep inside Swift.
// Layer 2: MpvEngine (vo=avfoundation, hwdec=videotoolbox) + vtinterp + glsl-shaders joint check.
import AppKit
import ArohaCore
import Foundation
import Libavcodec
import Libavfilter
import Libavformat
import Libavutil
import Libmpv
import Libswresample
import Libswscale

@main @MainActor
enum JointStackProbe {
    struct Failure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    static func wait(_ label: String, timeout: Duration = .seconds(12), until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { throw Failure(message: "timeout waiting for \(label)") }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    static func versionInt(_ major: Int32, _ minor: Int32, _ micro: Int32) -> UInt32 {
        UInt32((major << 16) | (minor << 8) | micro)
    }

    static func main() async {
        _ = NSApplication.shared
        guard ArohaPaths.logs.path.contains("aroha-joint-stack.") else {
            print("FAIL refusing to run without isolated CFFIXED_USER_HOME")
            exit(2)
        }
        guard CommandLine.arguments.count >= 3 else {
            print("usage: joint-probe <720p.mkv> <shader.glsl>")
            exit(2)
        }
        let clip = URL(fileURLWithPath: CommandLine.arguments[1])
        let shader = CommandLine.arguments[2]
        let expectedFFmpeg = ProcessInfo.processInfo.environment["EXPECTED_FFMPEG_VERSION"] ?? "n8.0.4"

        do {
            // Layer 1: compile-time headers vs linked runtime libraries.
            let checks: [(String, UInt32, UInt32)] = [
                ("libavcodec", versionInt(LIBAVCODEC_VERSION_MAJOR, LIBAVCODEC_VERSION_MINOR, LIBAVCODEC_VERSION_MICRO), avcodec_version()),
                ("libavformat", versionInt(LIBAVFORMAT_VERSION_MAJOR, LIBAVFORMAT_VERSION_MINOR, LIBAVFORMAT_VERSION_MICRO), avformat_version()),
                ("libavutil", versionInt(LIBAVUTIL_VERSION_MAJOR, LIBAVUTIL_VERSION_MINOR, LIBAVUTIL_VERSION_MICRO), avutil_version()),
                ("libavfilter", versionInt(LIBAVFILTER_VERSION_MAJOR, LIBAVFILTER_VERSION_MINOR, LIBAVFILTER_VERSION_MICRO), avfilter_version()),
                ("libswresample", versionInt(LIBSWRESAMPLE_VERSION_MAJOR, LIBSWRESAMPLE_VERSION_MINOR, LIBSWRESAMPLE_VERSION_MICRO), swresample_version()),
                ("libswscale", versionInt(LIBSWSCALE_VERSION_MAJOR, LIBSWSCALE_VERSION_MINOR, LIBSWSCALE_VERSION_MICRO), swscale_version()),
            ]
            for (name, header, runtime) in checks where header != runtime {
                throw Failure(message: "ABI mismatch for \(name): header=0x\(String(header, radix: 16)) runtime=0x\(String(runtime, radix: 16))")
            }
            let avVer = String(cString: av_version_info())
            guard avVer == expectedFFmpeg else {
                throw Failure(message: "av_version_info()=\(avVer), expected \(expectedFFmpeg)")
            }
            let mpvRuntime = mpv_client_api_version()
            let expectedMpvHex = ProcessInfo.processInfo.environment["EXPECTED_MPV_API"] ?? "0x20005"
            let expectedMpv = UInt(expectedMpvHex.hasPrefix("0x") ? String(expectedMpvHex.dropFirst(2)) : expectedMpvHex, radix: 16) ?? 0x20005
            guard mpvRuntime == expectedMpv else {
                throw Failure(message: "libmpv API mismatch: expected=0x\(String(expectedMpv, radix: 16)) runtime=0x\(String(mpvRuntime, radix: 16))")
            }
            print("PASS Layer 1 Swift ABI lockstep (ffmpeg=\(avVer), mpv_api=0x\(String(mpvRuntime, radix: 16)))")

            // Layer 2: real vo=avfoundation + hwdec=videotoolbox + vtinterp + glsl-shaders.
            PlayerModel.engineOptionOverrides = [
                "vo": "avfoundation",
                "ao": "null",
                "hwdec": "videotoolbox",
                "hwdec-software-fallback": "yes",
                "vf": "@interp:vtinterp=fps=47.952047952:cadence=2",
                "glsl-shaders": shader,
            ]
            PlayerModel.isRehearsal = true
            let player = PlayerModel()
            player.load(PlaybackRequest(url: clip, title: "Joint 720p"))
            try await wait("playing") {
                if case .failed = player.phase { return true }
                return player.phase == .playing && !player.isPaused
            }
            if case .failed(let msg) = player.phase {
                player.stop()
                throw Failure(message: "joint playback failed: \(msg)")
            }
            try await wait("vtinterp metadata") {
                player.position >= 1.2 && player.video.hwdec != nil
            }
            let hwdec = await player.property("hwdec-current") ?? ""
            let mode = await player.property("vf-metadata/interp/aroha-mode") ?? ""
            let reason = await player.property("vf-metadata/interp/aroha-reason") ?? ""
            let shaders = await player.property("glsl-shaders") ?? ""
            let synth = Int(await player.property("vf-metadata/interp/aroha-synth") ?? "") ?? 0
            let failCount = Int(await player.property("vf-metadata/interp/aroha-fail") ?? "") ?? 0
            player.stop()
            try? await Task.sleep(for: .milliseconds(200))

            guard hwdec == "videotoolbox" else {
                throw Failure(message: "expected hwdec-current=videotoolbox, got '\(hwdec)'")
            }
            guard reason != "not-hwdec" else {
                throw Failure(message: "vtinterp bypassed with aroha-reason=not-hwdec")
            }
            guard !mode.isEmpty, failCount == 0 else {
                throw Failure(message: "unexpected vtinterp state: mode='\(mode)', reason='\(reason)', synth=\(synth), fail=\(failCount)")
            }
            guard shaders.contains("ArtCNN_C4F16.glsl") else {
                throw Failure(message: "expected ArtCNN_C4F16.glsl in glsl-shaders, got '\(shaders)'")
            }
            print("PASS Layer 2 joint engine (hwdec=\(hwdec), vtinterp mode=\(mode), synth=\(synth), fail=\(failCount), shader=ArtCNN_C4F16.glsl)")
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }
}
