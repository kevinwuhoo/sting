#!/bin/bash
# Rebuilds the app's icon, and the website's logo, from the drawing in scripts/icon.py. Run it after changing the drawing.
# Needs Google Chrome, which renders the drawing, and Xcode, which compiles Resources/Sting.icon.
#
# The compiled files are kept in Git, so that building the app needs neither. Assets.car holds the day and night icons,
# and Sting.icns the day one, for programs that don't know the newer format.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
scripts/icon.py "$tmp"
mkdir "$tmp/compiled"
xcrun actool Resources/Sting.icon --compile "$tmp/compiled" --app-icon Sting --platform macosx --minimum-deployment-target 26.0 \
  --output-partial-info-plist "$tmp/info.plist" --output-format human-readable-text --warnings --errors >"$tmp/log" || { cat "$tmp/log" >&2; exit 1; }
mv "$tmp/compiled/Assets.car" "$tmp/compiled/Sting.icns" Resources/
sips -z 512 512 "$tmp/day.png" --out docs/src/assets/sting-day.png >/dev/null
sips -z 512 512 "$tmp/night.png" --out docs/src/assets/sting-night.png >/dev/null
sips -z 64 64 "$tmp/day.png" --out docs/public/favicon.png >/dev/null
