#!/bin/bash
# Regenerates the media bridge's fixtures: small MKVs, ffprobe's packet list for the two the
# demuxer and segment tests compare against, a clip whose picture is its own frame number, and
# files the bridge has to refuse.
# Usage: scripts/gen-demux-fixtures.sh    (needs macOS, ffmpeg with libx264 and libx265, ffprobe, mkvmerge, dovi_tool, oggenc and python3)
set -euo pipefail

OUT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)/Packages/ParallaxPlayback/Tests/ParallaxPlaybackTests/Fixtures/demux"
mkdir -p "$OUT"

# B-frames so decode order differs from presentation order, a 0.5 s GOP so there are many
# cues, and two audio codecs with different frame lengths. Noise keeps the encoder at its
# bitrate: the file has to be several times libavformat's 256 KB read buffer, or a test never
# leaves the buffer the open filled.
noisy_h264=(
    -f lavfi -i "testsrc2=size=160x90:rate=24,noise=alls=40:allf=t"
    -f lavfi -i "sine=frequency=440:sample_rate=48000"
    -map 0:v -map 1:a -map 1:a
    -c:v libx264 -preset veryfast -bf 2 -g 12 -keyint_min 12 -sc_threshold 0 -b:v 500k -pix_fmt yuv420p
    -c:a:0 aac -b:a:0 32k -ac:a:0 2
    -c:a:1 ac3 -b:a:1 64k -ac:a:1 2
    -bitexact -fflags +bitexact
)
ffmpeg -v error -y "${noisy_h264[@]}" -t 12 "$OUT/h264-ffmpeg.mkv"

# The same streams as mkvmerge lays them out: different clusters, cue placement and lacing.
mkvmerge --quiet --deterministic 0 -o "$OUT/h264-mkvmerge.mkv" "$OUT/h264-ffmpeg.mkv"

# Seven pictures a second, a rate no whole number of the bridge's 120,000 ticks spaces, so a
# copied picture lasts as long as its packet says, and B-frames, whose decode times run ahead
# by as many packets' lengths as they are deep.
ffmpeg -v error -y -f lavfi -i "testsrc2=size=160x90:rate=7,noise=alls=40:allf=t" \
    -c:v libx264 -preset veryfast -bf 2 -g 7 -keyint_min 7 -sc_threshold 0 -b:v 300k -pix_fmt yuv420p \
    -bitexact -fflags +bitexact -t 12 "$OUT/odd-rate-h264.mkv"

# ffprobe's packets, the demuxer tests' oracle, timed in whole milliseconds.
packet_list() {
    ffprobe -v error -show_packets -show_data_hash md5 -of json "$OUT/$1.${2:-mkv}" \
        | python3 -c '
import json, sys
packets = json.load(sys.stdin)["packets"]
# An AVI gives a packet only the time it is decoded.
rows = [[p["stream_index"], round(float(p.get("pts_time") or p["dts_time"]) * 1e6) // 1000, int(p["size"]), "K" in p["flags"], p["data_hash"].split(":")[1]]
        for p in packets]
json.dump(rows, sys.stdout, separators=(",", ":"))
' > "$OUT/$1.packets.json"
}
packet_list h264-ffmpeg
packet_list h264-mkvmerge
# Each frame draws its own number as 16 squares, least significant bit on the left, so a test
# can read which source frame a player is showing. One minute with a keyframe every 2 s gives
# 30 segments: enough that a seek lands far past what a player buffered.
ffmpeg -v error -y \
    -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 60 -map 0:v -map 1:a \
    -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p \
    -c:a aac -b:a 24k -ac 1 \
    -bitexact -fflags +bitexact \
    "$OUT/frame-numbers.mkv"

# The same picture as HEVC with x265's defaults, which real files have: an open GOP and a
# B-frame pyramid. AC-3 audio, so one clip takes both through a player.
numbered_hevc=(
    -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p"
    -f lavfi -i "sine=frequency=440:sample_rate=48000"
    -t 60 -map 0:v -map 1:a
    -c:v libx265 -preset veryfast -x265-params "keyint=48:min-keyint=48:scenecut=0:log-level=error" -pix_fmt yuv420p
    -c:a ac3 -b:a 64k -ac 2
    -bitexact -fflags +bitexact
)
ffmpeg -v error -y "${numbered_hevc[@]}" "$OUT/frame-numbers-hevc.mkv"

# One keyframe interval of 32 s, as an x264 encode with keyint=infinite has over a still scene,
# then a keyframe every 2 s. The Cues list every keyframe; clusters still close every 5 s, so
# the long span holds several.
ffmpeg -v error -y \
    -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 60 -map 0:v -map 1:a \
    -c:v libx264 -preset veryfast -bf 2 -g 100000 -keyint_min 100000 -sc_threshold 0 -pix_fmt yuv420p \
    -force_key_frames "0,32,34,36,38,40,42,44,46,48,50,52,54,56,58" \
    -c:a aac -b:a 24k -ac 1 \
    -bitexact -fflags +bitexact \
    "$OUT/long-span.mkv"
packet_list long-span

# A 50 s keyframe interval whose clusters close every 30 s: none lies in the eight seconds
# before the keyframe at 50 s, and one at 30 s lies after the span's start.
ffmpeg -v error -y \
    -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 60 -map 0:v -map 1:a \
    -c:v libx264 -preset veryfast -bf 2 -g 100000 -keyint_min 100000 -sc_threshold 0 -pix_fmt yuv420p \
    -force_key_frames "0,50,52,54,56,58" \
    -c:a aac -b:a 24k -ac 1 \
    -cluster_time_limit 30000 -cluster_size_limit 100000000 \
    -bitexact -fflags +bitexact \
    "$OUT/sparse-clusters.mkv"

# Numbered frames, as frame-numbers-hevc, in a B-pyramid of eight: the second picture decoded
# is the ninth shown, though the stream declares a reorder depth of 2.
ffmpeg -v error -y \
    -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 60 -map 0:v -map 1:a \
    -c:v libx265 -preset veryfast -x265-params "keyint=48:min-keyint=48:scenecut=0:bframes=8:b-adapt=0:b-pyramid=1:log-level=error" -pix_fmt yuv420p \
    -c:a aac -b:a 24k -ac 1 \
    -bitexact -fflags +bitexact \
    "$OUT/deep-pyramid-hevc.mkv"

# Two seconds at 59.94 frames a second, then four at 23.976, under a track header that declares
# 23.976 for all of it, as an old mkvmerge writes. mkvmerge keeps the times from the list it is
# given, and the declared duration is then written over by hand: mkvmerge derives it from the
# times, and forcing one retimes the frames.
ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=160x90:rate=60000/1001:duration=2" \
    -f lavfi -i "testsrc2=size=160x90:rate=24000/1001:duration=4" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=6" \
    -filter_complex "[0:v]settb=1/120000[a];[1:v]settb=1/120000[b];[a][b]concat=n=2:v=1:a=0[v]" -map "[v]" -map 2:a \
    -c:v libx264 -preset veryfast -bf 2 -g 12 -keyint_min 12 -sc_threshold 0 -pix_fmt yuv420p -b:v 100k \
    -fps_mode passthrough -c:a aac -b:a 24k -bitexact -fflags +bitexact "$OUT/rate-above-declared-source.mkv"
{
    echo "# timestamp format v2"
    ffprobe -v error -select_streams v:0 -show_entries packet=pts_time -of csv=p=0 "$OUT/rate-above-declared-source.mkv" \
        | sort -n | awk '{ printf "%.3f\n", $1 * 1000 }'
} > "$OUT/rate-above-declared-times.txt"
mkvmerge --quiet --deterministic 0 -o "$OUT/rate-above-declared.mkv" \
    --timestamps "0:$OUT/rate-above-declared-times.txt" "$OUT/rate-above-declared-source.mkv"
rm "$OUT/rate-above-declared-source.mkv" "$OUT/rate-above-declared-times.txt"
python3 - "$OUT/rate-above-declared.mkv" <<'PYTHON'
import sys

data = bytearray(open(sys.argv[1], "rb").read())
# DefaultDuration, four bytes of nanoseconds: the 17 ms mkvmerge derived, made 41,708,333.
derived = b"\x23\xe3\x83\x84" + (17_000_000).to_bytes(4, "big")
assert data.count(derived) == 1
at = data.index(derived) + 4
data[at:at + 4] = (41_708_333).to_bytes(4, "big")
open(sys.argv[1], "wb").write(data)
PYTHON

# The same file with its index cut after 32 s, as a file whose Cues stop after its start. The
# CuePoints are overwritten with an EBML Void of the same length, so no position moves.
python3 - "$OUT/long-span.mkv" "$OUT/index-stops.mkv" <<'PYTHON'
import sys

data = bytearray(open(sys.argv[1], "rb").read())

def vint(at):
    first = data[at]
    length = 8 - first.bit_length() + 1
    value = first & ((1 << (8 - length)) - 1)
    for byte in data[at + 1:at + length]:
        value = value << 8 | byte
    return value, length

def element(at):
    ident_length = 8 - data[at].bit_length() + 1
    ident = bytes(data[at:at + ident_length])
    size, size_length = vint(at + ident_length)
    body = at + ident_length + size_length
    return ident, body, body + size

_, _, at = element(0)
_, at, _ = element(at)
while element(at)[0] != b"\x1c\x53\xbb\x6b":
    at = element(at)[2]
_, at, end = element(at)
while at < end:
    ident, body, after = element(at)
    if ident == b"\xbb":
        _, time_body, time_end = element(body)
        if int.from_bytes(data[time_body:time_end], "big") > 32000:
            length = after - at
            data[at:after] = b"\xec" + bytes([0x80 | (length - 2)]) + bytes(length - 2)
    at = after
open(sys.argv[2], "wb").write(data)
PYTHON

# Audio that stops a second before the video does, as most real files' audio stops a little
# before their video.
ffmpeg -v error -y \
    -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
    -f lavfi -t 11 -i "sine=frequency=440:sample_rate=48000" \
    -t 12 -map 0:v -map 1:a \
    -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p \
    -c:a aac -b:a 24k -ac 1 \
    -bitexact -fflags +bitexact \
    "$OUT/audio-ends-early.mkv"

# Audio that stops four seconds before the video does, so the last two segments hold none.
ffmpeg -v error -y \
    -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
    -f lavfi -t 8 -i "sine=frequency=440:sample_rate=48000" \
    -t 12 -map 0:v -map 1:a \
    -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p \
    -c:a aac -b:a 24k -ac 1 \
    -bitexact -fflags +bitexact \
    "$OUT/audio-ends-two-segments-early.mkv"

clip() {
    local name=$1; shift
    ffmpeg -v error -y \
        -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 2 -map 0:v -map 1:a "$@" -bitexact -fflags +bitexact "$OUT/$name.mkv"
}
x264=(-c:v libx264 -preset veryfast -g 12 -pix_fmt yuv420p -b:v 100k)
# TTA, which the bridge's libavcodec has no decoder for.
clip refused-tta-audio "${x264[@]}" -c:a tta -ac 2
# The same beside AAC: a file that plays without one of its tracks.
ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 2 -map 0:v -map 1:a -map 1:a "${x264[@]}" -c:a:0 aac -b:a:0 24k -c:a:1 tta -ac 2 \
    -bitexact -fflags +bitexact "$OUT/aac-and-tta.mkv"
# 10-bit H.264, which the bridge delivers to a device that decodes it.
clip h264-high10 -c:v libx264 -preset veryfast -g 12 -pix_fmt yuv420p10le -b:v 100k -c:a aac -b:a 24k
# AAC Low Delay, object type 23, which only AudioToolbox's encoder writes. AVPlayer does not
# take it from a playlist, so the bridge converts it.
clip ld-aac "${x264[@]}" -c:a aac_at -profile:a 22 -ac 2
# HE-AAC and HE-AAC v2, object types 5 and 29, which the bridge delivers. Four seconds make two
# segments.
for profile in "he-aac 4" "he-aac-v2 28"; do
    set -- $profile
    ffmpeg -v error -y \
        -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 4 -map 0:v -map 1:a "${x264[@]}" -c:a aac_at -profile:a "$2" -ac 2 -bitexact -fflags +bitexact "$OUT/$1.mkv"
done
# The other audio codecs the bridge delivers, and AV1 video. ALAC is the last it copies: the
# ones after it are converted to FLAC.
for codec in "flac flac" "eac3 eac3 -b:a 96k" "opus libopus -b:a 32k" "alac alac" \
    "mp3 libmp3lame -b:a 64k" "mp2 mp2 -b:a 64k" "vorbis vorbis -strict -2" "wma wmav2 -b:a 64k"; do
    set -- $codec
    name=$1; shift
    ffmpeg -v error -y \
        -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 4 -map 0:v -map 1:a "${x264[@]}" -c:a "$@" -ac 2 -bitexact -fflags +bitexact "$OUT/$name.mkv"
done
# MP3 at 44.1 kHz, whose frame of 1152 samples is no whole number of the file's milliseconds.
ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=44100" \
    -t 6 -map 0:v -map 1:a "${x264[@]}" -c:a libmp3lame -b:a 64k -ac 2 -bitexact -fflags +bitexact "$OUT/mp3-44k.mkv"
# E-AC-3 of three blocks a frame, 768 samples, which an MP4 sample holds two of. No encoder here
# writes them, so six-block frames are relabeled, with the CRC that guards each frame redone:
# the times are right and the sound is not.
# mkvmerge muxes them, because ffmpeg cannot decode the relabeled frames to find their rate.
# Two-second segments of 125 frames each end on an odd count. The second file stops after 126
# frames: its last pair, frames 124 and 125, starts before the boundary at 2 s and ends after it.
ffmpeg -v error -y -f lavfi -i "sine=frequency=440:sample_rate=48000" -t 12 \
    -c:a eac3 -b:a 96k -ac 2 -bitexact -fflags +bitexact -f eac3 "$OUT/eac3-six-blocks.eac3"
python3 - "$OUT/eac3-six-blocks.eac3" "$OUT/eac3-three-blocks.eac3" "$OUT/eac3-three-blocks-ends-early.eac3" \
    "$OUT/eac3-one-block.eac3" <<'PYTHON'
import sys

def crc16(bytes):
    crc = 0
    for byte in bytes:
        crc ^= byte << 8
        for _ in range(8):
            crc = (crc << 1 ^ 0x8005 if crc & 0x8000 else crc << 1) & 0xFFFF
    return crc

# Each frame relabeled as `code`, and where each one ends.
def relabeled(source, code):
    data = bytearray(source)
    at = 0
    ends = []
    while at < len(data):
        assert data[at:at + 2] == b"\x0b\x77"
        size = (((data[at + 2] & 0x07) << 8 | data[at + 3]) + 1) * 2
        # numblkscod, after fscod in the fifth byte: 0 is one block, 2 three, 3 six.
        data[at + 4] = data[at + 4] & 0xCF | code << 4
        # The last two bytes make the frame after its syncword CRC to zero.
        data[at + size - 2:at + size] = crc16(data[at + 2:at + size - 2]).to_bytes(2, "big")
        at += size
        ends.append(at)
    return data, ends

source = open(sys.argv[1], "rb").read()
three, ends = relabeled(source, 2)
open(sys.argv[2], "wb").write(three)
open(sys.argv[3], "wb").write(three[:ends[125]])
open(sys.argv[4], "wb").write(relabeled(source, 0)[0])
PYTHON
ffmpeg -v error -y -f lavfi -i "testsrc2=size=160x90:rate=24" -t 6 \
    "${x264[@]}" -bitexact -fflags +bitexact "$OUT/eac3-three-blocks-video.mkv"
mkvmerge --quiet --deterministic 0 -o "$OUT/eac3-three-blocks.mkv" \
    "$OUT/eac3-three-blocks-video.mkv" "$OUT/eac3-three-blocks.eac3"
mkvmerge --quiet --deterministic 0 -o "$OUT/eac3-three-blocks-ends-early.mkv" \
    "$OUT/eac3-three-blocks-video.mkv" "$OUT/eac3-three-blocks-ends-early.eac3"
# E-AC-3 of one block a frame, six to an MP4 sample: the same 375 frames, two seconds of them,
# with video of no B-frames, whose keyframe alone is all the file's opening needs of it.
ffmpeg -v error -y -f lavfi -i "testsrc2=size=160x90:rate=24" -t 2 \
    "${x264[@]}" -bf 0 -bitexact -fflags +bitexact "$OUT/eac3-one-block-video.mkv"
mkvmerge --quiet --deterministic 0 -o "$OUT/eac3-one-block.mkv" \
    "$OUT/eac3-one-block-video.mkv" "$OUT/eac3-one-block.eac3"
rm "$OUT/eac3-six-blocks.eac3" "$OUT/eac3-three-blocks.eac3" "$OUT/eac3-three-blocks-ends-early.eac3" \
    "$OUT/eac3-one-block.eac3" "$OUT/eac3-three-blocks-video.mkv" "$OUT/eac3-one-block-video.mkv"
ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 4 -map 0:v -map 1:a -c:v libsvtav1 -preset 10 -g 12 -svtav1-params "lp=1" -pix_fmt yuv420p \
    -c:a aac -b:a 24k -bitexact -fflags +bitexact "$OUT/av1.mkv" 2>/dev/null
# Vorbis as libvorbis encodes it: bursts of noise make it change frame length, which ffmpeg's
# own encoder never does.
ffmpeg -v error -y \
    -f lavfi -i "aevalsrc=exprs='0.125*sin(2*PI*440*t)+0.5*(random(0)-0.5)*gt(mod(t\,0.5)\,0.45)*gt(t\,1)':s=48000:c=stereo" \
    -t 4 -f wav - | oggenc --quiet --quality 3 --serial 1 -o "$OUT/vorbis-bursts.ogg" -
ffmpeg -v error -y -f lavfi -i "testsrc2=size=160x90:rate=24" -i "$OUT/vorbis-bursts.ogg" \
    -t 4 -map 0:v -map 1:a "${x264[@]}" -c:a copy -bitexact -fflags +bitexact "$OUT/vorbis-bursts.mkv"
rm "$OUT/vorbis-bursts.ogg"
# PCM at 8 kHz whose packets change length after the opening: 1024 samples, then 500.
ffmpeg -v error -y -f lavfi -i "sine=frequency=440:sample_rate=8000" -t 1.536 -af asetnsamples=n=1024 \
    -c:a pcm_s16le -ac 1 "$OUT/pcm-uneven-1.mka"
ffmpeg -v error -y -f lavfi -i "sine=frequency=330:sample_rate=8000" -t 3 -af asetnsamples=n=500 \
    -c:a pcm_s16le -ac 1 "$OUT/pcm-uneven-2.mka"
ffmpeg -v error -y -f lavfi -i "testsrc2=size=160x90:rate=24" \
    -f concat -safe 0 -i <(printf "file '%s'\nfile '%s'\n" "$OUT/pcm-uneven-1.mka" "$OUT/pcm-uneven-2.mka") \
    -t 4.5 -map 0:v -map 1:a "${x264[@]}" -c:a copy -bitexact -fflags +bitexact "$OUT/pcm-uneven.mkv"
rm "$OUT/pcm-uneven-1.mka" "$OUT/pcm-uneven-2.mka"
# MP2 with no packets from 1.5 s to 2.7 s, across the join of the first two segments.
ffmpeg -v error -y -i "$OUT/mp2.mkv" -map 0 -c copy -bsf:a "noise=drop='between(pts*tb\,1.5\,2.7)'" \
    -bitexact -fflags +bitexact "$OUT/mp2-hole.mkv"
# Audio the bridge converts, with a different tone in each channel so a test can tell them
# apart. A subwoofer channel gets 60 Hz: DTS keeps nothing above 120 Hz of it. The lossless
# clips come with the hash of their samples as ffmpeg decodes them, 24 bits in the top of 32.
tones() {
    local level=$1 expressions=""; shift
    for hertz in "$@"; do expressions+="${expressions:+|}$level*sin(2*PI*$hertz*t)"; done
    echo "$expressions"
}
lossless() {
    local name=$1 rate=$2 layout=$3 seconds=$4 level=$5 codec=$6; shift 6
    ffmpeg -v error -y \
        -f lavfi -i "testsrc2=size=160x90:rate=24" \
        -f lavfi -i "aevalsrc=exprs='$(tones "$level" "$@")':s=$rate:c=$layout" \
        -t "$seconds" -map 0:v -map 1:a "${x264[@]}" -c:a "$codec" -strict -2 -bitexact -fflags +bitexact "$OUT/$name.tmp.mkv"
    # mkvmerge's layout, which is what a disc's copy has, with the audio 7 ms late, as a track
    # with a delay is. The frame a segment's read starts at then falls half way between two of
    # the container's milliseconds, where its time alone does not say which frame it is.
    mkvmerge --quiet --deterministic 0 -o "$OUT/$name.mkv" --sync 1:7 "$OUT/$name.tmp.mkv"
    rm "$OUT/$name.tmp.mkv"
    ffmpeg -v error -i "$OUT/$name.mkv" -map 0:a:0 -c:a pcm_s32le -f hash -hash sha256 - \
        | cut -d= -f2 | tr -d '\n' > "$OUT/$name.samples.sha256"
}
# TrueHD is 40 samples a frame at 48 kHz, shorter than Matroska's millisecond. Quiet tones keep
# the file small. The Mac's ffmpeg encodes TrueHD up to 5.1, so the 7.1 clip is PCM.
lossless truehd-51 48000 "5.1(side)" 4.5 0.004 truehd 300 400 500 60 600 700
lossless truehd-96k 96000 "5.1(side)" 2.5 0.004 truehd 300 400 500 60 600 700
lossless pcm-71 48000 7.1 2.5 0.125 pcm_s24le 300 400 500 60 600 700 800 900
# Layouts FLAC has no speakers for at their channel count: a subwoofer with no center, and one
# rear speaker.
for clip in "truehd-21 2.1 300 400 60" "truehd-40 4.0 300 400 500 650"; do
    set -- $clip
    name=$1 layout=$2; shift 2
    ffmpeg -v error -y \
        -f lavfi -i "testsrc2=size=160x90:rate=24" \
        -f lavfi -i "aevalsrc=exprs='$(tones 0.004 "$@")':s=48000:c=$layout" \
        -t 2.5 -map 0:v -map 1:a "${x264[@]}" -c:a truehd -strict -2 -bitexact -fflags +bitexact "$OUT/$name.mkv"
done
# HEVC Main 10 with AC-3 5.1 and DTS 5.1, the DTS marked as the default.
ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=160x90:rate=24" \
    -f lavfi -i "aevalsrc=exprs='$(tones 0.125 300 400 500 60 600 700)':s=48000:c=5.1(side)" \
    -t 6 -map 0:v -map 1:a -map 1:a \
    -c:v libx265 -preset veryfast -x265-params "keyint=12:log-level=error" -pix_fmt yuv420p10le -b:v 100k \
    -c:a:0 ac3 -b:a:0 192k -c:a:1 dca -strict -2 -b:a:1 768k \
    -disposition:a:0 0 -disposition:a:1 default -bitexact -fflags +bitexact "$OUT/ac3-dts-51.mkv"
# Four audio tracks, each with its own tone: untitled English AAC at 440 Hz, the file's default
# track in AC-3 5.1 at 880 Hz with a title, DTS at 440 Hz, and untitled FLAC
# at 660 Hz whose language is "ger", the older of the two codes for German, which mkvmerge writes.
ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=160x90:rate=24" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" -f lavfi -i "sine=frequency=880:sample_rate=48000" \
    -f lavfi -i "sine=frequency=660:sample_rate=48000" \
    -t 6 -map 0:v -map 1:a -map 2:a -map 1:a -map 3:a "${x264[@]}" \
    -c:a:0 aac -b:a:0 64k -ac:a:0 2 -c:a:1 ac3 -b:a:1 192k -ac:a:1 6 \
    -c:a:2 dca -strict -2 -ac:a:2 2 -c:a:3 flac -ac:a:3 2 \
    -metadata:s:a:0 language=eng -metadata:s:a:1 language=jpn -metadata:s:a:1 title=Surround \
    -metadata:s:a:2 language=jpn -metadata:s:a:3 language=ger \
    -disposition:a:0 0 -disposition:a:1 default -disposition:a:2 0 -disposition:a:3 0 \
    -bitexact -fflags +bitexact "$OUT/four-audio-tracks.mkv"
# Pixels a third wider than they are tall: 160 by 90 stored, 213 by 90 shown.
ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 2 -map 0:v -map 1:a -vf setsar=4/3 "${x264[@]}" -c:a aac -b:a 24k -bitexact -fflags +bitexact "$OUT/anamorphic.mkv"
ffmpeg -v error -y -i "$OUT/anamorphic.mkv" -c copy -movflags +faststart -bitexact -fflags +bitexact "$OUT/anamorphic.mp4"
# HDR video as its transfer function alone: PQ, which HDR10 and Dolby Vision use, and HLG. The
# picture is the test pattern. The declared function is all a playlist reads.
for range in "pq smpte2084" "hlg arib-std-b67"; do
    set -- $range
    ffmpeg -v error -y \
        -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 2 -map 0:v -map 1:a \
        -c:v libx265 -preset veryfast -pix_fmt yuv420p10le \
        -x265-params "keyint=12:log-level=error:colorprim=bt2020:transfer=$2:colormatrix=bt2020nc" \
        -c:a aac -b:a 24k -bitexact -fflags +bitexact "$OUT/hdr-$1.mkv"
done
# Dolby Vision profile 5. No encoder here writes it, so the record is written by hand: a `dvcC`
# box added to the sample entry of a plain Main 10 MP4, which ffmpeg then carries into Matroska.
# The picture is not Dolby Vision. The record is all the bridge reads.
ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 2 -map 0:v -map 1:a \
    -c:v libx265 -preset veryfast -x265-params "keyint=12:log-level=error" -pix_fmt yuv420p10le -tag:v hvc1 \
    -c:a aac -b:a 24k -bitexact -fflags +bitexact "$OUT/main10.mp4"
python3 - "$OUT/main10.mp4" "$OUT/dolby-vision-5.mp4" <<'PYTHON'
import struct, sys
data = bytearray(open(sys.argv[1], "rb").read())
# Version 1.0, then profile 5, level 6, with an RPU and a base layer and no enhancement layer.
record = bytes([1, 0]) + struct.pack(">H", 5 << 9 | 6 << 3 | 0b101) + bytes(20)
box = struct.pack(">I4s", 8 + len(record), b"dvcC") + record

def child(start, end, kind):
    while start + 8 <= end:
        size, found = struct.unpack_from(">I4s", data, start)
        if found == kind:
            return start, size
        start += size
    raise SystemExit(f"no {kind} box")

# Each box on the way down grows by the new box. ffmpeg writes `moov` after the media, so no
# sample offset moves.
grown, start, end = [], 0, len(data)
for kind, header in ((b"moov", 8), (b"trak", 8), (b"mdia", 8), (b"minf", 8), (b"stbl", 8), (b"stsd", 16), (b"hvc1", 86)):
    at, size = child(start, end, kind)
    grown.append(at)
    start, end = at + header, at + size
for at in grown:
    struct.pack_into(">I", data, at, struct.unpack_from(">I", data, at)[0] + len(box))
data[end:end] = box
open(sys.argv[2], "wb").write(data)
PYTHON
ffmpeg -v error -y -i "$OUT/dolby-vision-5.mp4" -map 0 -c copy -bitexact -fflags +bitexact "$OUT/refused-dolby-vision-5.mkv"
rm "$OUT/main10.mp4" "$OUT/dolby-vision-5.mp4"
# Dolby Vision profile 8.1, over an HDR10 base layer, 8.4, over an HLG one, and 8.2, over an SDR
# one, which Apple's players do not take as Dolby Vision. An RPU is on every frame: AVPlayer shows
# nothing of a stream whose record promises RPUs it does not carry. The colour goes into the
# stream itself, where mkvmerge reads the base layer's kind from.
ffmpeg -v error -y -f lavfi -i "sine=frequency=440:sample_rate=48000" -t 2 -c:a aac -b:a 24k "$OUT/tone.m4a"
# Name, the RPU's profile, then the transfer function and primaries as H.265 numbers them.
for dolby in "8-1 8.1 16 9" "8-4 8.4 18 9" "8-2 8.1 1 1"; do
    set -- $dolby
    printf '{"cm_version": "V40", "length": 48, "profile": "%s", "level6": {"max_display_mastering_luminance": 1000, "min_display_mastering_luminance": 1, "max_content_light_level": 1000, "max_frame_average_light_level": 400}}' "$2" > "$OUT/rpu.json"
    dovi_tool generate -j "$OUT/rpu.json" -o "$OUT/rpu.bin" > /dev/null
    ffmpeg -v error -y -f lavfi -i "testsrc2=size=160x90:rate=24" -t 2 \
        -c:v libx265 -preset veryfast -pix_fmt yuv420p10le -x265-params "keyint=12:log-level=error" \
        -bsf:v "hevc_metadata=colour_primaries=$4:transfer_characteristics=$3:matrix_coefficients=$4" -f hevc "$OUT/base.hevc"
    dovi_tool inject-rpu -i "$OUT/base.hevc" --rpu-in "$OUT/rpu.bin" -o "$OUT/dolby-vision.hevc" > /dev/null
    mkvmerge -q -o "$OUT/dolby-vision-$1.mkv" --default-duration 0:24fps "$OUT/dolby-vision.hevc" "$OUT/tone.m4a"
    rm "$OUT/rpu.json" "$OUT/rpu.bin" "$OUT/base.hevc" "$OUT/dolby-vision.hevc"
done
rm "$OUT/tone.m4a"
clip refused-one-keyframe "${x264[@]}" -g 1000 -c:a aac -b:a 24k
# A live recording: no Cues and no Duration. libavformat still indexes the keyframes it passes
# while opening the file, so the missing length is what gives it away.
clip refused-no-duration "${x264[@]}" -c:a aac -b:a 24k -live 1
# A file whose times start at ten minutes, as a cut from a longer recording does. mkvmerge
# writes Duration as the length (4 s), where ffmpeg writes the last end time.
clip late-start-source "${x264[@]}" -c:a aac -b:a 24k -t 4
mkvmerge --quiet --deterministic 0 -o "$OUT/late-start.mkv" \
    --sync 0:600000 --sync 1:600000 "$OUT/late-start-source.mkv"
rm "$OUT/late-start-source.mkv"

# The streams of h264-ffmpeg.mkv in an MPEG transport stream: no index, H.264 with start codes
# and its parameter sets in the stream, AAC with ADTS headers. Encoded again, not copied from
# the MKV, whose times are rounded to its millisecond.
ffmpeg -v error -y "${noisy_h264[@]}" -t 12 -f mpegts "$OUT/ts-h264.ts"
packet_list ts-h264 ts
# The same video with MP2 audio, as a broadcast recording has it.
ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=160x90:rate=24,noise=alls=40:allf=t" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 12 -map 0:v -map 1:a -c:v libx264 -preset veryfast -bf 2 -g 12 -keyint_min 12 -sc_threshold 0 -b:v 500k -pix_fmt yuv420p \
    -c:a mp2 -b:a 64k -ac 2 -bitexact -fflags +bitexact -f mpegts "$OUT/ts-mp2.ts"
# And as a broadcast has it where one programme gives way to the next: MP2 whose channel count or
# sample rate changes part way. Each part is "rate frames tones", a tone to a channel. A tone is
# at zero where the file's sound starts, whichever part plays it, once the codec's delay of 481
# samples is off. Each part is encoded from twenty frames early and cut, so it starts at full
# level, and each frame has its own time: ffmpeg's reader times the first three after a change
# by the rate before it.
spliced_mp2() {
    local file=$1 start=0 count=0 times="" rate frames tones hertz expressions raw; shift
    raw=$(mktemp)
    for part in "$@"; do
        read -r rate frames tones <<< "$part"
        expressions=""
        for hertz in $tones; do
            expressions+="${expressions:+|}0.25*sin(2*PI*$hertz*(t+$start+(481-20*1152)/$rate))"
        done
        ffmpeg -v error -y -f lavfi -i "aevalsrc=exprs='$expressions':s=$rate" -c:a mp2 -b:a 128k \
            -frames:a $((frames + 30)) -bsf:a "noise=drop='lt(n\,20)+gte(n\,20+$frames)'" -f mp2 - >> "$raw"
        times+="gte(N\,$count)*lt(N\,$((count + frames)))*($start+(N-$count)*1152/$rate)+"
        count=$((count + frames)) start="$start+$frames*1152/$rate"
    done
    ffmpeg -v error -y -f lavfi -i "testsrc2=size=160x90:rate=24" -f mp3 -i "$raw" \
        -t "$(python3 -c "print($start)")" -map 0:v -map 1:a "${x264[@]}" -bf 0 \
        -c:a copy -bsf:a "setts=ts='(${times}0)/TB'" -pes_payload_size 0 \
        -bitexact -fflags +bitexact -f mpegts "$OUT/$file"
    rm "$raw"
}
spliced_mp2 ts-mp2-mono-then-stereo.ts "48000 125 300" "48000 125 400 500"
spliced_mp2 ts-mp2-rate-changes.ts "48000 125 300 400" "44100 98 500" "48000 50 600 700" "44100 49 800 900"
# And as a Blu-ray or a camcorder stores one: four bytes ahead of each 188-byte packet.
ffmpeg -v error -y "${noisy_h264[@]}" -t 4 -f mpegts -mpegts_m2ts_mode 1 "$OUT/m2ts-h264.m2ts"
packet_list m2ts-h264 m2ts
# The streams of frame-numbers-hevc.mkv, x265's open GOP, in a transport stream: each keyframe
# after the first is a CRA picture, with pictures stored after it that display before it.
ffmpeg -v error -y "${numbered_hevc[@]}" -f mpegts "$OUT/ts-hevc-open-gop.ts"
# A transport stream copied from a Matroska file keeps the times the MKV rounded to its
# millisecond.
ffmpeg -v error -y -i "$OUT/frame-numbers-hevc.mkv" -t 6 -map 0 -c copy -bitexact -fflags +bitexact -f mpegts "$OUT/ts-copied-from-mkv.ts"
# Two four-second parts joined into one file, as a downloaded HLS stream is. The video runs
# on. The second part's audio starts 187 and a half frames after the first part's, behind a
# hole: each part's audio is cut at 3.9 s.
part() {
    ffmpeg -v error -y \
        -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor((N+$1)/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
        -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 4 -map 0:v -map 1:a \
        -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p \
        -c:a aac -b:a 24k -ac 1 -af atrim=end=3.9 -bitexact -fflags +bitexact \
        -muxdelay 0 -output_ts_offset "$2" -f mpegts "$OUT/$3"
}
part 0 0 part-0.ts
# The first part's pictures start two frames in, where its decode times start at zero.
part 96 4.083333333 part-1.ts
cat "$OUT/part-0.ts" "$OUT/part-1.ts" > "$OUT/ts-audio-gap.ts"
rm "$OUT/part-0.ts" "$OUT/part-1.ts"
# x264's open GOP: keyframes after the first are I pictures with a recovery point, not IDR.
ffmpeg -v error -y \
    -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 60 -map 0:v -map 1:a \
    -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -x264-params open-gop=1 -pix_fmt yuv420p \
    -c:a aac -b:a 24k -ac 1 -bitexact -fflags +bitexact -f mpegts "$OUT/ts-h264-open-gop.ts"
# A recording cut at picture 48, a keyframe that pictures 46 and 47 are stored after, with a
# subtitle line on picture 72.
work=$(mktemp -d)
printf '1\n00:00:03,000 --> 00:00:04,000\nPicture 72\n' > "$work/line.srt"
ffmpeg -v error -y \
    -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" -i "$work/line.srt" \
    -t 8 -map 0:v -map 1:a -map 2:s \
    -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -x264-params open-gop=1 -pix_fmt yuv420p \
    -c:a aac -b:a 24k -ac 1 -c:s srt -bitexact -fflags +bitexact "$work/whole.mkv"
mkvmerge --quiet --deterministic 0 --split parts:00:00:02-00:00:08 -o "$OUT/numbered-h264-cut-recording.mkv" "$work/whole.mkv"
rm -r "$work"
# Two programs in one transport stream, as a recording of a whole multiplex has: the second
# program's audio is AC-3 at 880 Hz and is not the first program's to play.
ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=880:sample_rate=48000" \
    -t 4 -map 0:v -map 1:a -map 2:v -map 3:a \
    "${x264[@]}" -c:a:0 aac -b:a:0 24k -c:a:1 ac3 -b:a:1 64k \
    -program title=first:st=0:st=1 -program title=second:st=2:st=3 \
    -bitexact -fflags +bitexact -f mpegts "$OUT/ts-two-programs.ts"
# A transport stream's clock is 33 bits of 90 kHz and wraps after 95,443.7 s. This one starts
# 2.3 s before that, so libavformat times its start below zero.
ffmpeg -v error -y -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 4 -map 0:v -map 1:a "${x264[@]}" -bf 2 -keyint_min 12 -sc_threshold 0 -c:a aac -b:a 24k \
    -bitexact -fflags +bitexact -output_ts_offset 95440 -f mpegts "$OUT/ts-clock-wraps.ts"
# AAC at 44.1 kHz: a frame is 2089.8 ticks of the 90 kHz clock, so each is timed up to a tick
# off where it plays.
ffmpeg -v error -y -f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=44100" \
    -t 4 -map 0:v -map 1:a "${x264[@]}" -c:a aac -b:a 24k \
    -bitexact -fflags +bitexact -f mpegts "$OUT/ts-aac-44100.ts"
# One video and one audio stream, as FLV holds, with the noise of h264-ffmpeg.mkv.
noisy_pair=(
    -f lavfi -i "testsrc2=size=160x90:rate=24,noise=alls=40:allf=t"
    -f lavfi -i "sine=frequency=440:sample_rate=48000"
    -t 12 -map 0:v -map 1:a
    -c:v libx264 -preset veryfast -g 12 -keyint_min 12 -sc_threshold 0 -b:v 500k -pix_fmt yuv420p
    -bitexact -fflags +bitexact
)
# FLV: no index, H.264 and AAC in the form an MP4 holds them.
ffmpeg -v error -y "${noisy_pair[@]}" -bf 2 -c:a aac -b:a 32k -ac 2 "$OUT/flv-h264.flv"
packet_list flv-h264 flv
# AVI: an index of every frame, H.264 with start codes, and no presentation times. Without
# B-frames a picture shows when it is decoded.
ffmpeg -v error -y "${noisy_pair[@]}" -bf 0 -c:a ac3 -b:a 64k -ac 2 "$OUT/avi-h264.avi"
packet_list avi-h264 avi
# ASF: no index libavformat lists, times in milliseconds, and decode times only for H.264.
ffmpeg -v error -y "${noisy_pair[@]}" -bf 0 -c:a ac3 -b:a 64k -ac 2 "$OUT/asf-h264.asf"
packet_list asf-h264 asf
# MP4: an index of every sample that gives each its decode time, show times stored as offsets
# from those, and an edit list that starts the picture at zero, as ffmpeg writes them.
ffmpeg -v error -y "${noisy_pair[@]}" -bf 2 -c:a aac -b:a 32k -ac 2 "$OUT/mp4-h264.mp4"
packet_list mp4-h264 mp4
short=(-f lavfi -i "testsrc2=size=160x90:rate=24" -f lavfi -i "sine=frequency=440:sample_rate=48000" -t 2 -map 0:v -map 1:a)
# Ogg, a container the bridge has no rules for, with video it could otherwise convert.
ffmpeg -v error -y "${short[@]}" -c:v libvpx -b:v 100k -deadline realtime -c:a vorbis -strict experimental -ac 2 \
    -bitexact -fflags +bitexact "$OUT/ogg-vp8.ogg"
# Clips for converted video: the numbered picture in codecs no Apple decoder takes, or takes on
# some devices only. Twelve seconds with a keyframe every two make six segments.
numbered() {
    local file=$1 seconds=$2; shift 2
    ffmpeg -v error -y \
        -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
        -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t "$seconds" -map 0:v -map 1:a -c:a aac -b:a 24k -ac 1 "$@" -bitexact -fflags +bitexact "$OUT/$file"
}
# A minute, for a seek past what a player buffered.
numbered numbered-av1.mkv 60 -c:v libsvtav1 -preset 10 -g 48 -svtav1-params "lp=1:keyint=48:scd=0" -pix_fmt yuv420p10le 2>/dev/null
# One flat colour with no color tag, on either side of the size where AVFoundation's assumption
# changes from BT.601 to BT.709.
for size in 704x576 720x480 576x720; do
    ffmpeg -v error -y -f lavfi -i "color=black:size=$size:rate=24,format=yuv420p,geq=lum=120:cb=90:cr=60" -t 1 \
        -c:v libx264 -preset veryfast -bitexact -fflags +bitexact "$OUT/untagged-$size.mp4"
done
# MPEG-2 as its encoder writes it: every group of pictures open, so the two pictures shown
# before each keyframe are stored after it and need the group before to decode.
numbered numbered-mpeg2-open-gop.ts 60 -c:v mpeg2video -bf 2 -g 48 -sc_threshold 0 -b:v 60k -pix_fmt yuv420p -muxrate 0 -f mpegts
# A keyframe every ten seconds, and MP2 audio, which the bridge converts: an audio segment
# whose read could start a whole span early.
numbered numbered-mp2-long-gop.ts 60 -c:v libx264 -preset veryfast -bf 2 -g 240 -keyint_min 240 -sc_threshold 0 -pix_fmt yuv420p \
    -c:a mp2 -b:a 32k -ac 1 -muxrate 0 -f mpegts
numbered numbered-vp9.mkv 12 -c:v libvpx-vp9 -g 48 -keyint_min 48 -b:v 100k -deadline realtime -pix_fmt yuv420p
numbered numbered-vp8.mkv 12 -c:v libvpx -g 48 -keyint_min 48 -b:v 100k -deadline realtime -auto-alt-ref 0 -pix_fmt yuv420p
numbered numbered-mpeg4.mkv 12 -c:v mpeg4 -bf 2 -g 48 -sc_threshold 0 -b:v 100k
numbered numbered-wmv2.mkv 12 -c:v wmv2 -g 48 -sc_threshold 0 -b:v 100k
numbered numbered-h264-high10.mkv 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p10le
numbered numbered-h264-422.mkv 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv422p
numbered numbered-flv1.flv 12 -c:v flv -g 48 -sc_threshold 0 -b:v 100k -ar 44100
# MPEG-4 part 2 is what an old AVI holds. Without B-frames a picture shows when it is decoded,
# which is the only time an AVI gives it. AC-3, because the AVI muxer puts an empty picture
# after the first to make up for an MP3 encoder's delay, and every later one is a frame late.
numbered numbered-mpeg4.avi 12 -c:v mpeg4 -bf 0 -g 48 -sc_threshold 0 -b:v 100k -c:a ac3 -b:a 64k
# An MPEG program stream, as a DVD's VOB is. At a constant 800 kbit/s each picture starts a PES
# packet of its own and so has a time, as in real files; at the encoder's own low rate a third
# of them have none.
numbered numbered-mpeg2.mpg 12 -c:v mpeg2video -bf 2 -g 48 -sc_threshold 0 -b:v 800k -minrate 800k -maxrate 800k -bufsize 200k -pix_fmt yuv420p -c:a ac3 -b:a 64k -ac 2 -f vob
# H.264 in a program stream, each picture with a time of its own as above.
numbered numbered-h264.mpg 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -b:v 600k -minrate 600k -maxrate 600k -bufsize 150k -x264-params nal-hrd=cbr -c:a mp2 -b:a 64k -f vob
# AC-3 in a program stream, a minute long, for a seek past what a player buffered. 9 of its
# 1,876 frames start in one PES packet and end in the next, and libavformat gives each the next
# one's time. At a constant rate each picture has a time, down to 100 kbit/s.
h264_ac3=(-c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -b:v 100k -minrate 100k -maxrate 100k -bufsize 50k -x264-params nal-hrd=cbr -c:a ac3 -b:a 64k -ac 2)
numbered numbered-h264-ac3.mpg 60 "${h264_ac3[@]}" -f vob
packet_list numbered-h264-ac3 mpg
# The same clip in the other containers that hold H.264 and AC-3. An AVI and an ASF give each
# packet only the time it is decoded, and its B-frames are stored out of the order they show in.
numbered numbered-h264-ac3.mkv 60 "${h264_ac3[@]}"
numbered numbered-h264-ac3.ts 60 "${h264_ac3[@]}" -muxrate 0 -f mpegts
numbered numbered-h264-ac3.avi 60 "${h264_ac3[@]}"
numbered numbered-h264-ac3.asf 60 "${h264_ac3[@]}"
# HEVC with B-frames in an AVI, under the tag other muxers give it: ffmpeg's own writes none.
# Closed groups of pictures: an AVI's index gives a keyframe the time it is decoded, and where
# pictures stored after a keyframe show before it, that is not the time it shows.
numbered numbered-hevc-b.avi 12 -c:v libx265 -preset veryfast -x265-params "keyint=48:min-keyint=48:scenecut=0:bframes=2:open-gop=0:log-level=error" -pix_fmt yuv420p -tag:v HEVC -c:a ac3 -b:a 64k -ac 2
# A program stream whose second audio stream plays from 20 s to 24 s only, so libavformat finds
# it neither at open nor at the end, as a DVD's subtitles are. Three files joined byte for byte,
# as a DVD's VOBs are. The first is delayed 0.583 s and the others are moved by as much, so the
# times run on across each join, and each one's audio ends with its video.
late_part() {
    local file=$1 start=$2 seconds=$3 streams=$4
    local audio offset=0 extra=() maps=(-map 0:v -map 1:a)
    audio=$(echo "$seconds - 0.03" | bc)
    [ "$start" != 0 ] && offset=$(echo "$start + 0.583333" | bc)
    if [ "$streams" = 2 ]; then
        extra=(-f lavfi -i "sine=frequency=880:sample_rate=48000:duration=$audio")
        maps+=(-map 2:a)
    fi
    ffmpeg -v error -y \
        -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor((N+$((start * 24)))/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
        -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=$audio" ${extra[@]+"${extra[@]}"} \
        -t "$seconds" "${maps[@]}" -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p \
        -b:v 100k -minrate 100k -maxrate 100k -bufsize 50k -x264-params nal-hrd=cbr -c:a ac3 -b:a 64k -ac 2 \
        -output_ts_offset "$offset" -f vob -bitexact -fflags +bitexact "$file"
}
late_parts=$(mktemp -d)
late_part "$late_parts/1.mpg" 0 20 1
late_part "$late_parts/2.mpg" 20 4 2
late_part "$late_parts/3.mpg" 24 16 1
cat "$late_parts/1.mpg" "$late_parts/2.mpg" "$late_parts/3.mpg" > "$OUT/numbered-h264-late-audio.mpg"
rm -r "$late_parts"
# Sixteen seconds with a keyframe every half second, enough to be sampled for its keyframes.
numbered numbered-mpeg2-mp2.mpg 16 -c:v mpeg2video -bf 2 -g 12 -b:v 800k -minrate 800k -maxrate 800k -bufsize 200k -pix_fmt yuv420p -c:a mp2 -b:a 64k -f vob
# MPEG-4 with B-pictures where the container stores decode times only, as DivX and Xvid are in
# an AVI. Closed groups of pictures, as those encoders write. The AVI is a minute long, for a
# seek past what a player buffered, with its keyframes forced: -g 48 with B-pictures puts one
# every 46 pictures.
numbered numbered-mpeg4-b.avi 60 -c:v mpeg4 -bf 2 -flags +cgop -g 480 -force_key_frames 'expr:eq(mod(n,48),0)' -sc_threshold 1000000000 -b:v 100k -c:a ac3 -b:a 64k -ac 2
# Files with no audio stream, a minute long: H.264 that is copied, and MPEG-4 with B-pictures in
# an AVI that is converted.
numbered numbered-h264-silent.mkv 60 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -an
numbered numbered-mpeg4-silent.avi 60 -c:v mpeg4 -bf 2 -flags +cgop -g 480 -force_key_frames 'expr:eq(mod(n,48),0)' -sc_threshold 1000000000 -b:v 100k -an
# MP4s AVPlayer cannot play as they are: DTS audio, AV1 and 10-bit H.264 for a device with no
# decoder for them, and HEVC under `hev1`, whose parameter sets AVPlayer looks for in the samples.
numbered numbered-h264-dts.mp4 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -c:a dca -strict experimental -b:a 768k -ac 2
# The same with no B-pictures, so its packets show at the times they are decoded.
numbered numbered-h264-dts-no-b.mp4 12 -c:v libx264 -preset veryfast -bf 0 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -c:a dca -strict experimental -b:a 768k -ac 2
numbered numbered-av1.mp4 12 -c:v libsvtav1 -preset 10 -g 48 -svtav1-params "lp=1:keyint=48:scd=0" -pix_fmt yuv420p10le 2>/dev/null
numbered numbered-h264-high10.mp4 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p10le
# 4:2:2, as cameras record it. No device decodes it in H.264, and AVPlayer is handed it in HEVC.
numbered numbered-h264-422.mp4 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv422p
numbered numbered-hevc-422.mp4 12 -c:v libx265 -preset veryfast -x265-params "keyint=48:min-keyint=48:scenecut=0:log-level=error" -pix_fmt yuv422p10le -tag:v hvc1
numbered numbered-hevc-hev1.mp4 12 -c:v libx265 -preset veryfast -x265-params "keyint=48:min-keyint=48:scenecut=0:log-level=error" -pix_fmt yuv420p -tag:v hev1
# B-frames whose show times were written as their decode times, so they show in the order
# they decode, as a real file's do. A minute, for a seek past what a player buffered.
numbered numbered-h264-no-show-times.mp4 60 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -bsf:v "setts=ts=DTS-STARTDTS"
# The same fault in a file joined from two encodes, as a real file is: six seconds with one
# B-frame between references, then six with three, the middle one a reference, so a picture is
# stored two places ahead. The header and the parameter sets beside the first three keyframes say
# one, and the sets beside the last three say two.
half() {
    local file=$1; shift
    ffmpeg -v error -y \
        -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
        "$@" -c:v libx264 -preset veryfast -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p \
        -bsf:v dump_extra=freq=keyframe -bitexact -fflags +bitexact -f h264 "$OUT/$file"
}
half shallow.h264 -t 6 -x264-params "bframes=1:b-adapt=0"
half deep.h264 -ss 6 -t 6 -x264-params "bframes=3:b-adapt=0:b-pyramid=normal:ref=3"
cat "$OUT/shallow.h264" "$OUT/deep.h264" > "$OUT/joined.h264"
ffmpeg -v error -y -framerate 24 -i "$OUT/joined.h264" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 12 -map 0:v -map 1:a -c:v copy -bsf:v "setts=ts=N*50000" -video_track_timescale 12288 -c:a aac -b:a 24k -ac 1 \
    -bitexact -fflags +bitexact "$OUT/numbered-h264-understated-reorder-depth.mp4"
rm "$OUT/shallow.h264" "$OUT/deep.h264" "$OUT/joined.h264"
# The same fault with pictures spaced unevenly, as a real file's are: the first lasts 3,749 ticks
# of 90,000 and the others 3,750, so the next one lasts longer than the first. One B-frame
# between references: each is stored one place after where it shows, the whole reorder depth.
numbered numbered-h264-even-ticks.mp4 12 -c:v libx264 -preset veryfast -bf 1 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -video_track_timescale 90000
ffmpeg -v error -y -i "$OUT/numbered-h264-even-ticks.mp4" -c copy -bsf:v "setts=ts=N*3750-gt(N\,0)" -video_track_timescale 90000 \
    -bitexact -fflags +bitexact "$OUT/numbered-h264-uneven-no-show-times.mp4"
rm "$OUT/numbered-h264-even-ticks.mp4"
# The same file with two stretches of zeros where an unfinished download never wrote: from 5 s
# to 7 s, which takes the keyframe at 6 s with it, and from 11 s to the last sample. The player
# scenarios play the same file.
python3 - "$OUT/numbered-h264-uneven-no-show-times.mp4" "$OUT/numbered-h264-empty-stretches.mp4" <<'PYTHON'
import json, subprocess, sys
source, target = sys.argv[1], sys.argv[2]
packets = json.loads(subprocess.run(
    ["ffprobe", "-v", "error", "-show_entries", "packet=stream_index,pts_time,pos,size", "-of", "json", source],
    capture_output=True, check=True).stdout)["packets"]
video = [packet for packet in packets if packet["stream_index"] == 0]
def place(seconds):
    return next(int(packet["pos"]) for packet in video if float(packet["pts_time"]) >= seconds - 0.001)
end = max(int(packet["pos"]) + int(packet["size"]) for packet in packets)
data = bytearray(open(source, "rb").read())
for first, last in ((place(5), place(7)), (place(11), end)):
    data[first:last] = bytes(last - first)
open(target, "wb").write(data)
PYTHON
cp "$OUT/numbered-h264-empty-stretches.mp4" "${OUT%/Packages/*}/Packages/ParallaxFeatures/Tests/ParallaxFeaturesTests/Fixtures/"
# A real file's damage, in one MP4 with a keyframe every four seconds. The decode times stall in
# the first two seconds, where no picture after the first has a length, and three show times
# there are the one before's. From there on the show times follow the decode order, two seconds
# after the decode times: further than the next keyframe is. And the index lists as a keyframe the P-picture two seconds in,
# which libavformat reads as none.
numbered numbered-h264-timed.mp4 12 -c:v libx264 -preset veryfast -bf 2 -g 96 -keyint_min 96 -sc_threshold 0 -pix_fmt yuv420p -video_track_timescale 90000
python3 - "$OUT/numbered-h264-timed.mp4" "$OUT/numbered-h264-stalled-decode-times.mp4" <<'PYTHON'
import struct, sys
source, target = sys.argv[1], sys.argv[2]
data = open(source, "rb").read()
CONTAINERS = {b"moov", b"trak", b"mdia", b"minf", b"stbl"}

def boxes(blob):
    at = 0
    while at < len(blob):
        size, kind = struct.unpack(">I4s", blob[at:at + 8])
        yield kind, blob[at + 8:at + size]
        at += size

def box(kind, body):
    return struct.pack(">I4s", len(body) + 8, kind) + body

def runs(values, form):
    packed = []
    for value in values:
        if packed and packed[-1][1] == value:
            packed[-1][0] += 1
        else:
            packed.append([1, value])
    return struct.pack(">II", 0, len(packed)) + b"".join(struct.pack(form, count, value) for count, value in packed)

def unpacked(body, form):
    count = struct.unpack(">I", body[4:8])[0]
    return [value for at in range(count) for run, value in [struct.unpack(form, body[8 + 8 * at:16 + 8 * at])] for _ in range(run)]

def video(tables):
    lengths, offsets = unpacked(tables[b"stts"], ">II"), unpacked(tables[b"ctts"], ">Ii")
    decodes = [sum(lengths[:at]) for at in range(len(lengths))]
    shows = [decode + offset for decode, offset in zip(decodes, offsets)]
    length, first = lengths[0], 49
    order = sorted(range(first), key=lambda at: shows[at])
    stored = list(shows)
    # The picture that shows 8th is stored with the 7th's time, and the 21st and 22nd with the
    # 20th's and 21st's: a time twice, then none where the next belongs.
    for rank in (7, 20, 21):
        stored[order[rank]] = shows[order[rank - 1]]
    for at in range(first, len(shows)):
        stored[at] = min(shows[first:]) + (at - first) * length
    lengths = [0 if 0 < at < first else length for at in range(len(lengths))]
    decodes = [sum(lengths[:at]) for at in range(len(lengths))]
    assert all(show >= decode for show, decode in zip(stored, decodes))
    count = struct.unpack(">I", tables[b"stss"][4:8])[0]
    sync = sorted(set(struct.unpack(">%dI" % count, tables[b"stss"][8:8 + 4 * count])) | {50})
    return {
        b"stts": runs(lengths, ">II"),
        b"ctts": runs([show - decode for show, decode in zip(stored, decodes)], ">Ii"),
        b"stss": struct.pack(">II%dI" % len(sync), 0, len(sync), *sync),
    }

def rebuilt(blob, changed=None, isVideo=False):
    out = b""
    children = list(boxes(blob))
    if any(kind == b"mdia" for kind, _ in children):
        isVideo = b"vide" in next(body for kind, body in children if kind == b"mdia")[:200]
    if any(kind == b"stts" for kind, _ in children) and isVideo:
        changed = video(dict(children))
    for kind, body in children:
        if kind == b"edts" and isVideo:
            continue
        if changed and kind in changed:
            out += box(kind, changed[kind])
        elif kind in CONTAINERS:
            out += box(kind, rebuilt(body, changed, isVideo))
        else:
            out += box(kind, body)
    return out

out = b""
for kind, body in boxes(data):
    out += box(kind, rebuilt(body) if kind == b"moov" else body)
open(target, "wb").write(out)
PYTHON
rm "$OUT/numbered-h264-timed.mp4"
# Fragmented, as a live recorder writes it: a moov with empty sample tables, then a fragment
# for each keyframe's group of pictures, its samples' times in its own `trun`. Then the same with
# the show times written as decode times, and again with each fragment's data counted from an
# explicit base offset.
numbered numbered-h264-fragmented.mp4 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -movflags +frag_keyframe+empty_moov+default_base_moof
numbered numbered-h264-fragmented-no-show-times.mp4 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -bsf:v "setts=ts=DTS-STARTDTS" -movflags +frag_keyframe+empty_moov+default_base_moof
numbered numbered-h264-fragmented-base-offset-no-show-times.mp4 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -bsf:v "setts=ts=DTS-STARTDTS" -movflags +frag_keyframe+empty_moov
# The same again with each sample's duration left to the moov's `trex`, which a fragmenter that
# writes only what differs from the defaults does: no `trun` or `tfhd` in it gives one.
python3 - "$OUT/numbered-h264-fragmented-no-show-times.mp4" "$OUT/numbered-h264-fragmented-trex-durations-no-show-times.mp4" <<'PYTHON'
import struct, sys
source, target = sys.argv[1], sys.argv[2]
data = open(source, "rb").read()

def boxes(buf, start, end):
    at = start
    while at + 8 <= end:
        size, kind = struct.unpack(">I4s", buf[at:at + 8])
        yield kind.decode(), buf[at + 8:at + size]
        at += size

def box(kind, body):
    return struct.pack(">I4s", len(body) + 8, kind.encode()) + body

durations = {}

def traf(body):
    out, removed = b"", 0
    for kind, content in boxes(body, 0, len(body)):
        if kind == "tfhd":
            flags, track = struct.unpack(">II", content[:8])
            at = 8 + (8 if flags & 1 else 0) + (4 if flags & 2 else 0)
            if flags & 8:
                durations[track] = struct.unpack(">I", content[at:at + 4])[0]
                content = struct.pack(">I", flags & ~8) + content[4:at] + content[at + 4:]
        elif kind == "trun":
            flags, count = struct.unpack(">II", content[:8])
            head = 8 + (4 if flags & 1 else 0) + (4 if flags & 4 else 0)
            fields = [bit for bit in (0x100, 0x200, 0x400, 0x800) if flags & bit]
            rows = [content[head + i * 4 * len(fields):head + (i + 1) * 4 * len(fields)] for i in range(count)]
            if flags & 0x100:
                rows = [row[4:] for row in rows]
                flags &= ~0x100
            content = struct.pack(">II", flags, count) + content[8:head] + b"".join(rows)
        out += box(kind, content)
    return out

def moof(body):
    rebuilt = b"".join(box(kind, traf(content) if kind == "traf" else content) for kind, content in boxes(body, 0, len(body)))
    shrink = len(body) - len(rebuilt)
    # Each trun's data offset counts from the moof's start, and the moof is shorter now.
    out = b""
    for kind, content in boxes(rebuilt, 0, len(rebuilt)):
        if kind == "traf":
            inner = b""
            for k, c in boxes(content, 0, len(content)):
                if k == "trun" and struct.unpack(">I", c[:4])[0] & 1:
                    c = c[:8] + struct.pack(">i", struct.unpack(">i", c[8:12])[0] - shrink) + c[12:]
                inner += box(k, c)
            content = inner
        out += box(kind, content)
    return out

fragments = b"".join(
    box(kind, moof(content) if kind == "moof" else content)
    for kind, content in boxes(data, 0, len(data)) if kind in ("moof", "mdat"))

def moov(body):
    out = b""
    for kind, content in boxes(body, 0, len(body)):
        if kind == "mvex":
            inner = b""
            for k, c in boxes(content, 0, len(content)):
                if k == "trex":
                    track = struct.unpack(">I", c[4:8])[0]
                    c = c[:12] + struct.pack(">I", durations[track]) + c[16:]
                inner += box(k, c)
            content = inner
        out += box(kind, content)
    return out

head = b"".join(box(kind, moov(content) if kind == "moov" else content)
                for kind, content in boxes(data, 0, len(data)) if kind in ("ftyp", "moov"))
# The mfra's offsets point at moofs that moved; a recorder's file has none.
open(target, "wb").write(head + fragments)
PYTHON
# Show times a constant two pictures after decode times, in decode order, with audio the bridge
# would convert.
numbered numbered-h264-dts-flat-show-times.mp4 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -bsf:v "setts=pts=DTS+2*DURATION" -c:a dca -strict experimental -b:a 768k -ac 2
numbered numbered-mpeg4-b.asf 12 -c:v mpeg4 -bf 2 -flags +cgop -g 48 -sc_threshold 1000000000 -b:v 200k -c:a wmav2 -b:a 32k -ac 2
# WMV with WMA is what an ASF holds.
numbered numbered-wmv2.asf 12 -c:v wmv2 -g 48 -sc_threshold 0 -b:v 100k -c:a wmav2 -b:a 32k -ac 2
# RealVideo 2 and AC-3 in RealMedia, then laid out as RealProducer lays a file out. ffmpeg's
# muxer gives each picture a packet of its own and writes no index. A real file packs small
# pictures into one packet, which leaves libavformat's reader inside a packet when a read stops,
# and ends with an index of each stream: the video's keyframes, and the places a read of the
# audio can start. RealVideo 2 takes sizes that are multiples of four.
numbered numbered-rv20.rm 12 -vf pad=160:92 -c:v rv20 -g 48 -sc_threshold 0 -qscale:v 1 -mbd rd -c:a ac3 -b:a 64k -ac 2
python3 - "$OUT/numbered-rv20.rm" "$OUT/numbered-rv20-audio-ahead.rm" <<'PYTHON'
import struct, sys

path = sys.argv[1]
data = open(path, "rb").read()
chunks, at = {}, 0
while at + 8 <= len(data):
    tag, size = data[at:at + 4], struct.unpack(">I", data[at + 4:at + 8])[0]
    chunks.setdefault(tag, []).append(at)
    if tag == b"DATA":
        break
    at += size
streams = {struct.unpack(">H", data[m + 10:m + 12])[0]: b"video/" in data[m:m + 120] for m in chunks[b"MDPR"]}
video = next(number for number, is_video in streams.items() if is_video)
start = chunks[b"DATA"][0]

packets, at = [], start + 18
while at + 12 <= len(data):
    _, length, stream, time, _, flags = struct.unpack(">HHHIBB", data[at:at + 12])
    packets.append((stream, time, flags, data[at + 12:at + length]))
    at += length

def number(value):
    return struct.pack(">H", value | 0x4000) if value < 0x4000 else struct.pack(">I", value)

# A picture that shares its packet: no sequence byte, then its length, its own time and its
# number. Alone in a packet it has a sequence byte, and its length twice.
def shared(time, payload):
    at = 2
    for _ in range(2):
        at += 2 if payload[at] & 0x40 else 4
    return bytes([0xC0]) + number(len(payload) - at - 1) + number(time) + payload[at:]

def packet(stream, time, flags, payload):
    return struct.pack(">HHHIBB", 0, 12 + len(payload), stream, time, 0, flags) + payload

# The file with its pictures three to a packet, a keyframe the first of its packet, so a read
# that ends at a keyframe ends inside a packet. Audio stored between the three goes ahead of
# them. The index lists each of `listed`: the video's keyframes, and every sixteenth packet of
# another stream.
def laid_out(packets, listed):
    body, index, held, audio_packets = b"", {stream: [] for stream in listed}, [], 0
    def flush():
        nonlocal body, held
        if held:
            time, flags, _ = held[0]
            if flags & 2:
                index[video].append((time, start + 18 + len(body)))
            body += packet(video, time, flags, b"".join(shared(time, payload) for time, _, payload in held))
            held = []
    for stream, time, flags, payload in packets:
        if stream == video:
            if flags & 2 or len(held) == 3:
                flush()
            held.append((time, flags, payload))
            continue
        if stream in index and audio_packets % 16 == 0:
            index[stream].append((time, start + 18 + len(body)))
        audio_packets += 1
        body += packet(stream, time, flags, payload)
    flush()

    at, count = 0, 0
    while at < len(body):
        at += struct.unpack(">H", body[at + 2:at + 4])[0]
        count += 1
    head = bytearray(data[:start])
    prop = chunks[b"PROP"][0]
    head[prop + 26:prop + 30] = struct.pack(">I", count)
    head[prop + 38:prop + 42] = struct.pack(">I", start + 18 + len(body))
    out = bytes(head) + struct.pack(">4sIHII", b"DATA", 18 + len(body), 0, count, 0) + body
    # Each index gives the place of the next, and the last gives none.
    for place, stream in enumerate(listed):
        size = 20 + 14 * len(index[stream])
        following = len(out) + size if place + 1 < len(listed) else 0
        out += struct.pack(">4sIHIHI", b"INDX", size, 0, len(index[stream]), stream, following)
        out += b"".join(struct.pack(">HIII", 0, time, position, 0) for time, position in index[stream])
    return out

open(path, "wb").write(laid_out(packets, sorted(streams)))
# The same file from a writer that lists only the keyframes and stores the audio 2.5 s ahead of
# the pictures it plays with, more than the 2 s between keyframes.
ahead = sorted(packets, key=lambda p: p[1] if p[0] == video else p[1] - 2500)
open(sys.argv[2], "wb").write(laid_out(ahead, [video]))
PYTHON
# Audio a recorder started 0.3 s after the picture, in codecs the bridge copies: pictures 0 to 7
# come before the first sound.
late_audio() {
    local file=$1; shift
    ffmpeg -v error -y \
        -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
        -itsoffset 0.3 -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 12 -map 0:v -map 1:a -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p \
        "$@" -bitexact -fflags +bitexact "$OUT/$file"
}
late_audio numbered-h264-late-aac.mkv -c:a aac -b:a 24k -ac 1
late_audio numbered-h264-late-eac3.mkv -c:a eac3 -b:a 96k -ac 2
late_audio numbered-h264-late-aac.ts -c:a aac -b:a 24k -ac 1 -muxrate 0 -f mpegts
late_audio numbered-h264-late-ac3.mpg -b:v 600k -minrate 600k -maxrate 600k -bufsize 150k -x264-params nal-hrd=cbr -c:a ac3 -b:a 64k -ac 2 -f vob
late_audio numbered-h264-late-flac.mkv -c:a flac -ac 2
late_audio numbered-h264-late-flac-24-bit.mkv -c:a flac -sample_fmt s32 -ac 2
late_audio numbered-h264-late-alac.mkv -c:a alac -ac 2
# No B-frames, so no decode lead moves the file's start: 4096-sample ALAC frames back from the
# first sound reach before zero.
late_audio numbered-h264-late-alac-no-b.mkv -bf 0 -c:a alac -ac 2
late_audio numbered-h264-late-opus.mkv -c:a libopus -b:a 64k -ac 2
# Opus in 5.1 is four Opus streams in each packet, two of them stereo.
late_audio numbered-h264-late-opus-surround.mkv -c:a libopus -b:a 128k -ac 6 -mapping_family 1
# HE-AAC, whose frames are AAC-LC at half the rate with the higher band coded on top, and HE-AAC
# v2, which codes stereo as mono with how to spread it. AudioToolbox's encoder writes both.
late_audio numbered-h264-late-he-aac.mkv -c:a aac_at -profile:a 4 -b:a 32k -ac 2
late_audio numbered-h264-late-he-aac-v2.mkv -c:a aac_at -profile:a 28 -b:a 24k -ac 2
late_audio numbered-h264-late-he-aac.ts -c:a aac_at -profile:a 4 -b:a 32k -ac 2 -muxrate 0 -f mpegts
# The numbered picture over silence, with a 10 ms burst of 1 kHz centred on pictures 60 and
# 204, in audio the bridge converts: where the bursts land against the pictures shows whether
# converted audio kept its place.
clicks() {
    local file=$1; shift
    ffmpeg -v error -y \
        -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
        -f lavfi -i "aevalsrc=exprs='0.5*sin(2*PI*1000*t)*(between(t\,2.495\,2.505)+between(t\,8.495\,8.505))':s=48000:c=mono" \
        -t 12 -map 0:v -map 1:a "$@" -ac 2 -bitexact -fflags +bitexact "$OUT/$file"
}
clicks numbered-clicks-wmv2.asf -c:v wmv2 -g 48 -sc_threshold 0 -b:v 100k -c:a wmav2 -b:a 32k
clicks numbered-clicks-wma.mkv -c:v libx264 -preset veryfast -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -c:a wmav2 -b:a 64k
clicks numbered-clicks-mp3.mkv -c:v libx264 -preset veryfast -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p -c:a libmp3lame -b:a 64k
# Video stored as fields: fifty numbered pictures a second woven into 25 frames, the even
# picture on the top field. Each field keeps its own number on its own rows. Both encoders code
# fields only at a height that divides by 32 (MPEG-2) or four (x264).
fields() {
    local file=$1; shift
    ffmpeg -v error -y \
        -f lavfi -i "color=black:size=160x96:rate=50,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
        -f lavfi -i "sine=frequency=440:sample_rate=48000" \
        -t 12 -map 0:v -map 1:a -vf "tinterlace=interleave_top,fieldorder=tff" -flags +ilme+ildct -bf 2 -g 24 -sc_threshold 0 \
        -pix_fmt yuv420p "$@" -c:a aac -b:a 24k -ac 1 -bitexact -fflags +bitexact "$OUT/$file"
}
fields numbered-interlaced-mpeg2.ts -c:v mpeg2video -b:v 150k -muxrate 0
fields numbered-interlaced-h264.ts -c:v libx264 -preset veryfast -x264-params tff=1:open-gop=1 -keyint_min 24
fields numbered-interlaced-h264.mp4 -c:v libx264 -preset veryfast -x264-params tff=1:open-gop=1 -keyint_min 24
# The same video with no sound, in a container that declares fifty a second, the rate of its fields.
ffmpeg -v error -y -i "$OUT/numbered-interlaced-h264.mp4" -map 0:v -c copy -r 50 -bitexact -fflags +bitexact \
    "$OUT/numbered-interlaced-declared-as-fields.mkv"
# The numbered picture in HDR, its squares at the level SDR white is shown at: 203 nits in PQ,
# code 576 of 1023, and three quarters of the signal in HLG, code 721. A minute long, so the
# picture 5% in has squares lit.
hdr_numbered() {
    local file=$1 transfer=$2 white=$3
    ffmpeg -v error -y \
        -f lavfi -i "color=black:size=160x90:rate=24,format=yuv420p10le,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,$white\,64)':cb=512:cr=512" \
        -t 60 -c:v libx265 -preset veryfast -pix_fmt yuv420p10le \
        -x265-params "keyint=48:min-keyint=48:scenecut=0:log-level=error:colorprim=bt2020:transfer=$transfer:colormatrix=bt2020nc" \
        -color_primaries bt2020 -color_trc "$transfer" -colorspace bt2020nc \
        -bitexact -fflags +bitexact "$OUT/$file"
}
hdr_numbered numbered-hdr-pq.mkv smpte2084 576
hdr_numbered numbered-hdr-hlg.mkv arib-std-b67 721
# Cover art in a single flat colour, 300 by 450 as a poster is: an MP4's `covr`, and a Matroska
# attachment named as the Matroska spec names a cover.
covers=$(mktemp -d)
ffmpeg -v error -y -f lavfi -i "color=c=0xC03020:size=300x450" -frames:v 1 "$covers/cover.png"
numbered numbered-h264-cover-base.mp4 12 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p
ffmpeg -v error -y -i "$OUT/numbered-h264-cover-base.mp4" -i "$covers/cover.png" -map 0 -map 1 -c copy \
    -disposition:v:1 attached_pic -bitexact -fflags +bitexact "$OUT/numbered-h264-cover.mp4"
mkvmerge --quiet --deterministic 0 -o "$OUT/numbered-h264-cover.mkv" \
    --attachment-mime-type image/png --attachment-name cover.png --attach-file "$covers/cover.png" \
    "$OUT/numbered-h264-silent.mkv"
# The app's own scenarios play a numbered film AVPlayer reads as stored, one the bridge
# delivers, one whose tile is its cover, and one whose pixels are not square.
scenario_fixtures="${OUT%/Packages/*}/Packages/ParallaxFeatures/Tests/ParallaxFeaturesTests/Fixtures"
cp "$OUT/numbered-h264-cover-base.mp4" "$scenario_fixtures/numbered-h264.mp4"
cp "$OUT/numbered-h264-cover.mp4" "$OUT/numbered-h264-silent.mkv" "$OUT/four-audio-tracks.mkv" "$OUT/anamorphic.mkv" "$scenario_fixtures/"
rm -r "$covers" "$OUT/numbered-h264-cover-base.mp4"
# Sixteen fonts, 2.8 MB, ahead of the clusters as mkvmerge stores them and as a subtitled anime
# release carries them.
font_args=()
for font in "$OUT"/../../../../../ParallaxSubtitles/Sources/ParallaxSubtitles/Fonts/Noto{Sans,Serif}{Bengali,Gujarati,Kannada,Khmer,Malayalam,Myanmar,Oriya,Sinhala}-Regular.ttf; do
    [ -f "$font" ] && font_args+=(--attachment-mime-type font/ttf --attach-file "$font")
done
mkvmerge --quiet --deterministic 0 -o "$OUT/numbered-h264-fonts.mkv" "${font_args[@]}" "$OUT/numbered-h264-silent.mkv"
# A phone's video held each way: stored as the sensor saw it, with a display matrix that turns it
# upright, counterclockwise.
for turn in 90 180 270; do
    ffmpeg -v error -y -display_rotation "$turn" -i "$OUT/numbered-h264-silent.mkv" -map 0:v -c copy \
        -movflags +faststart -bitexact -fflags +bitexact "$OUT/numbered-h264-rotated-$turn.mp4"
done
# An HLS presentation as a Jellyfin transcode serves it: the video, and a WebVTT rendition for
# each of three subtitle streams, the second of them forced only. Each cue names its own track.
# The renditions are named "Unknown", as a transcode manifest that dropped the names reads, so
# the engine names them from the server's streams.
subtitled_hls() {
    local dir="$OUT/../subtitled-hls"
    rm -rf "$dir"
    mkdir -p "$dir"
    ffmpeg -v error -y \
        -f lavfi -i "color=black:size=160x90:rate=24,format=gray,geq=lum='if(mod(floor(N/pow(2\,floor(X/10)))\,2)\,235\,16)',format=yuv420p" \
        -t 8 -c:v libx264 -preset veryfast -bf 0 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p \
        -bitexact -fflags +bitexact \
        -f hls -hls_time 2 -hls_playlist_type vod -hls_segment_type fmp4 \
        -hls_fmp4_init_filename video-init.mp4 -hls_segment_filename "$dir/video-%d.m4s" "$dir/video.m3u8"
    local language
    for language in eng fra deu; do
        {
            echo "WEBVTT"
            echo "X-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:0"
            for half in $(seq 0 15); do
                printf '\n%02d:%02d.%03d --> %02d:%02d.%03d\n%s\n' \
                    0 $((half / 2)) $((half % 2 * 500)) 0 $(((half + 1) / 2)) $(((half + 1) % 2 * 500)) "$language"
            done
        } > "$dir/subtitles-$language.vtt"
        printf '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:8\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:8.000,\nsubtitles-%s.vtt\n#EXT-X-ENDLIST\n' \
            "$language" > "$dir/subtitles-$language.m3u8"
    done
    cat > "$dir/master.m3u8" <<'PLAYLIST'
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-INDEPENDENT-SEGMENTS
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Unknown",LANGUAGE="en",DEFAULT=NO,AUTOSELECT=YES,FORCED=NO,URI="subtitles-eng.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Unknown",LANGUAGE="fr",DEFAULT=NO,AUTOSELECT=YES,FORCED=YES,URI="subtitles-fra.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Unknown",LANGUAGE="de",DEFAULT=NO,AUTOSELECT=YES,FORCED=NO,URI="subtitles-deu.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=200000,CODECS="avc1.64000a",RESOLUTION=160x90,SUBTITLES="subs"
video.m3u8
PLAYLIST
    # The same presentation from a server that names its tracks, one of them for the hard of hearing.
    cat > "$dir/hard-of-hearing.m3u8" <<'PLAYLIST'
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-INDEPENDENT-SEGMENTS
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",LANGUAGE="en",DEFAULT=NO,AUTOSELECT=YES,FORCED=NO,CHARACTERISTICS="public.accessibility.transcribes-spoken-dialog,public.accessibility.describes-music-and-sound",URI="subtitles-eng.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="German",LANGUAGE="de",DEFAULT=NO,AUTOSELECT=YES,FORCED=NO,URI="subtitles-deu.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=200000,CODECS="avc1.64000a",RESOLUTION=160x90,SUBTITLES="subs"
video.m3u8
PLAYLIST
}
subtitled_hls
# A release as fansubs make it: an ASS track and an SRT track inside the file, named for their
# formats and tagged with no language. A line every four seconds, each two seconds long, so a
# seek lands between lines. The third ASS line is yellow in the top left corner. The ASS track
# is flagged for the hard of hearing and the SRT track as forced.
# text-subtitles-late.mkv is the same file with every stream starting at ten minutes.
text_subtitles() {
    local work; work=$(mktemp -d)
    {
        cat <<'SCRIPT'
[Script Info]
ScriptType: v4.00+
PlayResX: 1920
PlayResY: 1080

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Arial,72,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,0,0,0,0,100,100,0,0,1,3,0,2,40,40,40,1
Style: Corner,Arial,96,&H0000FFFF,&H000000FF,&H00000000,&H80000000,0,0,0,0,100,100,0,0,1,0,0,7,40,40,40,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
SCRIPT
        for line in $(seq 0 9); do
            printf 'Dialogue: 0,0:00:%02d.00,0:00:%02d.00,%s,,0,0,0,,ASS line %d\n' \
                $((line * 4 + 1)) $((line * 4 + 3)) "$([ "$line" = 2 ] && echo Corner || echo Default)" "$line"
        done
    } > "$work/lines.ass"
    for line in $(seq 0 9); do
        printf '%d\n00:00:%02d,000 --> 00:00:%02d,000\nSRT line %d\n\n' \
            $((line + 1)) $((line * 4 + 1)) $((line * 4 + 3)) "$line"
    done > "$work/lines.srt"
    numbered text-subtitles-base.mkv 40 -c:v libx264 -preset veryfast -bf 2 -g 48 -keyint_min 48 -sc_threshold 0 -pix_fmt yuv420p
    mkvmerge --quiet --deterministic 0 -o "$OUT/text-subtitles.mkv" "$OUT/text-subtitles-base.mkv" \
        --track-name 0:ASS --language 0:und --hearing-impaired-flag 0:yes "$work/lines.ass" \
        --track-name 0:SRT --language 0:und --forced-display-flag 0:yes "$work/lines.srt"
    mkvmerge --quiet --deterministic 0 -o "$OUT/text-subtitles-late.mkv" \
        --sync 0:600000 --sync 1:600000 --sync 2:600000 --sync 3:600000 "$OUT/text-subtitles.mkv"
    # Its first ten seconds, for the app's own scenarios.
    mkvmerge --quiet --deterministic 0 -o "${OUT%/Packages/*}/Packages/ParallaxFeatures/Tests/ParallaxFeaturesTests/Fixtures/text-subtitles-short.mkv" \
        --split parts:00:00:00-00:00:10 "$OUT/text-subtitles.mkv"
    rm -r "$work" "$OUT/text-subtitles-base.mkv"
}
text_subtitles
# Chapters, and audio tracks for the player's menu to describe.
chapters_and_audio() {
    local work features="${OUT%/Packages/*}/Packages/ParallaxFeatures/Tests/ParallaxFeaturesTests/Fixtures"
    work=$(mktemp -d)
    local picture=(-f lavfi -i "testsrc2=size=160x90:rate=24")
    local tone=(-f lavfi -i "sine=frequency=440:sample_rate=48000")
    local surround=(-f lavfi -i "aevalsrc=exprs='$(tones 0.125 300 400 500 60 600 700)':s=48000:c=5.1(side)")
    local h264=(-c:v libx264 -preset veryfast -g 12 -pix_fmt yuv420p -b:v 100k)
    local exact=(-bitexact -fflags +bitexact)
    # Three chapters a second apart, the second with no name.
    printf ';FFMETADATA1\n' > "$work/chapters.txt"
    for chapter in "0 Opening" "1000 " "2000 Finale"; do
        set -- $chapter
        printf '[CHAPTER]\nTIMEBASE=1/1000\nSTART=%d\nEND=%d\ntitle=%s\n' "$1" $(($1 + 1000)) "${2:-}" >> "$work/chapters.txt"
    done
    local chaptered=(-i "$work/chapters.txt" -map_metadata 2 -map_chapters 2 -t 4 -map 0:v -map 1:a)

    ffmpeg -v error -y "${picture[@]}" "${tone[@]}" "${chaptered[@]}" "${h264[@]}" -c:a aac -b:a 24k \
        "${exact[@]}" "$OUT/chaptered.mkv"
    cp "$OUT/chaptered.mkv" "$features/"
    # ASF keeps chapters as markers.
    ffmpeg -v error -y "${picture[@]}" "${tone[@]}" "${chaptered[@]}" -c:v wmv2 -g 12 -b:v 100k -c:a wmav2 -b:a 32k \
        "${exact[@]}" "$OUT/chaptered.asf"
    # An MP4 holds chapters twice over, as ffmpeg writes it: a `chpl` list, which Nero's muxer
    # and MP4Box write alone, and a chapter track, which HandBrake writes alone. AC-3 sends
    # this one through the bridge on a device that plays only AAC.
    ffmpeg -v error -y "${picture[@]}" "${tone[@]}" "${chaptered[@]}" "${h264[@]}" -c:a ac3 -b:a 64k \
        "${exact[@]}" "$OUT/chaptered-ac3.mp4"
    # The chapter track alone, in a file with two audio tracks: AAC mono, then AC-3 5.1.
    ffmpeg -v error -y "${picture[@]}" "${tone[@]}" -i "$work/chapters.txt" "${surround[@]}" \
        -map_metadata 2 -map_chapters 2 -t 4 -map 0:v -map 1:a -map 3:a "${h264[@]}" \
        -c:a:0 aac -b:a:0 24k -c:a:1 ac3 -b:a:1 192k -metadata:s:a:0 language=eng -metadata:s:a:1 language=jpn \
        -movflags disable_chpl "${exact[@]}" "$OUT/chapter-track.mp4"
    # Three audio tracks in one language, which only their place tells apart: AAC, AC-3 5.1, AAC.
    ffmpeg -v error -y "${picture[@]}" "${tone[@]}" "${surround[@]}" -t 2 -map 0:v -map 1:a -map 2:a -map 1:a "${h264[@]}" \
        -c:a:0 aac -b:a:0 24k -c:a:1 ac3 -b:a:1 192k -c:a:2 aac -b:a:2 24k \
        -metadata:s:a:0 language=eng -metadata:s:a:1 language=eng -metadata:s:a:2 language=eng \
        "${exact[@]}" "$OUT/three-english-audio.mp4"
    # The `chpl` list alone: the chapter track and every reference to it become free space.
    ffmpeg -v error -y "${picture[@]}" "${tone[@]}" "${chaptered[@]}" "${h264[@]}" -c:a aac -b:a 24k \
        "${exact[@]}" "$work/both.mp4"
    python3 - "$work/both.mp4" "$OUT/chapter-list.mp4" <<'PYTHON'
import sys
data = bytearray(open(sys.argv[1], "rb").read())

def boxes(start, end):
    while start + 8 <= end:
        size = int.from_bytes(data[start:start + 4], "big")
        yield start, size, bytes(data[start + 4:start + 8])
        start += size

moov = next(start for start, _, kind in boxes(0, len(data)) if kind == b"moov")
moov_end = moov + int.from_bytes(data[moov:moov + 4], "big")
freed = 0
for trak, size, kind in list(boxes(moov + 8, moov_end)):
    if kind != b"trak":
        continue
    body = bytes(data[trak:trak + size])
    if b"text" in body[body.find(b"hdlr"):][:24]:
        data[trak + 4:trak + 8] = b"free"
        freed += 1
    else:
        reference = body.find(b"tref")
        if reference >= 0:
            data[trak + reference:trak + reference + 4] = b"free"
assert freed == 1 and data.count(b"chpl") == 1 and data.count(b"tref") == 0
open(sys.argv[2], "wb").write(data)
PYTHON
    cp "$OUT/chapter-list.mp4" "$features/"
    # A file whose times start at ten minutes, with a chapter at its own zero, one five minutes
    # in and one two seconds after its first picture.
    printf 'CHAPTER01=00:00:00.000\nCHAPTER01NAME=Opening\nCHAPTER02=00:05:00.000\nCHAPTER02NAME=Middle\nCHAPTER03=00:10:02.000\nCHAPTER03NAME=Finale\n' > "$work/late.txt"
    ffmpeg -v error -y "${picture[@]}" "${tone[@]}" -t 4 -map 0:v -map 1:a "${h264[@]}" -c:a aac -b:a 24k \
        "${exact[@]}" "$work/source.mkv"
    mkvmerge --quiet --deterministic 0 -o "$OUT/chaptered-late-start.mkv" --chapters "$work/late.txt" \
        --sync 0:600000 --sync 1:600000 "$work/source.mkv"
    # For the app's own scenarios: AC-3 5.1 the bridge copies, TTA it leaves out, and DTS 5.1 it
    # converts, in that order.
    ffmpeg -v error -y "${picture[@]}" "${surround[@]}" "${tone[@]}" -t 2 -map 0:v -map 1:a -map 2:a -map 1:a "${h264[@]}" \
        -c:a:0 ac3 -b:a:0 192k -c:a:1 tta -c:a:2 dca -strict -2 -b:a:2 768k \
        -metadata:s:a:0 language=eng -metadata:s:a:1 language=fra -metadata:s:a:2 language=jpn \
        -metadata:s:a:2 title=Commentary "${exact[@]}" "$features/three-audio-tracks.mkv"
    rm -r "$work"
}
chapters_and_audio
ls -l "$OUT"
