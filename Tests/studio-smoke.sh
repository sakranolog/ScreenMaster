#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
ffmpeg -loglevel error -f lavfi -i testsrc2=size=320x180:rate=30 -f lavfi -i sine=frequency=440:sample_rate=48000 -t 1 -c:v libx264 -c:a aac "$work/fixture.mp4"
sources=()
for source in Sources/ScreenMaster/*.swift; do
    [[ "$source" == */main.swift ]] || sources+=("$source")
done
swiftc -target "$(uname -m)-apple-macosx13.0" -j 6 -parse-as-library "${sources[@]}" Tests/StudioSmoke.swift -o "$work/smoke"
"$work/smoke" "$work" "$@"
for archive in "$work"/*.zip; do
    unzip -t "$archive"
    unzip -p "$archive" timeline.json
done
if [[ -f "$work/studio.png" ]]; then cp "$work/studio.png" .build/studio.png; fi
