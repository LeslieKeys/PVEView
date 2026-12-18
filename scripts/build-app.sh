#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="${1:-$(uname -m)}"
APP_DIR="${2:-$ROOT_DIR/dist/PVEView.app}"
VERSION="${PVEVIEW_VERSION:-1.0.4}"
case "$ARCH" in
    arm64|x86_64) ;;
    *) echo "Unsupported architecture: $ARCH" >&2; exit 1 ;;
esac
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    echo "Invalid version: $VERSION" >&2
    exit 1
fi
SCRATCH_DIR="$ROOT_DIR/.build"
if [[ "$ARCH" != "$(uname -m)" ]]; then
    SCRATCH_DIR="$SCRATCH_DIR/release-$ARCH"
fi
BUILD_OPTIONS=(-c release --force-resolved-versions --scratch-path "$SCRATCH_DIR" --triple "$ARCH-apple-macosx13.0")
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

cd "$ROOT_DIR"
swift build "${BUILD_OPTIONS[@]}"
BIN_DIR="$(swift build "${BUILD_OPTIONS[@]}" --show-bin-path)"
if [[ "$(lipo -archs "$BIN_DIR/PVEView")" != "$ARCH" ]]; then
    echo "Build did not produce a $ARCH executable" >&2
    exit 1
fi

ICON_WORK_DIR="$(mktemp -d "$ROOT_DIR/.build/icon.XXXXXX")"
trap 'rm -f "$ICON_WORK_DIR/PVEView.iconset/"*.png; rmdir "$ICON_WORK_DIR/PVEView.iconset" "$ICON_WORK_DIR" 2>/dev/null || true' EXIT
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
ditto "$BIN_DIR/PVEView" "$MACOS_DIR/PVEView"
ditto "$BIN_DIR/PVEView_PVEView.bundle" "$RESOURCES_DIR/PVEView_PVEView.bundle"
swift scripts/make-icon.swift "$ICON_WORK_DIR/PVEView.iconset"
iconutil -c icns "$ICON_WORK_DIR/PVEView.iconset" -o "$RESOURCES_DIR/AppIcon.icns"

LICENSES_DIR="$RESOURCES_DIR/ThirdPartyLicenses"
mkdir -p "$LICENSES_DIR/spice-html5"
cp LICENSE "$RESOURCES_DIR/LICENSE"
cp THIRD_PARTY_NOTICES.md "$RESOURCES_DIR/THIRD_PARTY_NOTICES.md"
cp Vendor/spice-html5/COPYING Vendor/spice-html5/COPYING.LESSER "$LICENSES_DIR/spice-html5/"
for checkout in "$SCRATCH_DIR/checkouts/"*; do
    dependency_dir="$LICENSES_DIR/${checkout##*/}"
    for license in "$checkout"/LICENSE* "$checkout"/NOTICE*; do
        [[ -f "$license" ]] || continue
        mkdir -p "$dependency_dir"
        cp "$license" "$dependency_dir/"
    done
done

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>PVEView</string>
    <key>CFBundleIdentifier</key><string>com.pveview.app</string>
    <key>CFBundleName</key><string>PVEView</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>${VERSION//./}</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSLocalNetworkUsageDescription</key><string>PVEView 仅在本机回环接口接收 SPICE WebSocket 客户端连接。</string>
    <key>NSDownloadsFolderUsageDescription</key><string>PVEView 需要访问下载文件夹，以便在 SPICE 连接建立后自动删除包含短时票据的 .vv 连接文件，或在您选择时共享该目录。</string>
    <key>NSDesktopFolderUsageDescription</key><string>PVEView 仅在您打开桌面上的 .vv 文件或将桌面设为 SPICE 共享目录时访问桌面文件夹。</string>
    <key>NSDocumentsFolderUsageDescription</key><string>PVEView 仅在您打开文稿中的 .vv 文件或将文稿设为 SPICE 共享目录时访问文稿文件夹。</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>SPICE Connection File</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Default</string>
            <key>LSItemContentTypes</key><array><string>com.pveview.vv</string></array>
            <key>CFBundleTypeExtensions</key><array><string>vv</string></array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>com.pveview.vv</string>
            <key>UTTypeDescription</key><string>SPICE Connection File</string>
            <key>UTTypeConformsTo</key><array><string>public.data</string><string>public.plain-text</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>vv</string></array></dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

plutil -lint "$CONTENTS_DIR/Info.plist"
if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$APP_DIR"
else
    codesign --force --sign - "$APP_DIR"
fi
codesign --verify --deep --strict "$APP_DIR"
echo "Built $APP_DIR"
