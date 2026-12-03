#!/bin/zsh
# Builds PicEdit.app into ./build
set -euo pipefail
cd "$(dirname "$0")"

APP=build/PicEdit.app
VERSION="${VERSION:-$(cat VERSION 2>/dev/null || echo 0.0.0)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
if [[ "${UNIVERSAL:-0}" == 1 ]]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/PicEdit"
else
  swift build -c release
  BIN=.build/release/PicEdit
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PicEdit"

# icon
if [[ ! -f build/AppIcon.icns || scripts/make_icon.swift -nt build/AppIcon.icns ]]; then
  ICONSET=build/AppIcon.iconset
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  swift scripts/make_icon.swift build/icon_1024.png >/dev/null
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Segment Anything 2.1 Base+, for outlining the person you click (downloaded once, compiled once;
# the iPhone app carries the smaller Small)
scripts/fetch-models.sh baseplus
mkdir -p build/models
for pkg in Models/SAM2_1BasePlus*.mlpackage; do
  out="build/models/$(basename "$pkg" .mlpackage).mlmodelc"
  if [[ ! -d "$out" || "$pkg/Manifest.json" -nt "$out" ]]; then
    rm -rf "$out"; xcrun coremlcompiler compile "$pkg" build/models >/dev/null
  fi
  cp -R "$out" "$APP/Contents/Resources/"
done

# licences: the files themselves, and Credits.html, which the standard About window shows
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp THIRD-PARTY-NOTICES.txt LICENSES/Apache-2.0.txt "$APP/Contents/Resources/"
esc() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' "$1"; }
{
  echo '<html><head><meta charset="utf-8"></head><body style="font: 11px -apple-system; text-align: left">'
  echo '<pre style="font: 10px Menlo; white-space: pre-wrap">'
  esc THIRD-PARTY-NOTICES.txt
  echo; echo '----- PicEdit (MIT License) -----'; echo
  esc LICENSE
  echo; echo '----- Apache License 2.0 -----'
  esc LICENSES/Apache-2.0.txt
  echo '</pre></body></html>'
} > "$APP/Contents/Resources/Credits.html"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>PicEdit</string>
  <key>CFBundleDisplayName</key><string>PicEdit</string>
  <key>CFBundleIdentifier</key><string>io.github.kamemamo.picedit</string>
  <key>CFBundleExecutable</key><string>PicEdit</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>ja</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>io.github.kamemamo.picedit.document</string>
      <key>UTTypeDescription</key><string>PicEdit ドキュメント</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string><string>public.content</string></array>
      <key>UTTypeTagSpecification</key>
      <dict><key>public.filename-extension</key><array><string>picedit</string></array></dict>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>PicEdit ドキュメント</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Owner</string>
      <key>CFBundleTypeIconSystemGenerated</key><true/>
      <key>LSItemContentTypes</key><array><string>io.github.kamemamo.picedit.document</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Image</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.image</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP ($VERSION, build $BUILD_NUMBER)"
