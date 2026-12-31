#!/bin/bash
# Builds "build/Sting.app", signed for use on this Mac only.
# With --release, signs it for other Macs and adds Sparkle, which keeps it up to date. scripts/release.sh does the rest.
set -euo pipefail
cd "$(dirname "$0")/.."
version="${STING_VERSION:-$(git describe --tags --abbrev=0 2>/dev/null || echo 0)}" # the last tag
build="$(git rev-list --count HEAD 2>/dev/null || echo 1)" # updates go by this number, so it has to grow
identity="Developer ID Application: Kevin Wu (Z5QWFA7YF8)"
feed="https://github.com/kevinwuhoo/sting/releases/latest/download/appcast.xml"
update_key="SMmO9McfSaYhMIrbGWXInn2wFRw0gcsG6vfb0xfCAPY=" # public half of the key that signs updates; `generate_keys --account sting -p` prints it
release=false
if [[ "${1:-}" == --release ]]; then release=true; elif [[ $# -gt 0 ]]; then echo "usage: $0 [--release]" >&2; exit 2; fi
swift build -c release -q --product Sting
swift build -c release -q --product StingTool # the `sting` command
app="build/Sting.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Assets.car Resources/Sting.icns "$app/Contents/Resources/" # the icon; scripts/make-icon.sh makes both
cp -R Sources/PreviewCore/Resources/Drawing "$app/Contents/Resources/Drawing"
cp .build/checkouts/swift-cmark/COPYING "$app/Contents/Resources/swift-cmark-LICENSE.txt"
cp Resources/gemoji-LICENSE.txt "$app/Contents/Resources/gemoji-LICENSE.txt" # for the names in EmojiTable.swift
cp Sources/AppCore/Resources/Vim/codemirror-vim-LICENSE.txt "$app/Contents/Resources/codemirror-vim-LICENSE.txt"
cp "$(swift build -c release --show-bin-path)/Sting" "$app/Contents/MacOS/Sting"
strip -x "$app/Contents/MacOS/Sting"
tool="$app/Contents/Helpers/sting" # not in MacOS, where it would have the same name as the app itself
mkdir -p "$app/Contents/Helpers"
cp "$(swift build -c release --show-bin-path)/StingTool" "$tool"
strip -x "$tool"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Sting</string>
  <key>CFBundleIdentifier</key><string>com.kevinformatics.sting</string>
  <key>CFBundleExecutable</key><string>Sting</string>
  <key>CFBundleIconFile</key><string>Sting</string>
  <key>CFBundleIconName</key><string>Sting</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key><array>
    <dict>
      <key>CFBundleTypeName</key><string>Markdown</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Default</string>
      <key>NSDocumentClass</key><string>MarkdownDocument</string>
      <key>LSItemContentTypes</key><array><string>net.daringfireball.markdown</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Text</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>NSDocumentClass</key><string>MarkdownDocument</string>
      <key>LSItemContentTypes</key><array><string>public.plain-text</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Folder</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.folder</string></array>
    </dict>
  </array>
  <key>UTImportedTypeDeclarations</key><array><dict>
    <key>UTTypeIdentifier</key><string>net.daringfireball.markdown</string>
    <key>UTTypeDescription</key><string>Markdown</string>
    <key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array>
      <string>md</string><string>markdown</string><string>mdown</string><string>mkd</string><string>mdx</string>
    </array></dict>
  </dict></array>
</dict></plist>
PLIST
if $release; then
  sparkle="$(scripts/sparkle.sh)"
  framework="$app/Contents/Frameworks/Sparkle.framework"
  mkdir -p "$app/Contents/Frameworks"
  ditto "$sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$framework"
  cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
  rm -rf "$framework/XPCServices" "$framework/Versions/B/XPCServices" # only sandboxed apps need them
  plutil -insert SUFeedURL -string "$feed" "$app/Contents/Info.plist"
  plutil -insert SUPublicEDKey -string "$update_key" "$app/Contents/Info.plist"
  plutil -insert SUEnableAutomaticChecks -bool true "$app/Contents/Info.plist"
  # From the inside out: each signature covers the ones within.
  for part in "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework" "$tool" "$app"; do
    codesign --force --options runtime --timestamp --sign "$identity" "$part"
  done
  codesign --verify --deep --strict "$app"
else
  codesign --force --sign - "$tool" "$app" 2>/dev/null
fi
echo "$PWD/$app ($(du -sh "$app" | cut -f1 | tr -d ' '))"
