#!/usr/bin/env bash
set -euo pipefail
APP_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$APP_DIR/.." && pwd)"
OUT="$APP_DIR/dist"
VERSION="$(grep -m1 '^version' "$APP_DIR/Cargo.toml" | cut -d'"' -f2)"

echo "Building app (engine is compiled in by build.rs)"
(cd "$APP_DIR" && cargo build --release)

rm -rf "$OUT"
mkdir -p "$OUT"

case "$(uname -s)" in
  Darwin)
    BUNDLE="$OUT/Vouy.app"
    mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
    cp "$APP_DIR/target/release/vouy-app" "$BUNDLE/Contents/MacOS/Vouy"
    cp "$APP_DIR"/assets/licenses/*.txt "$BUNDLE/Contents/Resources/"
    cp "$ROOT/LICENSE" "$ROOT"/LICENSES/*.txt "$BUNDLE/Contents/Resources/"
    # The Glide capsule draws its label in Geist when the font is in the bundle.
    cp "$APP_DIR/assets/fonts/Geist-Medium.ttf" "$BUNDLE/Contents/Resources/"
    node "$ROOT/scripts/check-release.mjs" "$BUNDLE/Contents/Resources/"
    ICONSET="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET"
    for s in 16 32 128 256 512; do
      sips -z $s $s "$APP_DIR/assets/icon/AppIcon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
      sips -z $((s*2)) $((s*2)) "$APP_DIR/assets/icon/AppIcon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$BUNDLE/Contents/Resources/AppIcon.icns"
    cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Vouy</string>
  <key>CFBundleDisplayName</key><string>Vouy</string>
  <key>CFBundleIdentifier</key><string>uy.vo.app</string>
  <key>CFBundleExecutable</key><string>Vouy</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSMicrophoneUsageDescription</key><string>Vouy uses the microphone for live voice conversations in Glide.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Vouy uses on-device speech recognition so you can talk live to Glide.</string>
  <key>NSScreenCaptureUsageDescription</key><string>Vouy uses Screen Recording when you turn on live screen watching in Glide.</string>
</dict>
</plist>
PLIST
    codesign --force --deep --sign - "$BUNDLE" >/dev/null 2>&1 || true
    echo "Done: $BUNDLE"
    ;;
  Linux)
    mkdir -p "$OUT/vouy"
    cp "$APP_DIR/target/release/vouy-app" "$OUT/vouy/vouy-app"
    cp "$APP_DIR"/assets/licenses/*.txt "$OUT/vouy/"
    cp "$ROOT/LICENSE" "$ROOT"/LICENSES/*.txt "$OUT/vouy/"
    node "$ROOT/scripts/check-release.mjs" "$OUT/vouy/"
    echo "Done: $OUT/vouy"
    ;;
  MINGW*|MSYS*|CYGWIN*)
    mkdir -p "$OUT/vouy"
    cp "$APP_DIR/target/release/vouy-app.exe" "$OUT/vouy/VouyApp.exe"
    cp "$APP_DIR"/assets/licenses/*.txt "$OUT/vouy/"
    cp "$ROOT/LICENSE" "$ROOT"/LICENSES/*.txt "$OUT/vouy/"
    node "$ROOT/scripts/check-release.mjs" "$OUT/vouy/"
    echo "Done: $OUT/vouy"
    ;;
esac
