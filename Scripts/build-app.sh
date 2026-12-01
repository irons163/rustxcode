#!/bin/bash
# Builds RustXcode.app into ./build
#
#   ./Scripts/build-app.sh [release|debug]
#
# Builds are for Apple silicon only. Intel is unsupported: it has never been tested on a real Intel Mac.
# VERSION=1.2 BUILD_NUMBER=3 set the version shown in the app.
#
# Optional distribution (needs an Apple Developer ID):
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"   sign with hardened runtime
#   NOTARY_PROFILE=my-profile   notarize with `xcrun notarytool` (create the profile once with
#                               `xcrun notarytool store-credentials my-profile`) and staple the ticket
#   DMG=1                       also build build/RustXcode.dmg (signed/notarized when the above are set)
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
VERSION="${VERSION:-1.1}"
BUILD_NUMBER="${BUILD_NUMBER:-6}"
ARCHS="${ARCHS:-arm64}"
if [[ -n "${NOTARY_PROFILE:-}" && -z "${SIGN_IDENTITY:-}" ]]; then
    echo "error: NOTARY_PROFILE needs SIGN_IDENTITY (Apple only notarizes Developer ID signed apps)" >&2
    exit 1
fi
BUILD_ARGS=(-c "$CONFIG")
for arch in $ARCHS; do BUILD_ARGS+=(--arch "$arch"); done
swift build "${BUILD_ARGS[@]}"
BIN="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/RustXcode"
APP="build/RustXcode.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/RustXcode"

# App icon rendered from the SwiftUI AppIconView.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
"$BIN" --render-icon "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>RustXcode</string>
    <key>CFBundleDisplayName</key><string>RustXcode</string>
    <key>CFBundleIdentifier</key><string>dev.rustxcode.RustXcode</string>
    <key>CFBundleExecutable</key><string>RustXcode</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSSupportsAutomaticTermination</key><false/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Folder</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSItemContentTypes</key><array><string>public.folder</string></array>
            <key>LSHandlerRank</key><string>Alternate</string>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Rust Source</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>CFBundleTypeExtensions</key><array><string>rs</string><string>toml</string></array>
            <key>LSHandlerRank</key><string>Alternate</string>
        </dict>
    </array>
</dict>
</plist>
PLIST

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
else
    codesign --force --options runtime --sign - "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"
plutil -lint "$APP/Contents/Info.plist"
for arch in $ARCHS; do lipo "$APP/Contents/MacOS/RustXcode" -verify_arch "$arch"; done

notarize() {
    local artifact="$1"
    xcrun notarytool submit "$artifact" --keychain-profile "$NOTARY_PROFILE" --wait
}

if [[ -n "${NOTARY_PROFILE:-}" && -n "${SIGN_IDENTITY:-}" ]]; then
    # Staple the app before it goes into the DMG, so the installed copy also opens offline.
    ZIP="build/RustXcode.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    notarize "$ZIP"
    xcrun stapler staple "$APP"
    rm -f "$ZIP"
fi

if [[ "${DMG:-0}" == "1" ]]; then
    DMG_PATH="build/RustXcode.dmg"
    STAGING="$(mktemp -d)"
    ditto "$APP" "$STAGING/RustXcode.app"
    ln -s /Applications "$STAGING/Applications"
    hdiutil create -volname RustXcode -srcfolder "$STAGING" -ov -format UDZO "$DMG_PATH" >/dev/null
    if [[ -n "${SIGN_IDENTITY:-}" ]]; then
        codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
        if [[ -n "${NOTARY_PROFILE:-}" ]]; then
            notarize "$DMG_PATH"
            xcrun stapler staple "$DMG_PATH"
        fi
    fi
    echo "Built $DMG_PATH"
fi
echo "Built $APP"
