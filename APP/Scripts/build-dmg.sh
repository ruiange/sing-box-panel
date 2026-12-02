#!/usr/bin/env bash
set -euo pipefail

# Build a styled macOS DMG installer with:
# - HiDPI Retina (1x + 2x TIFF) glassmorphic drag-to-Applications visual guide
# - Headless Finder .DS_Store layout (window bounds, background image, icon positions)
# - Custom .VolumeIcon.icns disk volume icon
#
# Designed to work identically on local developer Macs and headless Xcode Cloud runners
# without requiring Finder GUI, AppleScript, or third-party tools.

log() {
    printf '[build-dmg] %s\n' "$*"
}

fail() {
    printf '[build-dmg] ERROR: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: build-dmg.sh --app <path/to/App.app> --output <path/to/output.dmg> [options]

Options:
  --app <path>           Path to built macOS .app bundle (required)
  --output <path>        Destination .dmg file path (required)
  --volume-name <name>   Mounted volume title (default: 趣多多)
  --background <path>    Override background .tiff/.png path (default: rendered via Swift)
  --appiconset <path>    Optional .appiconset fallback for custom volume icon
  --plain                Skip visual layout and create a plain UDZO DMG
EOF
}

APP_PATH=""
OUTPUT_DMG=""
VOLUME_NAME="${DMG_VOLUME_NAME:-趣多多}"
BACKGROUND_OVERRIDE="${DMG_BACKGROUND_PATH:-}"
APPICONSET_PATH=""
PLAIN_MODE=0

# Layout metrics (kept in sync with APP/Scripts/render-dmg-background.swift)
WINDOW_X=220
WINDOW_Y=140
WINDOW_WIDTH=660
WINDOW_HEIGHT=448   # 420pt content + 28pt standard titlebar (no toolbar/status/pathbar)
ICON_SIZE=112
TEXT_SIZE=13
APP_ICON_X=176
APP_ICON_Y=204
APPS_ICON_X=484
APPS_ICON_Y=204

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app)
            APP_PATH="${2:-}"
            shift 2
            ;;
        --output)
            OUTPUT_DMG="${2:-}"
            shift 2
            ;;
        --volume-name)
            VOLUME_NAME="${2:-}"
            shift 2
            ;;
        --background)
            BACKGROUND_OVERRIDE="${2:-}"
            shift 2
            ;;
        --appiconset)
            APPICONSET_PATH="${2:-}"
            shift 2
            ;;
        --plain)
            PLAIN_MODE=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            fail "Unknown argument: $1"
            ;;
    esac
done

[[ -n "$APP_PATH" ]] || fail "请通过 --app 指定 .app 路径"
[[ -d "$APP_PATH" ]] || fail "应用包不存在：$APP_PATH"
[[ -n "$OUTPUT_DMG" ]] || fail "请通过 --output 指定目标 DMG 路径"

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
RENDER_SCRIPT="${SCRIPT_DIR}/render-dmg-background.swift"
DSSTORE_SCRIPT="${SCRIPT_DIR}/generate-dmg-dsstore.py"
DEFAULT_APPICONSET="${SCRIPT_DIR}/../NodeSpeed/Sources/Assets.xcassets/AppIcon.appiconset"

APP_BASENAME=$(basename -- "$APP_PATH")
OUTPUT_DIR=$(dirname -- "$OUTPUT_DMG")
mkdir -p -- "$OUTPUT_DIR"

WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/quduoduo-dmg-build.XXXXXX")
# Resolve /var -> /private/var symlink so mount paths match exactly.
WORK_DIR=$(cd -P -- "$WORK_DIR" && pwd)
MOUNT_POINT=""
ATTACHED_DEVICE=""

detach_mount() {
    local target="$1"
    local dev="${2:-}"
    if [[ -z "$target" && -z "$dev" ]]; then
        return 0
    fi
    local attempt
    for attempt in 1 2 3 4 5; do
        if [[ -n "$dev" ]]; then
            if hdiutil detach -quiet "$dev" 2>/dev/null; then
                return 0
            fi
        fi
        if [[ -n "$target" ]]; then
            if hdiutil detach -quiet "$target" 2>/dev/null; then
                return 0
            fi
        fi
        # Confirm whether already detached.
        if [[ -n "$target" ]] && ! mount | grep -Fq "on ${target} "; then
            if [[ -z "$dev" ]] || ! hdiutil info 2>/dev/null | grep -Fq "$dev"; then
                return 0
            fi
        fi
        sleep 1
    done
    if [[ -n "$dev" ]]; then
        hdiutil detach -force -quiet "$dev" 2>/dev/null || true
    fi
    if [[ -n "$target" ]]; then
        hdiutil detach -force -quiet "$target" 2>/dev/null || true
    fi
}

cleanup() {
    detach_mount "$MOUNT_POINT" "$ATTACHED_DEVICE"
    rm -rf -- "$WORK_DIR"
}
trap cleanup EXIT

STAGING="${WORK_DIR}/staging"
mkdir -p -- "$STAGING"

# Preserve symlinks, permissions, extended attributes, and code signature.
ditto "$APP_PATH" "${STAGING}/${APP_BASENAME}"
ln -s /Applications "${STAGING}/Applications"

if [[ "$PLAIN_MODE" == "1" ]]; then
    log "以精简模式生成 DMG：${OUTPUT_DMG}"
    rm -f -- "$OUTPUT_DMG"
    hdiutil create \
        -volname "$VOLUME_NAME" \
        -srcfolder "$STAGING" \
        -ov \
        -format UDZO \
        -imagekey zlib-level=9 \
        "$OUTPUT_DMG" >/dev/null
    [[ -f "$OUTPUT_DMG" && -s "$OUTPUT_DMG" ]] || fail "DMG 生成失败：$OUTPUT_DMG"
    exit 0
fi

[[ -r "$DSSTORE_SCRIPT" ]] || fail "缺少 .DS_Store 生成脚本：$DSSTORE_SCRIPT"

# 1. Prepare HiDPI background image (.background/background.tiff)
mkdir -p -- "${STAGING}/.background"
BG_FILENAME="background.tiff"
if [[ -n "$BACKGROUND_OVERRIDE" ]]; then
    [[ -f "$BACKGROUND_OVERRIDE" ]] || fail "指定的背景图不存在：$BACKGROUND_OVERRIDE"
    ext="${BACKGROUND_OVERRIDE##*.}"
    BG_FILENAME="background.${ext}"
    cp -f -- "$BACKGROUND_OVERRIDE" "${STAGING}/.background/${BG_FILENAME}"
    log "使用自定义 DMG 背景图：${BACKGROUND_OVERRIDE}"
else
    [[ -r "$RENDER_SCRIPT" ]] || fail "缺少背景渲染脚本：$RENDER_SCRIPT"
    log "正在渲染 Retina DMG 安装引导背景图（${WINDOW_WIDTH}×420 @1x/@2x）…"
    SWIFT_CACHE="${WORK_DIR}/swift-cache"
    mkdir -p -- "$SWIFT_CACHE"
    CLANG_MODULE_CACHE_PATH="$SWIFT_CACHE" \
        swift -module-cache-path "$SWIFT_CACHE" \
        "$RENDER_SCRIPT" "${STAGING}/.background/${BG_FILENAME}" >/dev/null
fi

# 2. Prepare custom disk volume icon (.VolumeIcon.icns)
prepare_volume_icon() {
    local dest="$1"
    local bundled_icns="${APP_PATH}/Contents/Resources/AppIcon.icns"
    if [[ -f "$bundled_icns" ]]; then
        cp -f -- "$bundled_icns" "$dest"
        log "已复用应用内置图标作为卷图标：AppIcon.icns"
        return 0
    fi

    local iconset_src="${APPICONSET_PATH:-$DEFAULT_APPICONSET}"
    if [[ ! -d "$iconset_src" ]]; then
        log "提示：未找到 AppIcon.icns 或 AppIcon.appiconset，跳过自定义卷图标。"
        return 1
    fi

    if python3 - "$iconset_src" "$dest" <<'PY'
import struct
import sys
from pathlib import Path

src = Path(sys.argv[1])
dest = Path(sys.argv[2])
mapping = [
    ("icon_16x16_1x.png", b"icp4"),
    ("icon_16x16_2x.png", b"ic11"),
    ("icon_32x32_1x.png", b"icp5"),
    ("icon_32x32_2x.png", b"ic12"),
    ("icon_128x128_1x.png", b"ic07"),
    ("icon_128x128_2x.png", b"ic13"),
    ("icon_256x256_1x.png", b"ic08"),
    ("icon_256x256_2x.png", b"ic14"),
    ("icon_512x512_1x.png", b"ic09"),
    ("icon_512x512_2x.png", b"ic10"),
]
chunks = bytearray()
count = 0
for fn, ostype in mapping:
    p = src / fn
    if p.is_file():
        raw = p.read_bytes()
        chunks.extend(ostype)
        chunks.extend(struct.pack(">I", len(raw) + 8))
        chunks.extend(raw)
        count += 1
if count == 0:
    raise SystemExit(1)
dest.write_bytes(b"icns" + struct.pack(">I", len(chunks) + 8) + bytes(chunks))
PY
    then
        log "已从 AppIcon.appiconset 生成自定义卷图标（.VolumeIcon.icns）"
        return 0
    fi
    return 1
}

HAS_VOLUME_ICON=0
if prepare_volume_icon "${STAGING}/.VolumeIcon.icns"; then
    HAS_VOLUME_ICON=1
fi

# 3. Create temporary read-write HFS+ DMG so HFS+ CNIDs and volume metadata are real
STAGING_KB=$(du -sk "$STAGING" | awk '{print $1}')
DMG_MB=$(( (STAGING_KB / 1024) + 48 ))
RW_DMG="${WORK_DIR}/rw.dmg"

log "正在创建临时可读写 HFS+ 镜像（${DMG_MB} MB，卷标：${VOLUME_NAME}）…"
hdiutil create \
    -fs HFS+ \
    -volname "$VOLUME_NAME" \
    -size "${DMG_MB}m" \
    -srcfolder "$STAGING" \
    -ov \
    -format UDRW \
    "$RW_DMG" >/dev/null

# 4. Attach headlessly and write .DS_Store (with native pBBk bookmark + Alias v2),
#    visibility flags, and custom volume icon flag.
CANONICAL_VOL_MOUNT="/Volumes/${VOLUME_NAME}"
if [[ ! -e "$CANONICAL_VOL_MOUNT" ]]; then
    log "正在无头挂载镜像至标准卷路径并写入 Finder 布局元数据（.DS_Store）…"
    ATTACH_OUTPUT=$(hdiutil attach \
        -readwrite \
        -noverify \
        -noautoopen \
        -nobrowse \
        "$RW_DMG")
    ATTACHED_DEVICE=$(printf '%s\n' "$ATTACH_OUTPUT" | awk '/^\/dev\// {print $1; exit}')
    MOUNT_POINT=$(printf '%s\n' "$ATTACH_OUTPUT" | awk -F'\t' 'NF >= 3 && $3 != "" {print $3; exit}')
else
    MOUNT_POINT="${WORK_DIR}/mnt"
    mkdir -p -- "$MOUNT_POINT"
    log "检测到 ${CANONICAL_VOL_MOUNT} 已占用，改用临时挂载点写入 Finder 布局元数据…"
    ATTACH_OUTPUT=$(hdiutil attach \
        -readwrite \
        -noverify \
        -noautoopen \
        -nobrowse \
        -mountpoint "$MOUNT_POINT" \
        "$RW_DMG")
    ATTACHED_DEVICE=$(printf '%s\n' "$ATTACH_OUTPUT" | awk '/^\/dev\// {print $1; exit}')
fi
[[ -n "$ATTACHED_DEVICE" && -n "$MOUNT_POINT" && -d "$MOUNT_POINT" ]] \
    || fail "无法识别挂载设备或挂载点：$ATTACH_OUTPUT"

# Generate native macOS URL bookmark ('book') for Finder's pBBk record (headless, zero GUI)
PBBK_FILE="${WORK_DIR}/pbbk.bin"
SWIFT_CACHE="${WORK_DIR}/swift-cache"
mkdir -p -- "$SWIFT_CACHE"
PBBK_ARGS=()
if CLANG_MODULE_CACHE_PATH="$SWIFT_CACHE" swift -module-cache-path "$SWIFT_CACHE" - \
    "${MOUNT_POINT}/.background/${BG_FILENAME}" "$PBBK_FILE" <<'SWIFT'
import Foundation
let args = CommandLine.arguments
let targetURL = URL(fileURLWithPath: args[1])
let outURL = URL(fileURLWithPath: args[2])
let data = try targetURL.bookmarkData(
    options: [],
    includingResourceValuesForKeys: nil,
    relativeTo: nil
)
try data.write(to: outURL, options: .atomic)
SWIFT
then
    PBBK_ARGS=(--pbbk "$PBBK_FILE")
    log "已生成原生 macOS 背景图 Bookmark（pBBk：$(stat -f '%z' "$PBBK_FILE") bytes）"
else
    log "提示：生成原生 pBBk Bookmark 失败，将仅使用 Alias v2 背景引用。"
fi

# Hide helper assets
chflags hidden "${MOUNT_POINT}/.background" 2>/dev/null || true
if command -v SetFile >/dev/null 2>&1; then
    SetFile -a V "${MOUNT_POINT}/.background" 2>/dev/null || true
fi

if [[ "$HAS_VOLUME_ICON" == "1" && -f "${MOUNT_POINT}/.VolumeIcon.icns" ]]; then
    chflags hidden "${MOUNT_POINT}/.VolumeIcon.icns" 2>/dev/null || true
    if command -v SetFile >/dev/null 2>&1; then
        SetFile -a V "${MOUNT_POINT}/.VolumeIcon.icns" 2>/dev/null || true
        SetFile -a C "$MOUNT_POINT" 2>/dev/null || true
    elif command -v xattr >/dev/null 2>&1; then
        # Set kHasCustomIcon (0x0400) at byte offset 8 in 32-byte com.apple.FinderInfo
        xattr -wx com.apple.FinderInfo \
            "0000000000000000040000000000000000000000000000000000000000000000" \
            "$MOUNT_POINT" 2>/dev/null || true
    fi
fi

# Generate and verify binary .DS_Store referencing real HFS+ CNIDs & native pBBk bookmark
python3 "$DSSTORE_SCRIPT" \
    --mount-root "$MOUNT_POINT" \
    --volume-name "$VOLUME_NAME" \
    --background "${MOUNT_POINT}/.background/${BG_FILENAME}" \
    ${PBBK_ARGS[@]+"${PBBK_ARGS[@]}"} \
    --window-x "$WINDOW_X" \
    --window-y "$WINDOW_Y" \
    --window-width "$WINDOW_WIDTH" \
    --window-height "$WINDOW_HEIGHT" \
    --icon-size "$ICON_SIZE" \
    --text-size "$TEXT_SIZE" \
    --icon "${APP_BASENAME}=${APP_ICON_X},${APP_ICON_Y}" \
    --icon "Applications=${APPS_ICON_X},${APPS_ICON_Y}" \
    --icon ".background=160,560" \
    --icon ".VolumeIcon.icns=320,560" \
    --icon ".fseventsd=480,560" \
    --verify

# Remove Spotlight/FSEvents artifacts if macOS created them during mount
rm -rf -- "${MOUNT_POINT}/.fseventsd" "${MOUNT_POINT}/.Trashes" 2>/dev/null || true

sync
detach_mount "$MOUNT_POINT" "$ATTACHED_DEVICE"
MOUNT_POINT=""
ATTACHED_DEVICE=""

# 5. Convert to compressed read-only UDZO DMG
log "正在压缩转换为最终只读 DMG：${OUTPUT_DMG}"
rm -f -- "$OUTPUT_DMG"
hdiutil convert "$RW_DMG" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -ov \
    -o "$OUTPUT_DMG" >/dev/null

[[ -f "$OUTPUT_DMG" && -s "$OUTPUT_DMG" ]] || fail "最终 DMG 生成失败或为空：$OUTPUT_DMG"
log "精美安装引导 DMG 构建完成：${OUTPUT_DMG} ($(stat -f '%z' "$OUTPUT_DMG") bytes)"
