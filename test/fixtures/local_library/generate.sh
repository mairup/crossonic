#!/usr/bin/env bash
# Generates the local-library scanner test fixture: 20 audio files across
# mp3/ogg/opus/flac/m4a under an Artist/Album (Year)/NN - Title layout, four
# with embedded covers and two deliberately corrupt. Deterministic output.
#
# Layout (18 readable + 2 unreadable):
#   Test Artist/First Album (2019)   01 mp3+cover, 02 ogg, 03 flac, 04 mp3 disc2, 05 corrupt
#   Test Artist/Second Album (2021)  01 mp3+cover+synced .lrc, 02 ogg, 03 flac, 04 opus, 05 m4a+cover
#   Other Artist/Split Album (2020)  artist=Other Artist albumArtist=Test Artist, all Vorbis
#   Other Artist/Solo EP (2022)      01 mp3+plain .lrc, 02 m4a, 03 opus, 04 broken flac, 05 m4a
set -euo pipefail

FFMPEG="${FFMPEG:-$HOME/.hermes/tools/ffmpeg-9.0.1-linux-x64/bin/ffmpeg}"
OUT="${1:-$(dirname "$0")}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

"$FFMPEG" -hide_banner -loglevel error -y -f lavfi -i "sine=frequency=440:duration=2:sample_rate=44100" -c:a pcm_s16le "$WORK/tone.wav"
"$FFMPEG" -hide_banner -loglevel error -y -f lavfi -i "color=c=0x224488:size=300x300:duration=1" -frames:v 1 "$WORK/cover.png"

# mk <format> <relpath> <title> <artist> <album> <albumartist> <track> <disc> <year> <genre> [cover]
mk() {
  local fmt="$1" rel="$2" title="$3" artist="$4" album="$5" albumartist="$6" track="$7" disc="$8" year="$9" genre="${10}" cover="${11:-}"
  local dst="$OUT/$rel"
  mkdir -p "$(dirname "$dst")"
  local base="$WORK/out.$fmt"
  local codec=()
  case "$fmt" in
    mp3)  codec=(-c:a libmp3lame -b:a 128k) ;;
    ogg)  codec=(-c:a libvorbis -q:a 3) ;;
    opus) codec=(-c:a libopus -b:a 64k) ;;
    flac) codec=(-c:a flac) ;;
    m4a)  codec=(-c:a aac -b:a 128k) ;;
  esac
  "$FFMPEG" -hide_banner -loglevel error -y -i "$WORK/tone.wav" "${codec[@]}" \
    -metadata title="$title" -metadata artist="$artist" -metadata album="$album" \
    -metadata album_artist="$albumartist" -metadata track="$track" -metadata disc="$disc" \
    -metadata date="$year" -metadata genre="$genre" \
    -metadata:s:a:0 title="$title" -metadata:s:a:0 artist="$artist" \
    "$base"
  if [ -n "$cover" ]; then
    "$FFMPEG" -hide_banner -loglevel error -y -i "$base" -i "$WORK/cover.png" \
      -map 0:a -map 1:v -c:a copy -c:v png -disposition:v:0 attached_pic \
      -metadata:s:v title="Album cover" -metadata:s:v comment="Cover (front)" \
      -id3v2_version 3 "$dst"
  else
    cp "$base" "$dst"
  fi
}

A="Test Artist"
B="Other Artist"

mk mp3  "$A/First Album (2019)/01 - Opening Track.mp3"   "Opening Track"   "$A" "First Album"  "$A" 1 1 2019 Rock cover
mk ogg  "$A/First Album (2019)/02 - Third Track.ogg"     "Third Track"     "$A" "First Album"  "$A" 2 1 2019 Rock
mk flac "$A/First Album (2019)/03 - Fourth Track.flac"   "Fourth Track"    "$A" "First Album"  "$A" 3 1 2019 Rock
mk mp3  "$A/First Album (2019)/04 - Bonus Disc Track.mp3" "Bonus Disc Track" "$A" "First Album" "$A" 1 2 2019 Rock

mk mp3  "$A/Second Album (2021)/01 - Alpha.mp3"          "Alpha"           "$A" "Second Album" "$A" 1 1 2021 Electronic cover
mk ogg  "$A/Second Album (2021)/02 - Beta.ogg"           "Beta"            "$A" "Second Album" "$A" 2 1 2021 Electronic
mk flac "$A/Second Album (2021)/03 - Gamma.flac"         "Gamma"           "$A" "Second Album" "$A" 3 1 2021 Electronic
mk opus "$A/Second Album (2021)/04 - Delta.opus"         "Delta"           "$A" "Second Album" "$A" 4 1 2021 Electronic
mk m4a  "$A/Second Album (2021)/05 - Epsilon.m4a"        "Epsilon"         "$A" "Second Album" "$A" 5 1 2021 Electronic cover

mk flac "$B/Split Album (2020)/01 - One.flac"            "One"             "$B" "Split Album"  "$A" 1 1 2020 Jazz cover
mk ogg  "$B/Split Album (2020)/02 - Two.ogg"             "Two"             "$B" "Split Album"  "$A" 2 1 2020 Jazz
mk ogg  "$B/Split Album (2020)/03 - Three.ogg"           "Three"           "$B" "Split Album"  "$A" 3 1 2020 Jazz
mk opus "$B/Split Album (2020)/04 - Four.opus"           "Four"            "$B" "Split Album"  "$A" 4 1 2020 Jazz

mk mp3  "$B/Solo EP (2022)/01 - Solo.mp3"                "Solo"            "$B" "Solo EP"      "$B" 1 1 2022 Pop
mk m4a  "$B/Solo EP (2022)/02 - Live.m4a"                "Live"            "$B" "Solo EP"      "$B" 2 1 2022 Pop
mk opus "$B/Solo EP (2022)/03 - Studio.opus"             "Studio"          "$B" "Solo EP"      "$B" 3 1 2022 Pop
mk m4a  "$B/Solo EP (2022)/05 - Encore.m4a"              "Encore"          "$B" "Solo EP"      "$B" 5 1 2022 Pop
mk ogg  "$B/Solo EP (2022)/06 - Acoustic.ogg"           "Acoustic"        "$B" "Solo EP"      "$B" 6 1 2022 Pop

# lyric sidecars: one synced (timed), one plain text (untimed)
mkdir -p "$OUT/$A/Second Album (2021)"
cat > "$OUT/$A/Second Album (2021)/01 - Alpha.lrc" <<'LRC'
[00:00.00]Alpha line one
[00:01.50]Alpha line two
LRC
mkdir -p "$OUT/$B/Solo EP (2022)"
cat > "$OUT/$B/Solo EP (2022)/01 - Solo.lrc" <<'LRC'
Solo line one
Solo line two
LRC

# two files the tag reader must record as unreadable, not crash on
head -c 200 /dev/urandom > "$OUT/$A/First Album (2019)/05 - Corrupt.mp3"
head -c 8 "$WORK/out.flac" > "$OUT/$B/Solo EP (2022)/04 - Broken.flac"

echo "fixture written to $OUT"
