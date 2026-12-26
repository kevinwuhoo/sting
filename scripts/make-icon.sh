#!/bin/bash
# Rebuilds Resources/Sting.icns from Resources/Sting.svg. Run it after changing the drawing.
# Needs Google Chrome, which renders the SVG.
#
# There are no 16 or 32 px images on purpose: macOS doesn't recognise the tile's shape in images that small
# and shrinks them onto a grey tile. Without them it scales down a larger one.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/Sting.iconset"
cp Resources/Sting.svg "$tmp/"
echo '<style>body{margin:0}img{display:block}</style><img src="Sting.svg" width="1024" height="1024">' > "$tmp/page.html"
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --disable-gpu --hide-scrollbars \
  --force-device-scale-factor=1 --default-background-color=00000000 --user-data-dir="$tmp/chrome" \
  --window-size=1024,1024 --screenshot="$tmp/full.png" "file://$tmp/page.html" 2>/dev/null
for image in 32x32@2x:64 128x128:128 128x128@2x:256 256x256:256 256x256@2x:512 512x512:512 512x512@2x:1024; do
  sips -z "${image#*:}" "${image#*:}" "$tmp/full.png" --out "$tmp/Sting.iconset/icon_${image%:*}.png" >/dev/null
done
iconutil -c icns "$tmp/Sting.iconset" -o Resources/Sting.icns
