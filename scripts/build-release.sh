#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

export PVEVIEW_VERSION="${PVEVIEW_VERSION:-1.0}"
OUTPUT_DIR="$ROOT_DIR/dist"
TOOLS_DIR="$ROOT_DIR/.build/dmg-tools"
mkdir -p "$OUTPUT_DIR" "$ROOT_DIR/.build"

if [[ -n "${NOTARY_PROFILE:-}" && -z "${DEVELOPER_ID_APPLICATION:-}" ]]; then
    echo 'NOTARY_PROFILE requires a DEVELOPER_ID_APPLICATION signing identity.' >&2
    exit 1
fi

if [[ ! -x "$TOOLS_DIR/bin/python3" ]]; then
    python3 -m venv "$TOOLS_DIR"
fi
if ! "$TOOLS_DIR/bin/python3" -c 'import ds_store, mac_alias' 2>/dev/null; then
    "$TOOLS_DIR/bin/python3" -m pip install 'ds-store==1.3.1' 'mac-alias==2.2.2'
fi

WORK_DIR="$(mktemp -d "$ROOT_DIR/.build/dmg.XXXXXX")"
MOUNT_POINT="$WORK_DIR/mount"
mounted=0
cleanup() {
    if [[ "$mounted" == 1 ]]; then
        hdiutil detach "$MOUNT_POINT" -quiet || hdiutil detach "$MOUNT_POINT" -force -quiet || return
    fi
    rm -rf -- "$WORK_DIR"
}
trap cleanup EXIT
mkdir "$MOUNT_POINT"

for arch in arm64 x86_64; do
    case "$arch" in
        arm64) platform='Apple Silicon' ;;
        x86_64) platform='Intel' ;;
    esac
    volume_name="PVEView — $platform"
    filename="PVEView-${PVEVIEW_VERSION}-macOS-${arch}.dmg"
    app="$WORK_DIR/$arch/PVEView.app"
    writable_image="$WORK_DIR/$arch-work.dmg"
    image="$WORK_DIR/$filename"

    bash scripts/build-app.sh "$arch" "$app"
    swift scripts/make-dmg-background.swift "$WORK_DIR" "$platform" "$PVEVIEW_VERSION"

    size_mb=$(( $(du -sk "$app" | cut -f1) / 1024 + 40 ))
    hdiutil create -size "${size_mb}m" -fs 'HFS+' -volname "$volume_name" "$writable_image"
    hdiutil attach "$writable_image" -mountpoint "$MOUNT_POINT" -nobrowse -noautoopen -owners off
    mounted=1

    ditto "$app" "$MOUNT_POINT/PVEView.app"
    ln -s /Applications "$MOUNT_POINT/Applications"
    tiffutil -cathidpicheck "$WORK_DIR/background.png" "$WORK_DIR/background@2x.png" -out "$MOUNT_POINT/.background.tiff"
    cp "$app/Contents/Resources/AppIcon.icns" "$MOUNT_POINT/.VolumeIcon.icns"
    xcrun SetFile -a C "$MOUNT_POINT"
    xcrun SetFile -a E "$MOUNT_POINT/PVEView.app"
    "$TOOLS_DIR/bin/python3" scripts/set-dmg-layout.py "$MOUNT_POINT"
    # bless --openfolder is only supported on Intel hosts.
    if [[ "$(uname -m)" == x86_64 ]]; then
        bless --folder "$MOUNT_POINT" --openfolder "$MOUNT_POINT"
    fi
    hdiutil detach "$MOUNT_POINT"
    mounted=0

    hdiutil convert "$writable_image" -format UDZO -imagekey zlib-level=9 -o "$image"
    if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
        codesign --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$image"
        codesign --verify "$image"
    fi
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        xcrun notarytool submit "$image" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$image"
        xcrun stapler validate "$image"
    fi

    hdiutil verify "$image"
    hdiutil attach "$image" -readonly -mountpoint "$MOUNT_POINT" -nobrowse -noautoopen
    mounted=1
    test "$(lipo -archs "$MOUNT_POINT/PVEView.app/Contents/MacOS/PVEView")" = "$arch"
    test "$(readlink "$MOUNT_POINT/Applications")" = /Applications
    test -s "$MOUNT_POINT/.DS_Store"
    test -s "$MOUNT_POINT/.background.tiff"
    codesign --verify --deep --strict "$MOUNT_POINT/PVEView.app"
    hdiutil detach "$MOUNT_POINT"
    mounted=0
done

cd "$WORK_DIR"
images=("PVEView-${PVEVIEW_VERSION}-macOS-arm64.dmg" "PVEView-${PVEVIEW_VERSION}-macOS-x86_64.dmg")
shasum -a 256 "${images[@]}" > SHA256SUMS.txt
mv "${images[@]}" SHA256SUMS.txt "$OUTPUT_DIR/"
ls -lh "$OUTPUT_DIR/"PVEView-"$PVEVIEW_VERSION"-macOS-*.dmg "$OUTPUT_DIR/SHA256SUMS.txt"
