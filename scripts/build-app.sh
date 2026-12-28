#!/bin/bash
# Builds "build/Sting.app", signed for use on this Mac only.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release -q --product Sting
app="build/Sting.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Sting.icns "$app/Contents/Resources/Sting.icns"
cp -R Sources/AppCore/Resources/Drawing "$app/Contents/Resources/Drawing"
cp .build/checkouts/swift-cmark/COPYING "$app/Contents/Resources/swift-cmark-LICENSE.txt"
cp "$(swift build -c release --show-bin-path)/Sting" "$app/Contents/MacOS/Sting"
strip -x "$app/Contents/MacOS/Sting"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Sting</string>
  <key>CFBundleIdentifier</key><string>local.sting</string>
  <key>CFBundleExecutable</key><string>Sting</string>
  <key>CFBundleIconFile</key><string>Sting</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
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
codesign --force --sign - "$app" 2>/dev/null
echo "$PWD/$app ($(du -sh "$app" | cut -f1 | tr -d ' '))"
