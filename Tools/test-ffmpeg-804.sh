#!/bin/bash
# Multi-format & FFmpeg slimming regression suite.
# Run after a local SwiftPM debug build (with AROHA_MPV_PATH if testing a local mpv-build).
# Uses /opt/homebrew/bin/ffmpeg + python3 to generate tiny synthetic clips in a temp dir.
set -euo pipefail
cd "$(dirname "$0")/.."
products="${AROHA_PRODUCTS:-.build/debug}"
ffmpeg_bin="${FFMPEG_BIN:-/opt/homebrew/bin/ffmpeg}"
work="$(mktemp -d "${TMPDIR:-/tmp}/aroha-ffmpeg804-test.XXXXXX")"
server_pid=""
cleanup() {
    if [[ -n "$server_pid" ]]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT

media="$work/media"
mkdir -p "$media"

# 1. Generate core video codec samples (320x180, 4s).
"$ffmpeg_bin" -hide_banner -loglevel error -y \
    -f lavfi -i testsrc2=size=320x180:rate=24 -f lavfi -i sine=frequency=1000:sample_rate=48000 \
    -t 4 -c:v libx264 -threads 2 -preset ultrafast -g 24 -pix_fmt yuv420p -movflags +faststart \
    -c:a aac "$media/h264.mp4"

"$ffmpeg_bin" -hide_banner -loglevel error -y \
    -f lavfi -i testsrc2=size=320x180:rate=24 -f lavfi -i sine=frequency=1000:sample_rate=48000 \
    -t 4 -c:v libx265 -preset ultrafast -x265-params log-level=error:keyint=24 \
    -pix_fmt yuv420p10le -c:a aac "$media/hevc10.mkv"

"$ffmpeg_bin" -hide_banner -loglevel error -y \
    -f lavfi -i testsrc2=size=320x180:rate=24 -f lavfi -i sine=frequency=1000:sample_rate=48000 \
    -t 4 -c:v libsvtav1 -preset 11 -g 24 -pix_fmt yuv420p -c:a libopus "$media/av1.mkv" 2>/dev/null

"$ffmpeg_bin" -hide_banner -loglevel error -y \
    -f lavfi -i testsrc2=size=320x180:rate=24 -f lavfi -i sine=frequency=1000:sample_rate=48000 \
    -t 4 -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -g 24 -pix_fmt yuv420p -c:a libopus "$media/vp9.webm"

# Multi-slice MPEG-2 (exercises the slice-threading path of CVE-2026-145314 fixed in FFmpeg 8.0.4).
"$ffmpeg_bin" -hide_banner -loglevel error -y \
    -f lavfi -i testsrc2=size=320x180:rate=25 -f lavfi -i sine=frequency=1000:sample_rate=48000 \
    -t 4 -c:v mpeg2video -slices 4 -g 12 -q:v 5 -pix_fmt yuv420p -c:a ac3 -b:a 192k "$media/mpeg2_slices.ts"

# Interlaced-compatible 30fps clip for fieldmatch+decimate and bwdif filter tests.
"$ffmpeg_bin" -hide_banner -loglevel error -y \
    -f lavfi -i testsrc2=size=320x180:rate=30000/1001 -f lavfi -i sine=frequency=880:sample_rate=48000 \
    -t 3 -c:v libx264 -preset ultrafast -g 30 -pix_fmt yuv420p -c:a aac "$media/interlaced.mp4"

# 2. Generate audio codec samples (5s, 1000Hz tone at t=2.0..2.5s, silence elsewhere).
tone="aevalsrc='if(between(t,2.0,2.5),0.5*sin(2*PI*1000*t),0)':s=48000:d=5:c=stereo"
tone51="aevalsrc='if(between(t,2.0,2.5),0.5*sin(2*PI*1000*t),0)':s=48000:d=5:c=5.1"
"$ffmpeg_bin" -hide_banner -loglevel error -y -f lavfi -i "$tone" -c:a aac -b:a 128k "$media/audio_aac.mp4"
"$ffmpeg_bin" -hide_banner -loglevel error -y -f lavfi -i "$tone" -c:a flac "$media/audio_flac.mkv"
"$ffmpeg_bin" -hide_banner -loglevel error -y -f lavfi -i "$tone" -c:a libopus -b:a 96k "$media/audio_opus.mkv"
"$ffmpeg_bin" -hide_banner -loglevel error -y -f lavfi -i "$tone" -strict -2 -c:a vorbis "$media/audio_vorbis.mkv"
"$ffmpeg_bin" -hide_banner -loglevel error -y -f lavfi -i "$tone" -c:a ac3 -b:a 192k "$media/audio_ac3.mkv"
"$ffmpeg_bin" -hide_banner -loglevel error -y -f lavfi -i "$tone51" -c:a eac3 -b:a 384k "$media/audio_eac3.mkv"

# 3. Generate subtitle fixtures (ASS, SRT, mov_text, WebVTT, and zlib-compressed Matroska .mks).
cat > "$media/subs.srt" <<'EOF'
1
00:00:01,000 --> 00:00:02,500
Hello SRT

2
00:00:03,000 --> 00:00:04,500
Second SRT
EOF

cat > "$media/subs.ass" <<'EOF'
[Script Info]
ScriptType: v4.00+
PlayResX: 320
PlayResY: 180

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Arial,18,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,Hello ASS
Dialogue: 0,0:00:03.00,0:00:04.50,Default,,0,0,0,,Second ASS
EOF

cat > "$media/subs.vtt" <<'EOF'
WEBVTT

00:00:01.000 --> 00:00:02.500
Hello WEBVTT

00:00:03.000 --> 00:00:04.500
Second WEBVTT
EOF

cat > "$media/subs_movtext.srt" <<'EOF'
1
00:00:01,000 --> 00:00:02,500
Hello MOVTEXT

2
00:00:03,000 --> 00:00:04,500
Second MOVTEXT
EOF

"$ffmpeg_bin" -hide_banner -loglevel error -y -i "$media/h264.mp4" -i "$media/subs.ass" \
    -map 0:v -map 0:a -map 1:0 -c copy -c:s ass "$media/subs_ass.mkv"
"$ffmpeg_bin" -hide_banner -loglevel error -y -i "$media/h264.mp4" -i "$media/subs.srt" \
    -map 0:v -map 0:a -map 1:0 -c copy -c:s subrip "$media/subs_srt.mkv"
"$ffmpeg_bin" -hide_banner -loglevel error -y -i "$media/h264.mp4" -i "$media/subs_movtext.srt" \
    -map 0:v -map 0:a -map 1:0 -c copy -c:s mov_text "$media/subs_movtext.mp4"
"$ffmpeg_bin" -hide_banner -loglevel error -y -i "$media/vp9.webm" -i "$media/subs.vtt" \
    -map 0:v -map 0:a -map 1:0 -c copy -c:s webvtt "$media/subs_webvtt.webm"

# Minimal valid Matroska (.mks) with ContentCompAlgo=0 (zlib) compressed S_TEXT/UTF8 track.
python3 - "$media/subs_zlib.mks" <<'PY'
import struct, sys, zlib

def vint_size(n: int) -> bytes:
    for width in range(1, 9):
        if n < (1 << (7 * width)) - 1:
            val = n | (1 << (7 * width))
            return val.to_bytes(width, "big")
    raise ValueError(n)

def elem(elem_id: bytes, payload: bytes) -> bytes:
    return elem_id + vint_size(len(payload)) + payload

def uint_elem(elem_id: bytes, val: int) -> bytes:
    if val == 0:
        b = b"\x00"
    else:
        b = val.to_bytes((val.bit_length() + 7) // 8, "big")
    return elem(elem_id, b)

def block_group(ts_ms: int, duration_ms: int, text: bytes) -> bytes:
    comp = zlib.compress(text)
    block = vint_size(1) + struct.pack(">hB", ts_ms, 0) + comp
    return elem(b"\xa0", elem(b"\xa1", block) + uint_elem(b"\x9b", duration_ms))

ebml_header = elem(
    b"\x1a\x45\xdf\xa3",
    uint_elem(b"\x42\x86", 1) + uint_elem(b"\x42\xf7", 1) + uint_elem(b"\x42\xf2", 4) +
    uint_elem(b"\x42\xf3", 8) + elem(b"\x42\x82", b"matroska") +
    uint_elem(b"\x42\x87", 4) + uint_elem(b"\x42\x85", 2),
)
info = elem(b"\x15\x49\xa9\x66", uint_elem(b"\x2a\xd7\xb1", 1_000_000))
content_encodings = elem(
    b"\x6d\x80",
    elem(b"\x62\x40", elem(b"\x50\x34", uint_elem(b"\x42\x54", 0))),
)
track_entry = elem(
    b"\xae",
    uint_elem(b"\xd7", 1) + uint_elem(b"\x73\xc5", 1) + uint_elem(b"\x83", 0x11) +
    elem(b"\x86", b"S_TEXT/UTF8") + elem(b"\x22\xb5\x9c", b"eng") + content_encodings,
)
tracks = elem(b"\x16\x54\xae\x6b", track_entry)
cluster = elem(
    b"\x1f\x43\xb6\x75",
    uint_elem(b"\xe7", 0) +
    block_group(1000, 1500, b"Hello Zlib") +
    block_group(3000, 1500, b"Second Zlib"),
)
with open(sys.argv[1], "wb") as f:
    f.write(ebml_header + elem(b"\x18\x53\x80\x67", info + tracks + cluster))
PY

# 4. Start local Range-capable HTTP server.
python3 - "$media" "$work/port" <<'PY' &
import json, os, re, sys
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler

root = sys.argv[1]
port_file = sys.argv[2]
stats = {"requests": 0, "range_requests": 0, "custom_header_seen": False}

class RangeHandler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=root, **kwargs)

    def log_message(self, format, *args):
        pass

    def do_GET(self):
        if self.path == "/__stats":
            body = json.dumps(stats).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        stats["requests"] += 1
        if self.headers.get("X-Aroha-Test") == "ffmpeg804":
            stats["custom_header_seen"] = True
        path = self.translate_path(self.path)
        rng = self.headers.get("Range")
        if rng and os.path.isfile(path):
            m = re.match(r"bytes=(\d*)-(\d*)", rng)
            if m:
                size = os.path.getsize(path)
                start = int(m.group(1)) if m.group(1) else 0
                end = int(m.group(2)) if m.group(2) else size - 1
                end = min(end, size - 1)
                if start <= end < size:
                    stats["range_requests"] += 1
                    length = end - start + 1
                    self.send_response(206)
                    self.send_header("Content-Type", self.guess_type(path))
                    self.send_header("Accept-Ranges", "bytes")
                    self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
                    self.send_header("Content-Length", str(length))
                    self.end_headers()
                    with open(path, "rb") as f:
                        f.seek(start)
                        remaining = length
                        while remaining > 0:
                            chunk = f.read(min(65536, remaining))
                            if not chunk:
                                break
                            try:
                                self.wfile.write(chunk)
                            except BrokenPipeError:
                                return
                            remaining -= len(chunk)
                    return
        self.send_response_header_extra = True
        super().do_GET()

    def end_headers(self):
        if getattr(self, "send_response_header_extra", False):
            self.send_header("Accept-Ranges", "bytes")
            self.send_response_header_extra = False
        super().end_headers()

server = ThreadingHTTPServer(("127.0.0.1", 0), RangeHandler)
with open(port_file, "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
PY
server_pid=$!
for _ in $(seq 1 50); do
    [[ -s "$work/port" ]] && break
    sleep 0.05
done
port="$(cat "$work/port")"

# 5. Compile FFmpeg804Regression inside module ArohaPlayer.
frameworks=()
for framework in "$products"/*.framework; do
    name="$(basename "$framework" .framework)"
    frameworks+=(-framework "$name")
done
for name in Accelerate AVFoundation CoreImage CoreML CoreMedia CoreVideo Metal QuartzCore AppKit \
    CoreAudio AudioToolbox CoreFoundation CoreText Security VideoToolbox Foundation IOKit OpenGL IOSurface; do
    frameworks+=(-framework "$name")
done
extra_inc=()
if [[ -d Sources/CFFmpegSupport/include ]]; then
    extra_inc=(-Xcc -ISources/CFFmpegSupport/include)
fi
extra_objs=()
for obj in "$products"/{ArohaCore,_MPVKit,_FFmpeg}.o; do
    [[ -f "$obj" ]] && extra_objs+=("$obj")
done
extra_libs=()
[[ -f "$products/libMoltenVK.a" ]] && extra_libs+=("$products/libMoltenVK.a")

products_abs="$(cd "$products" && pwd)"
xcrun swiftc -swift-version 6 -j 2 -whole-module-optimization -target arm64-apple-macos14.0 \
    -parse-as-library -module-name ArohaPlayer -I "$products" -F "$products" "${extra_inc[@]}" \
    Sources/ArohaPlayer/*.swift Sources/ArohaPlayer/Engine/*.swift Tools/FFmpeg804Regression.swift \
    "${extra_objs[@]}" "${frameworks[@]}" "${extra_libs[@]}" \
    -lz -lbz2 -liconv -lexpat -lresolv -lxml2 -lc++ -lsqlite3 \
    -Xlinker -rpath -Xlinker "$products_abs" -Xlinker -dead_strip -o "$work/check"

CFFIXED_USER_HOME="$work" "$work/check" "$media" "http://127.0.0.1:$port"
