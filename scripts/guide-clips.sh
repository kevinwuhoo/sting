#!/bin/bash
# Makes the clips and pictures of the user guide by filming the real app: scripts/guide-clips.sh [name]...
# Each name is a function in Tests/AppTests/GuideClips.swift; without one, all are made.
# KEEP_RAW=<folder> keeps the raw films in a new folder in there.
# Needs ffmpeg, and permission to record the screen for the program this runs in. Windows open while it films.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/docs/src/assets/clips"
if [[ -n "${KEEP_RAW:-}" ]]; then
  mkdir -p "$KEEP_RAW"
  raw="$(mktemp -d "$(cd "$KEEP_RAW" && pwd)/clips.XXXXXX")"
else
  raw="$(mktemp -d)"
  trap 'rm -rf "$raw"' EXIT
fi
swift build --build-tests -q
helper="$(dirname "$(xcrun --find swift)")/../libexec/swift/pm/swiftpm-testing-helper"
platform="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer"
bundle="$(swift build --show-bin-path)/AppTests.xctest/Contents/MacOS/AppTests"
filters=()
for name in "${@:-}"; do filters+=(--filter "AppTests\.GuideClips/$name"); done
GUIDE_CLIPS="$raw" DYLD_FRAMEWORK_PATH="$platform/Library/Frameworks" DYLD_LIBRARY_PATH="$platform/usr/lib" \
  "$helper" --test-bundle-path "$bundle" "${filters[@]}" --no-parallel "$bundle" --testing-library swift-testing > "$raw/log" 2>&1 || { grep '✘' "$raw/log" || tail "$raw/log"; exit 1; }
grep 'Test run with' "$raw/log"

mkdir -p "$out"
shopt -s nullglob
# A film in two parts, such as x.1.mov and x.2.mov, fades to the window's own background and back in between them.
for film in "$raw"/*.mov; do
  part="$(basename "$film" .mov)" fade="" color=white
  [[ "$part" == *-dark ]] && color=0x1e1e1e
  length="$(cat "$raw/$part.length")"
  case "$part" in *.1-*) fade=",fade=t=out:st=$(echo "$length - 0.35" | bc):d=0.35:color=$color" ;; *.2-*) fade=",fade=t=in:d=0.35:color=$color" ;; esac
  # The film ends with the last change, so the last picture is held.
  ffmpeg -nostdin -v error -y -i "$film" -an -vf "fps=30,tpad=stop_mode=clone:stop_duration=20,format=yuv420p$fade" -t "$length" -c:v libx264 -qp 0 -preset ultrafast "$raw/$part.mkv"
  [[ -f "$raw/$part.poster" ]] && ffmpeg -nostdin -v error -y -ss "$(cat "$raw/$part.poster")" -i "$raw/$part.mkv" -frames:v 1 -update 1 "$raw/${part/.[12]-/-}.png"
done
for film in "$raw"/*.mkv; do
  part="$(basename "$film" .mkv)" inputs=(-i "$film") join=()
  [[ "$part" == *.2-* ]] && continue
  [[ "$part" == *.1-* ]] && inputs+=(-i "${film/.1-/.2-}") join=(-filter_complex "concat=n=2")
  # H.264 plays everywhere. Little moves, so the files stay small.
  ffmpeg -nostdin -v error -y "${inputs[@]}" ${join[@]+"${join[@]}"} -c:v libx264 -preset veryslow -tune animation -crf 23 -g 300 -pix_fmt yuv420p \
    -colorspace bt709 -color_primaries bt709 -color_trc bt709 -color_range tv -movflags +faststart "$out/${part/.1-/-}.mp4"
done
for picture in "$raw"/*.png; do cp "$picture" "$out/"; done
ls -l "$out" | awk 'NR > 1 { print $5, $9 }'
