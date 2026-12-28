#!/usr/bin/env bash
# Unified 4-layer joint-version test gate for FFmpeg n8.0.4 + libmpv + aroha-anime-engine + Aroha.
#   Tools/test-joint-stack.sh [--app <Aroha.app>] [--mpv-path <dir>] [--engine-path <dir>]
set -euo pipefail
cd "$(dirname "$0")/.."

app=""
mpv_path="${AROHA_MPV_PATH:-/Users/lamentaker/Downloads/anime/mpv-build}"
engine_path="${AROHA_ENGINE_PATH:-/Users/lamentaker/Downloads/anime/aroha-anime-engine}"
products="${AROHA_PRODUCTS:-.build/debug}"
ffmpeg_bin="${FFMPEG_BIN:-/opt/homebrew/bin/ffmpeg}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app) app="${2:?missing path}"; shift 2 ;;
        --mpv-path) mpv_path="${2:?missing path}"; shift 2 ;;
        --engine-path) engine_path="${2:?missing path}"; shift 2 ;;
        --products) products="${2:?missing path}"; shift 2 ;;
        *) echo "usage: $0 [--app <Aroha.app>] [--mpv-path <dir>] [--engine-path <dir>] [--products <dir>]" >&2; exit 2 ;;
    esac
done

work="$(mktemp -d "${TMPDIR:-/tmp}/aroha-joint-stack.XXXXXX")"
trap 'rm -rf "$work"' EXIT

echo "=== Layer 1: Header/Runtime ABI & Security Contract ==="
if [[ -f "$mpv_path/scripts/test_apple_ffmpeg_contract.sh" ]]; then
    bash "$mpv_path/scripts/test_apple_ffmpeg_contract.sh" --require-built
else
    echo "error: missing $mpv_path/scripts/test_apple_ffmpeg_contract.sh" >&2
    exit 1
fi

# Compile & run Swift ABI + Layer 2 vtinterp/shader joint probe against built products.
[[ -d "$products" ]] || { echo "error: missing build products at $products (run swift build first)" >&2; exit 1; }
products_abs="$(cd "$products" && pwd)"
frameworks=()
for fw in "$products"/*.framework; do
    name="$(basename "$fw" .framework)"
    [[ "$name" == "LiveKitWebRTC" ]] && continue
    frameworks+=(-framework "$name")
done
for name in Accelerate AVFoundation CoreImage CoreML CoreMedia CoreVideo Metal QuartzCore AppKit \
    CoreAudio AudioToolbox CoreFoundation CoreText Security VideoToolbox Foundation IOKit OpenGL IOSurface; do
    frameworks+=(-framework "$name")
done
extra_objs=()
for obj in "$products"/{ArohaCore,_MPVKit,_FFmpeg}.o; do
    [[ -f "$obj" ]] && extra_objs+=("$obj")
done
extra_libs=()
[[ -f "$products/libMoltenVK.a" ]] && extra_libs+=("$products/libMoltenVK.a")

xcrun swiftc -swift-version 6 -j 2 -whole-module-optimization -target arm64-apple-macos14.0 \
    -parse-as-library -module-name ArohaPlayer -I "$products" -F "$products" \
    Sources/ArohaPlayer/*.swift Sources/ArohaPlayer/Engine/*.swift Tools/JointStackProbe.swift \
    "${extra_objs[@]}" "${frameworks[@]}" "${extra_libs[@]}" \
    -lz -lbz2 -liconv -lexpat -lresolv -lxml2 -lc++ -lsqlite3 \
    -Xlinker -rpath -Xlinker "$products_abs" -Xlinker -dead_strip -o "$work/joint-probe"

echo "=== Layer 2: Engine + VT Zero-Copy vtinterp + GLSL Shader + Integration Parity ==="
"$ffmpeg_bin" -hide_banner -loglevel error -y \
    -f lavfi -i "testsrc2=size=1280x720:rate=24000/1001" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 6 -c:v libx264 -preset veryfast -pix_fmt yuv420p -g 24 -c:a aac "$work/joint720.mkv"

CFFIXED_USER_HOME="$work" "$work/joint-probe" "$work/joint720.mkv" "$PWD/Resources/shaders/artcnn/ArtCNN_C4F16.glsl"

if [[ -f "$engine_path/tools/check-integration.py" ]]; then
    if [[ -n "$app" ]]; then
        python3 "$engine_path/tools/check-integration.py" --player . --app "$app"
    else
        python3 "$engine_path/tools/check-integration.py" --player .
    fi
else
    echo "note: skipping check-integration.py ($engine_path not present)"
fi

echo "=== Layer 3: Multi-Format + C-API + HTTP Persistent Range Regression ==="
AROHA_PRODUCTS="$products" bash Tools/test-playback.sh
AROHA_PRODUCTS="$products" bash Tools/test-ffmpeg-804.sh

if [[ -n "$app" ]]; then
    echo "=== Layer 4: Real Aroha.app Bundle, ANE, and GLSL Gate ==="
    bash Tools/check-bundle.sh "$app"

    map=".dd/Build/Intermediates.noindex/Aroha.build/Release/Aroha.build/Aroha-arm64.map"
    if [[ -f "$map" ]]; then
        for sym in video_out_vo_avfoundation video_filter_vf_vtinterp; do
            grep -Fq "$sym" "$map" || { echo "error: $sym missing from $map" >&2; exit 1; }
        done
        echo "PASS Layer 4 link map contains vo_avfoundation and vf_vtinterp"
    fi

    "$ffmpeg_bin" -hide_banner -loglevel error -y \
        -f lavfi -i "testsrc2=size=1280x720:rate=24000/1001" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 15 -c:v libx264 -preset veryfast -pix_fmt yuv420p -g 24 -c:a aac "$work/app_720_h264.mkv"
    "$ffmpeg_bin" -hide_banner -loglevel error -y \
        -f lavfi -i "testsrc2=size=1920x1080:rate=24000/1001" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 15 -c:v libx265 -preset ultrafast -x265-params log-level=error:keyint=24 -pix_fmt yuv420p10le -c:a aac "$work/app_1080_hevc10.mkv"
    "$ffmpeg_bin" -hide_banner -loglevel error -y \
        -f lavfi -i "testsrc2=size=1280x720:rate=24000/1001" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 15 -c:v libsvtav1 -preset 11 -g 24 -pix_fmt yuv420p -c:a aac "$work/app_720_av1.mkv" 2>/dev/null
    "$ffmpeg_bin" -hide_banner -loglevel error -y \
        -f lavfi -i "testsrc2=size=960x540:rate=24000/1001" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 15 -c:v libx264 -preset veryfast -pix_fmt yuv420p -g 24 -c:a aac "$work/app_540_h264.mkv"

    echo "--- App case 1: 720p H.264 (ane-m5 + vtinterp) ---"
    python3 -B Tools/check-release-playback.py "$app" "$work/app_720_h264.mkv" --expect-backend ane-m5 --require-audio
    echo "--- App case 2: 1080p HEVC 10-bit (ane-artcnn + vtinterp) ---"
    python3 -B Tools/check-release-playback.py "$app" "$work/app_1080_hevc10.mkv" --tier artcnn --expect-backend ane-artcnn --require-audio
    echo "--- App case 3: 720p AV1 (ane-m5 + vtinterp) ---"
    python3 -B Tools/check-release-playback.py "$app" "$work/app_720_av1.mkv" --expect-backend ane-m5 --require-audio
    echo "--- App case 4: 960x540 non-standard H.264 (glsl + libplacebo/MoltenVK + vtinterp) ---"
    python3 -B Tools/check-release-playback.py "$app" "$work/app_540_h264.mkv" --tier artcnn --expect-backend glsl --require-audio
fi

echo "JOINT STACK TEST PASSED"
