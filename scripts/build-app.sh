#!/bin/bash
# Builds "build/Markdown Editor.app", signed for use on this Mac only.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release -q --product MarkdownEditor
app="build/Markdown Editor.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/MarkdownEditor" "$app/Contents/MacOS/MarkdownEditor"
strip -x "$app/Contents/MacOS/MarkdownEditor"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Markdown Editor</string>
  <key>CFBundleIdentifier</key><string>local.markdown-editor</string>
  <key>CFBundleExecutable</key><string>MarkdownEditor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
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
