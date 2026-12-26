#!/bin/bash
# Builds dist/HoldDeck.app for this Mac, or with --release a zip for Apple silicon and Intel. Set SIGN_IDENTITY to sign with a certificate instead of ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
APP="dist/HoldDeck.app"

ARCHS=("$(uname -m)")
[[ "${1:-}" == "--release" ]] && ARCHS=(arm64 x86_64)
BINS=()
for ARCH in "${ARCHS[@]}"; do
    BUILD=(swift build -c release --product HoldDeck --triple "$ARCH-apple-macosx14.4" --scratch-path ".build/$ARCH")
    "${BUILD[@]}"
    BINS+=("$("${BUILD[@]}" --show-bin-path)/HoldDeck")
done

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "${BINS[@]}" -output "$APP/Contents/MacOS/HoldDeck"

ICONSET="$(mktemp -d)/HoldDeck.iconset"
swift scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/HoldDeck.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>HoldDeck</string>
    <key>CFBundleIconFile</key><string>HoldDeck</string>
    <key>CFBundleIdentifier</key><string>io.github.holddeck.HoldDeck</string>
    <key>CFBundleName</key><string>HoldDeck</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.4</string>
    <key>LSUIElement</key><true/>
    <key>NSAudioCaptureUsageDescription</key><string>HoldDeck needs to hear what is playing so you can scratch, loop and filter it. Nothing is saved or sent.</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--release" ]]; then
    ZIP="dist/HoldDeck-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    (cd dist && shasum -a 256 "HoldDeck-$VERSION.zip" | tee "HoldDeck-$VERSION.zip.sha256")
fi
