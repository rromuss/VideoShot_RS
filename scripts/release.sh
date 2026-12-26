#!/bin/zsh
# Builds a signed and notarized zip for GitHub Releases in dist/.
# SIGN_IDENTITY: Developer ID Application certificate name.
# NOTARY_PROFILE: keychain profile created with "xcrun notarytool store-credentials".
set -euo pipefail
cd "${0:A:h}/.."
: "${SIGN_IDENTITY:?}" "${NOTARY_PROFILE:?}"

./build.sh
APP=build/VideoShot.app
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
ZIP="VideoShot-$VERSION-macOS-arm64.zip"
mkdir -p dist

ditto -c -k --keepParent "$APP" build/notarize.zip
xcrun notarytool submit build/notarize.zip --keychain-profile "$NOTARY_PROFILE" --wait --timeout 4m
xcrun stapler staple "$APP"
spctl -a -vv "$APP"

rm -f "dist/$ZIP" "dist/$ZIP.sha256"
ditto -c -k --keepParent "$APP" "dist/$ZIP"
(cd dist && shasum -a 256 "$ZIP" > "$ZIP.sha256")
echo "Ready: dist/$ZIP"
