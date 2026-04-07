#!/bin/bash
# Build ScreenRecorder.app — a double-clickable macOS app bundle
set -e
cd "$(dirname "$0")"

APP_NAME="ScreenRecorder"
BUILD_DIR=".build/release"
APP_BUNDLE="$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

echo "Building $APP_NAME (release)..."
swift build -c release 2>&1 | grep -E "(error|warning|Build complete)" || true

if [ ! -f "$BUILD_DIR/$APP_NAME" ]; then
    echo "Build failed. Run 'swift build -c release' to see errors."
    exit 1
fi

echo "Creating $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS" "$RESOURCES"

# Copy binary
cp "$BUILD_DIR/$APP_NAME" "$MACOS/$APP_NAME"

# Copy Info.plist and add required keys for .app bundle
cat > "$CONTENTS/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>ScreenRecorder</string>
	<key>CFBundleIdentifier</key>
	<string>com.screenrecorder.app</string>
	<key>CFBundleName</key>
	<string>ScreenRecorder</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>13.0</string>
	<key>NSCameraUsageDescription</key>
	<string>Used to show your face as an overlay in the screen recording</string>
	<key>NSMicrophoneUsageDescription</key>
	<string>Used to capture your voice in the screen recording</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>LSUIElement</key>
	<false/>
</dict>
</plist>
PLIST

# Copy entitlements
cp ScreenRecorder.entitlements "$CONTENTS/entitlements.plist"

# Sign with entitlements (ad-hoc, no Apple Developer account needed)
codesign --force --deep --sign - --entitlements ScreenRecorder.entitlements "$APP_BUNDLE"

echo ""
echo "Done! $APP_BUNDLE created in $(pwd)"
echo ""
echo "To install: drag $APP_BUNDLE to /Applications, or double-click to run."
echo "To open now: open $APP_BUNDLE"
