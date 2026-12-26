#!/bin/zsh
# Builds and signs build/VideoShot.app.
# SIGN_IDENTITY: name of your signing certificate, ad hoc signature if not set.
# Keep the identity the same, otherwise macOS asks for the permissions again.
set -euo pipefail
cd "${0:A:h}"

APP=build/VideoShot.app
IDENTITY="${SIGN_IDENTITY:--}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 \
  Sources/*.swift -o "$APP/Contents/MacOS/VideoShot"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>pro.ivol.videoshot</string>
  <key>CFBundleName</key><string>VideoShot</string>
  <key>CFBundleExecutable</key><string>VideoShot</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Голос в видео, пока зажата кнопка Print Screen.</string>
</dict>
</plist>
EOF

cat > build/VideoShot.entitlements <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
EOF

TIMESTAMP=--timestamp
[[ "$IDENTITY" == "-" ]] && TIMESTAMP=--timestamp=none
codesign --force --options runtime "$TIMESTAMP" \
  --entitlements build/VideoShot.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"
echo "Built $APP"
