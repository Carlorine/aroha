// swift-tools-version:6.0
// Aroha v2. Module graph (lower never imports higher):
//
//   ArohaCore      models, media-server clients (Emby / Jellyfin / Plex), accounts, SQLite cache, settings, log
//   ArohaDesign    colours, typography, reusable SwiftUI pieces, image loading (Nuke)
//   ArohaPlayer    libmpv engine, video surface, PlayerModel, playback session reporting
//   ArohaPluginSDK plugin protocol, manifest, host, contribution slots, JavaScriptCore script plugins
//   ArohaUI        app shell, browsing, detail, search, settings, modules centre, player screen
//   ArohaPlugins   built-in plugins (quality, filters, danmaku, Bangumi, pre-interpolation, watch together, ...)
//   ArohaVoice     voice between friends who watch together (LiveKit's build of WebRTC); imports nothing of Aroha
//   ArohaControl   what the app and the `aroha` command line tool say to each other; imports nothing of Aroha
//
// The app target (App/, project.yml) only wires ArohaUI + ArohaPlugins together. The `aroha` tool is a target of
// project.yml as well (Sources/aroha-cli), because it goes into the app.
import PackageDescription

// libmpv with Aroha's patches (real-time interpolation, Neural Engine upscaling), prebuilt and public.
// To try a local build of it, set AROHA_MPV_PATH to a checkout of that repository.
let mpvPath = Context.environment["AROHA_MPV_PATH"]
let mpvPackage = mpvPath?.split(separator: "/").last.map(String.init) ?? "mpv-build"
let mpv: Package.Dependency = mpvPath.map { .package(path: $0) }
    ?? .package(url: "https://github.com/asashiki/mpv-build", revision: "7ee6d178db3bc7cec2c1b8c3cacc52880896cfdd")

let package = Package(
    name: "Aroha",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ArohaCore", targets: ["ArohaCore"]),
        .library(name: "ArohaDesign", targets: ["ArohaDesign"]),
        .library(name: "ArohaPlayer", targets: ["ArohaPlayer"]),
        .library(name: "ArohaPluginSDK", targets: ["ArohaPluginSDK"]),
        .library(name: "ArohaUI", targets: ["ArohaUI"]),
        .library(name: "ArohaPlugins", targets: ["ArohaPlugins"]),
        .library(name: "ArohaVoice", targets: ["ArohaVoice"]),
        .library(name: "ArohaControl", targets: ["ArohaControl"]),
        .executable(name: "aroha-probe", targets: ["aroha-probe"]),
    ],
    dependencies: [
        mpv,
        .package(url: "https://github.com/kean/Nuke", exact: "13.2.0"),
        .package(url: "https://github.com/livekit/webrtc-xcframework", exact: "150.7871.10"),
    ],
    targets: [
        // Speech recognition on this Mac. The source of this build, with the changes for subtitles, is the branch `aroha`.
        .binaryTarget(name: "CTinyASR", url: "https://github.com/asashiki/tinyasr/releases/download/aroha-2/CTinyASR.xcframework.zip",
                      checksum: "fbd53c8a71da95fda61d6de979daaf9ffe739c069d77dc9be3465e1241674e05"),
        .target(name: "ArohaCore", dependencies: ["CTinyASR"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "ArohaDesign", dependencies: [
            "ArohaCore",
            .product(name: "Nuke", package: "Nuke"),
            .product(name: "NukeUI", package: "Nuke"),
        ]),
        // Headers that FFmpeg's own modules need to compile.
        .target(name: "CFFmpegSupport"),
        .target(name: "ArohaPlayer", dependencies: [
            "ArohaCore",
            "CFFmpegSupport",
            .product(name: "MPVKit", package: mpvPackage),
        ]),
        .target(name: "ArohaPluginSDK", dependencies: ["ArohaCore", "ArohaDesign", "ArohaPlayer"]),
        .target(name: "ArohaUI", dependencies: ["ArohaCore", "ArohaDesign", "ArohaPlayer", "ArohaPluginSDK"]),
        .target(name: "ArohaControl"),
        .executableTarget(name: "aroha-cli", dependencies: ["ArohaControl"]),
        .target(name: "ArohaPlugins", dependencies: ["ArohaCore", "ArohaDesign", "ArohaPlayer", "ArohaPluginSDK", "ArohaVoice", "ArohaControl"]),
        .target(name: "ArohaVoice", dependencies: [.product(name: "LiveKitWebRTC", package: "webrtc-xcframework")]),
        // Headless checks against a real server / mpv (no UI): `swift run aroha-probe <command>`.
        .executableTarget(name: "aroha-probe", dependencies: ["ArohaCore", "ArohaPlayer"]),
        .testTarget(name: "ArohaCoreTests", dependencies: ["ArohaCore"]),
        .testTarget(name: "ArohaUITests", dependencies: ["ArohaUI", "ArohaPluginSDK", "ArohaPlayer"]),
        .testTarget(name: "ArohaPluginsTests",
                    dependencies: ["ArohaPlugins", "ArohaPlayer", "ArohaPluginSDK", "ArohaCore", "ArohaVoice", "ArohaControl"]),
        .testTarget(name: "ArohaVoiceTests", dependencies: ["ArohaVoice"]),
    ],
    swiftLanguageModes: [.v6]
)
