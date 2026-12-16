#!/usr/bin/env bash
# Builds Freefall in release mode and assembles a signed app bundle at build/Freefall.app.
#
#   scripts/build_app.sh             build and sign build/Freefall.app
#   scripts/build_app.sh --install   also copy the app to ~/Applications
#
# Signing: set CODESIGN_IDENTITY to choose an identity. Otherwise the first valid
# "Apple Development" or "Developer ID Application" identity in your keychain is used, and
# failing that the app is signed ad hoc.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_NAME="Freefall"
BUNDLE_ID="app.freefall.mac"
VERSION="0.1.0"
BUILD_NUMBER="1"

BUILD_DIR="$ROOT/build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
ICON_CACHE="$BUILD_DIR/cache/AppIcon.icns"
INSTALL_DIR="$HOME/Applications"

usage() {
    echo "usage: $(basename "$0") [--install]"
    echo "  --install   copy the built app to ~/Applications"
}

install_app=0
for arg in "$@"; do
    case "$arg" in
        --install) install_app=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "error: unknown option: $arg" >&2; usage >&2; exit 2 ;;
    esac
done

for tool in swift codesign iconutil plutil security; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: '$tool' not found. Install the Xcode command line tools: xcode-select --install" >&2
        exit 1
    fi
done

cd "$ROOT"

# --- SDK -------------------------------------------------------------------------------
#
# Newer macOS SDKs declare SwiftUI's @State as a macro. Its compiler plugin ships with Xcode
# but not with the Command Line Tools, so with only the Command Line Tools installed the build
# fails with "plugin for module 'SwiftUIMacros' not found". In that case, build against the
# newest installed SDK that still declares @State as a property wrapper. Set SDKROOT to choose
# the SDK yourself and skip this check.

sdk_declares_state_macro() {
    local interface
    for interface in "$1"/System/Library/Frameworks/SwiftUICore.framework/Versions/A/Modules/SwiftUICore.swiftmodule/*-apple-macos.swiftinterface; do
        if grep -qs 'public macro State(' "$interface"; then
            return 0
        fi
    done
    return 1
}

if [[ -z "${SDKROOT:-}" ]]; then
    developer_dir="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
    default_sdk="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
    if [[ "$developer_dir" == */CommandLineTools && -d "$default_sdk" ]] \
        && sdk_declares_state_macro "$default_sdk" \
        && [[ -z "$(find "$developer_dir/usr/lib/swift" -name '*SwiftUIMacros*' -print -quit 2>/dev/null)" ]]; then
        default_sdk_name="$(basename "$(cd -P "$default_sdk" && pwd)")"
        fallback_sdk=""
        while IFS= read -r sdk; do
            # MacOSX26.sdk and the like are links to a full version; look at each SDK once.
            [[ -L "$sdk" ]] && continue
            if ! sdk_declares_state_macro "$sdk"; then
                fallback_sdk="$sdk"
                break
            fi
        done < <(find "$developer_dir/SDKs" -maxdepth 1 -name 'MacOSX[0-9]*.sdk' 2>/dev/null | sort -V -r)
        if [[ -z "$fallback_sdk" ]]; then
            echo "error: $default_sdk_name declares SwiftUI's @State as a macro, and its compiler plugin" >&2
            echo "error: (SwiftUIMacros) ships with Xcode, not the Command Line Tools." >&2
            echo "error: Install Xcode and select it with 'sudo xcode-select -s /Applications/Xcode.app'," >&2
            echo "error: or set SDKROOT to an older macOS SDK." >&2
            exit 1
        fi
        echo "==> $default_sdk_name needs Xcode's SwiftUI macro plugin, which the Command Line Tools lack;"
        echo "    building with $(basename "$fallback_sdk") instead (set SDKROOT to override)"
        export SDKROOT="$fallback_sdk"
    fi
fi

# --- Compile ---------------------------------------------------------------------------

echo "==> Building $APP_NAME (release)"
swift build -c release --product "$APP_NAME"
BIN_DIR="$(swift build -c release --show-bin-path)"
BINARY="$BIN_DIR/$APP_NAME"
if [[ ! -x "$BINARY" ]]; then
    echo "error: built binary not found at $BINARY" >&2
    exit 1
fi

# --- Icon (cached; delete build/cache to regenerate) ------------------------------------

if [[ ! -f "$ICON_CACHE" ]]; then
    echo "==> Drawing app icon"
    icon_tmp="$(mktemp -d "${TMPDIR:-/tmp}/freefall-icon.XXXXXX")"
    trap 'rm -rf "$icon_tmp"' EXIT
    swift "$SCRIPT_DIR/make_icon.swift" "$icon_tmp/AppIcon.iconset"
    mkdir -p "$(dirname "$ICON_CACHE")"
    iconutil -c icns "$icon_tmp/AppIcon.iconset" -o "$ICON_CACHE"
fi

# --- Bundle ----------------------------------------------------------------------------

echo "==> Assembling $APP_DIR"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BINARY" "$APP_DIR/Contents/MacOS/$APP_NAME"
cp "$ICON_CACHE" "$APP_DIR/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Freefall listens to your voice instructions when you turn on the microphone.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Freefall turns your speech into text on your Mac.</string>
</dict>
</plist>
PLIST
plutil -lint -s "$APP_DIR/Contents/Info.plist"

# --- Sign ------------------------------------------------------------------------------

identity="${CODESIGN_IDENTITY:-}"
identity_label="$identity"
if [[ -z "$identity" ]]; then
    # Lines look like:  1) 0123...ABCD "Apple Development: Name (TEAMID)"
    # Revoked or otherwise broken certificates carry CSSMERR_* and are skipped.
    match="$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -v 'CSSMERR' \
        | grep -E '"(Apple Development|Developer ID Application):' \
        | head -n 1)" || true
    if [[ -n "$match" ]]; then
        identity="$(awk '{ print $2 }' <<<"$match")"
        identity_label="$(sed -E 's/^[^"]*"(.*)"[^"]*$/\1/' <<<"$match")"
    fi
fi

if [[ -z "$identity" ]]; then
    identity="-"
    identity_label="ad hoc"
    echo "warning: no Apple Development or Developer ID identity found; signing ad hoc." >&2
    echo "warning: macOS ties privacy permissions to the signature, so with an ad hoc signature" >&2
    echo "warning: it will ask for Screen Recording, Accessibility and Microphone again after every rebuild." >&2
    echo "warning: Set CODESIGN_IDENTITY or create a free Apple Development certificate in Xcode to avoid this." >&2
fi

echo "==> Signing with $identity_label"
codesign --force --deep --sign "$identity" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

# --- Install (optional) ----------------------------------------------------------------

final_app="$APP_DIR"
if [[ "$install_app" -eq 1 ]]; then
    mkdir -p "$INSTALL_DIR"
    rm -rf "$INSTALL_DIR/$APP_NAME.app"
    ditto "$APP_DIR" "$INSTALL_DIR/$APP_NAME.app"
    final_app="$INSTALL_DIR/$APP_NAME.app"
    echo "==> Installed to $final_app"
fi

echo
echo "Built $final_app"
echo "Run it with:"
echo "  open \"$final_app\""
echo "Freefall has no Dock icon. Press Control-Option-Space (the default shortcut) to show the command bar."
