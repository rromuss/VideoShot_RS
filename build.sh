#!/bin/zsh
# Local ad hoc build only.
set -euo pipefail
cd "${0:A:h}"

OUT=${BUILD_DIR:-build}
APP="$OUT/VideoShot_RS.app"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 \
  Sources/{main,Overlay,Capture,Storage,Shortcut,Markup,MarkupView}.swift -o "$APP/Contents/MacOS/VideoShot_RS"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.rromuss.videoshot-rs</string>
  <key>CFBundleName</key><string>VideoShot_RS</string>
  <key>CFBundleExecutable</key><string>VideoShot_RS</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Голос в видео, пока зажата клавиша записи.</string>
</dict>
</plist>
EOF

cat > "$OUT/VideoShot_RS.entitlements" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
EOF

codesign --force --options runtime --timestamp=none \
  --entitlements "$OUT/VideoShot_RS.entitlements" --sign - "$APP"
codesign --verify --strict --verbose=2 "$APP"
echo "Built $APP"
