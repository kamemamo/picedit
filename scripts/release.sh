#!/bin/zsh
# Builds an Apple silicon, Developer ID–signed and notarized PicEdit.app and zips it.
# Usage: scripts/release.sh   (version comes from ./VERSION)
# Needs: a "Developer ID Application" certificate and a notarytool keychain profile
#        (create once with: xcrun notarytool store-credentials picedit-notary)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(cat VERSION)
IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"
PROFILE="${NOTARY_PROFILE:-picedit-notary}"
APP=build/PicEdit.app
ZIP="build/PicEdit-$VERSION.zip"

./build.sh
lipo -archs "$APP/Contents/MacOS/PicEdit" | grep -qx arm64 || { echo "expected an arm64-only build"; exit 1; }

echo "== signing"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "== notarizing"
rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"

rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
echo "== done: $ZIP"
