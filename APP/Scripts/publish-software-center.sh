#!/usr/bin/env bash
set -euo pipefail

# Package a signed macOS .app into an Apple Silicon DMG, optionally notarize it,
# and idempotently upload & publish it to AppDownload (https://download.ruiange.work).
#
# Required environment variables (unless --package-only is passed):
#   UPDATE_UPLOAD_TOKEN    Bearer token for download.ruiange.work (injected via Xcode Cloud Secret)
#
# Optional environment variables:
#   APP_DOWNLOAD_BASE_URL  Override software center origin (default: https://download.ruiange.work)
#   APP_PROJECT_KEY        Project key (default: quduoduo)
#   APP_PROJECT_NAME       Project display name (default: 趣多多)
#   RELEASE_CHANNEL        stable | beta | alpha (default: stable)
#   AUTO_PUBLISH           1 to publish after upload, 0 to keep draft (default: 1)
#   DMG_VOLUME_NAME        Volume title shown when mounting DMG (default: 趣多多)
#   DMG_PLAIN              1 to skip visual installer layout and build a plain DMG (default: 0)
#   DMG_BACKGROUND_PATH    Override custom DMG background .tiff/.png path (optional)
#   NOTARY_APPLE_ID + NOTARY_PASSWORD + NOTARY_TEAM_ID
#     OR ASC_KEY_ID + ASC_ISSUER_ID + ASC_KEY_P8_BASE64
#                          Optional notarization credentials for the packaged DMG

fail() {
    printf '[publish-software-center] ERROR: %s\n' "$*" >&2
    exit 1
}

log() {
    printf '[publish-software-center] %s\n' "$*"
}

usage() {
    cat <<'EOF'
Usage: publish-software-center.sh --app <path/to/App.app> [options]

Options:
  --app <path>           Path to built macOS .app bundle (required)
  --version <semver>     Override SemVer version (default: CFBundleShortVersionString)
  --build-number <int>   Override positive integer build number (default: CFBundleVersion)
  --notes-file <path>    UTF-8 release notes file (optional)
  --output-dir <path>    Directory where DMG is created (default: temp dir)
  --package-only         Create and verify DMG locally without uploading
EOF
}

APP_PATH=""
RELEASE_VERSION=""
APP_BUILD_NUMBER=""
RELEASE_NOTES_FILE=""
OUTPUT_DIR=""
PACKAGE_ONLY=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app)
            APP_PATH="${2:-}"
            shift 2
            ;;
        --version)
            RELEASE_VERSION="${2:-}"
            shift 2
            ;;
        --build-number)
            APP_BUILD_NUMBER="${2:-}"
            shift 2
            ;;
        --notes-file)
            RELEASE_NOTES_FILE="${2:-}"
            shift 2
            ;;
        --output-dir)
            OUTPUT_DIR="${2:-}"
            shift 2
            ;;
        --package-only)
            PACKAGE_ONLY=1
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
[[ -d "$APP_PATH" ]] || fail "应用包目录不存在：$APP_PATH"
INFO_PLIST="${APP_PATH}/Contents/Info.plist"
[[ -f "$INFO_PLIST" ]] || fail "缺少 Info.plist：$INFO_PLIST"

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
APP_DOWNLOAD_CLI="${SCRIPT_DIR}/app_download.py"
[[ -r "$APP_DOWNLOAD_CLI" ]] || fail "找不到上传脚本：$APP_DOWNLOAD_CLI"

APP_PROJECT_KEY="${APP_PROJECT_KEY:-quduoduo}"
APP_PROJECT_NAME="${APP_PROJECT_NAME:-趣多多}"
RELEASE_CHANNEL="${RELEASE_CHANNEL:-stable}"
AUTO_PUBLISH="${AUTO_PUBLISH:-1}"
DMG_VOLUME_NAME="${DMG_VOLUME_NAME:-趣多多}"
TARGET_PLATFORM="darwin"
TARGET_ARCH="aarch64"
BUNDLE_TYPE="dmg"
ARTIFACT_KIND="desktop"
VISIBILITY="public"

plist_read() {
    /usr/libexec/PlistBuddy -c "Print :$1" "$INFO_PLIST" 2>/dev/null || true
}

if [[ -z "$RELEASE_VERSION" ]]; then
    RELEASE_VERSION=$(plist_read CFBundleShortVersionString)
fi
RELEASE_VERSION="${RELEASE_VERSION#v}"
RELEASE_VERSION="${RELEASE_VERSION#V}"
[[ "$RELEASE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]] \
    || fail "无效的 SemVer 版本号：$RELEASE_VERSION"

if [[ -z "$APP_BUILD_NUMBER" ]]; then
    APP_BUILD_NUMBER=$(plist_read CFBundleVersion)
fi
[[ "$APP_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] \
    || fail "构建号须为正整数，当前值：${APP_BUILD_NUMBER:-<empty>}"

EXECUTABLE_NAME=$(plist_read CFBundleExecutable)
EXECUTABLE_PATH="${APP_PATH}/Contents/MacOS/${EXECUTABLE_NAME}"
[[ -x "$EXECUTABLE_PATH" ]] || fail "找不到主可执行文件：$EXECUTABLE_PATH"

ARCHS=$(lipo -archs "$EXECUTABLE_PATH" 2>/dev/null || true)
log "应用：$(basename -- "$APP_PATH") | 版本：${RELEASE_VERSION} (Build ${APP_BUILD_NUMBER}) | 架构：${ARCHS:-unknown}"
if [[ "$ARCHS" != *arm64* ]]; then
    fail "目标架构为 darwin/aarch64，但可执行文件不含 arm64（实际：${ARCHS:-unknown}）"
fi

# Show signature authority without failing local dev verification.
if codesign_info=$(codesign -dv --verbose=2 "$APP_PATH" 2>&1); then
    authority=$(printf '%s\n' "$codesign_info" | grep '^Authority=' | head -n 1 || true)
    log "代码签名校验通过：${authority:-<no authority line>}"
else
    log "提示：codesign -dv 返回非零状态，继续打包"
fi

WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/quduoduo-dmg.XXXXXX")
cleanup() {
    rm -rf -- "$WORK_DIR"
}
trap cleanup EXIT

if [[ -n "$OUTPUT_DIR" ]]; then
    mkdir -p -- "$OUTPUT_DIR"
    DMG_PATH="${OUTPUT_DIR}/Quduoduo-${RELEASE_VERSION}-arm64.dmg"
else
    DMG_PATH="${WORK_DIR}/Quduoduo-${RELEASE_VERSION}-arm64.dmg"
fi
rm -f -- "$DMG_PATH"

BUILD_DMG_SCRIPT="${SCRIPT_DIR}/build-dmg.sh"
[[ -r "$BUILD_DMG_SCRIPT" ]] || fail "找不到 DMG 打包脚本：$BUILD_DMG_SCRIPT"

DMG_BUILD_ARGS=(
    --app "$APP_PATH"
    --output "$DMG_PATH"
    --volume-name "$DMG_VOLUME_NAME"
)
if [[ "${DMG_PLAIN:-0}" == "1" ]]; then
    DMG_BUILD_ARGS+=(--plain)
fi
if [[ -n "${DMG_BACKGROUND_PATH:-}" ]]; then
    DMG_BUILD_ARGS+=(--background "$DMG_BACKGROUND_PATH")
fi

log "正在生成带安装视觉引导的 DMG：${DMG_PATH}"
bash "$BUILD_DMG_SCRIPT" "${DMG_BUILD_ARGS[@]}"

[[ -f "$DMG_PATH" && -s "$DMG_PATH" ]] || fail "DMG 生成失败或文件为空：$DMG_PATH"

# Optionally sign DMG itself if a Developer ID Application identity is available in keychain.
if dev_id_identity=$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1); then
    if [[ -n "$dev_id_identity" ]]; then
        log "检测到本地 Developer ID 证书，正在为 DMG 签名…"
        codesign --force --sign "$dev_id_identity" --timestamp "$DMG_PATH"
    fi
fi

# Optional DMG notarization & stapling when credentials are provided via CI secrets.
notarize_dmg_if_configured() {
    if [[ -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" && -n "${ASC_KEY_P8_BASE64:-}" ]]; then
        local key_file="${WORK_DIR}/AuthKey_${ASC_KEY_ID}.p8"
        printf '%s' "$ASC_KEY_P8_BASE64" | base64 --decode > "$key_file"
        chmod 600 "$key_file"
        log "使用 App Store Connect API Key 提交 DMG 公证…"
        xcrun notarytool submit "$DMG_PATH" \
            --key "$key_file" \
            --key-id "$ASC_KEY_ID" \
            --issuer "$ASC_ISSUER_ID" \
            --wait
        rm -f -- "$key_file"
        log "正在为 DMG 装订公证票据（staple）…"
        xcrun stapler staple "$DMG_PATH"
        xcrun stapler validate "$DMG_PATH"
        return 0
    fi

    if [[ -n "${NOTARY_APPLE_ID:-}" && -n "${NOTARY_PASSWORD:-}" && -n "${NOTARY_TEAM_ID:-}" ]]; then
        log "使用 Apple ID 凭据提交 DMG 公证…"
        xcrun notarytool submit "$DMG_PATH" \
            --apple-id "$NOTARY_APPLE_ID" \
            --password "$NOTARY_PASSWORD" \
            --team-id "$NOTARY_TEAM_ID" \
            --wait
        log "正在为 DMG 装订公证票据（staple）…"
        xcrun stapler staple "$DMG_PATH"
        xcrun stapler validate "$DMG_PATH"
        return 0
    fi

    log "未配置额外的 DMG 公证密钥（ASC_KEY_* 或 NOTARY_*），跳过脚本内 DMG 公证（Xcode Cloud 公证后置操作仍会独立公证 .app）。"
}

notarize_dmg_if_configured

DMG_SIZE=$(stat -f '%z' "$DMG_PATH")
DMG_SHA256=$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')
log "DMG 就绪：size=${DMG_SIZE} bytes, sha256=${DMG_SHA256}"

if [[ "$PACKAGE_ONLY" == "1" ]]; then
    log "package-only 模式已完成，跳过上传。"
    exit 0
fi

: "${UPDATE_UPLOAD_TOKEN:?请配置软件中心上传密钥 UPDATE_UPLOAD_TOKEN}"

if [[ -z "$RELEASE_NOTES_FILE" || ! -r "$RELEASE_NOTES_FILE" ]]; then
    RELEASE_NOTES_FILE="${WORK_DIR}/release-notes.txt"
    printf '趣多多 macOS %s (Build %s)\n' "$RELEASE_VERSION" "$APP_BUILD_NUMBER" > "$RELEASE_NOTES_FILE"
fi

inspect_release_state() {
    local status_json="$1"
    python3 - "$RELEASE_VERSION" "$TARGET_PLATFORM" "$TARGET_ARCH" "$BUNDLE_TYPE" "$ARTIFACT_KIND" "$VISIBILITY" "$DMG_SIZE" "$DMG_SHA256" 3<<<"$status_json" <<'PY'
import json
import os
import sys

version, target, arch, bundle_type, artifact_kind, visibility, size_str, sha256 = sys.argv[1:9]
expected_size = int(size_str)
expected_sha = sha256.lower()

with os.fdopen(3, encoding="utf-8") as status_stream:
    payload = json.load(status_stream)
data = payload.get("data")
if isinstance(data, dict):
    releases = data.get("releases") or data.get("items") or []
elif isinstance(data, list):
    releases = data
else:
    releases = []

def norm_ver(v):
    return str(v or "").lstrip("vV").strip()

release = None
for item in releases:
    if isinstance(item, dict) and norm_ver(item.get("version")) == norm_ver(version):
        release = item
        break

if release is None:
    print("ABSENT")
    sys.exit(0)

status = str(release.get("status") or "").lower()
assets = release.get("assets") or []
matched = None
for asset in assets:
    if not isinstance(asset, dict):
        continue
    if (
        str(asset.get("target") or "").lower() == target
        and str(asset.get("arch") or "").lower() == arch
        and str(asset.get("bundleType") or asset.get("bundle_type") or "").lower() == bundle_type
    ):
        matched = asset
        break

if matched is None:
    print(f"{status.upper()}:NO_ASSET")
    sys.exit(0)

asset_kind = str(matched.get("artifactKind") or matched.get("artifact_kind") or "").lower()
asset_vis = str(matched.get("visibility") or "").lower()
asset_size = matched.get("size")
asset_sha = str(matched.get("sha256") or "").lower()

if (
    asset_kind == artifact_kind
    and asset_vis == visibility
    and asset_size == expected_size
    and asset_sha == expected_sha
):
    print(f"{status.upper()}:ASSET_MATCH")
else:
    print(
        f"{status.upper()}:ASSET_MISMATCH "
        f"(kind={asset_kind}, vis={asset_vis}, size={asset_size}, sha256={asset_sha})"
    )
PY
}

log "1/4 登记或确认软件中心项目：key=${APP_PROJECT_KEY}, name=${APP_PROJECT_NAME}"
python3 "$APP_DOWNLOAD_CLI" project --key "$APP_PROJECT_KEY" --name "$APP_PROJECT_NAME" >/dev/null

log "2/4 查询软件中心当前渠道状态（channel=${RELEASE_CHANNEL}）"
status_json=$(python3 "$APP_DOWNLOAD_CLI" status --key "$APP_PROJECT_KEY" --channel "$RELEASE_CHANNEL")
state=$(inspect_release_state "$status_json")
log "版本 ${RELEASE_VERSION} 当前状态：${state}"

case "$state" in
    PUBLISHED:ASSET_MATCH)
        log "该版本已发布且 darwin/aarch64 DMG 大小与 SHA-256 完全一致，幂等跳过。"
        exit 0
        ;;
    PUBLISHED:*)
        fail "版本 ${RELEASE_VERSION} 已发布但远端制品与本次构建不一致（${state}），请使用新版本号发版。"
        ;;
    PENDING:ASSET_MISMATCH*)
        fail "版本 ${RELEASE_VERSION} 草稿中已存在不一致的 darwin/aarch64 DMG（${state}），请在后台处理草稿或使用新版本号。"
        ;;
    PENDING:ASSET_MATCH)
        log "草稿中已存在一致的 darwin/aarch64 DMG，跳过重复上传。"
        ;;
    ABSENT|PENDING:NO_ASSET)
        if [[ "$state" == "ABSENT" ]]; then
            log "3/4 创建版本草稿：version=${RELEASE_VERSION}, buildNumber=${APP_BUILD_NUMBER}"
            python3 "$APP_DOWNLOAD_CLI" draft \
                --key "$APP_PROJECT_KEY" \
                --version "$RELEASE_VERSION" \
                --channel "$RELEASE_CHANNEL" \
                --notes-file "$RELEASE_NOTES_FILE" \
                --build-number "$APP_BUILD_NUMBER" >/dev/null
        else
            log "3/4 草稿已存在但缺少 darwin/aarch64 DMG，补传制品…"
        fi

        if ! python3 "$APP_DOWNLOAD_CLI" upload \
            --key "$APP_PROJECT_KEY" \
            --version "$RELEASE_VERSION" \
            --channel "$RELEASE_CHANNEL" \
            --target "$TARGET_PLATFORM" \
            --arch "$TARGET_ARCH" \
            --bundle-type "$BUNDLE_TYPE" \
            --artifact-kind "$ARTIFACT_KIND" \
            --visibility "$VISIBILITY" \
            --artifact "$DMG_PATH" >/dev/null; then
            log "上传命令返回失败，重新查询 status 核对是否已写入…"
            retry_status=$(python3 "$APP_DOWNLOAD_CLI" status --key "$APP_PROJECT_KEY" --channel "$RELEASE_CHANNEL")
            retry_state=$(inspect_release_state "$retry_status")
            case "$retry_state" in
                PENDING:ASSET_MATCH|PUBLISHED:ASSET_MATCH)
                    log "status 核对确认制品已成功写入且 SHA-256 一致（${retry_state}）。"
                    ;;
                *)
                    fail "上传失败且 status 核对未通过：${retry_state}"
                    ;;
            esac
        fi
        ;;
    *)
        fail "版本 ${RELEASE_VERSION} 处于不可继续状态：${state}"
        ;;
esac

if [[ "$AUTO_PUBLISH" == "1" ]]; then
    log "4/4 公开发布版本 ${RELEASE_VERSION}（channel=${RELEASE_CHANNEL}）"
    python3 "$APP_DOWNLOAD_CLI" publish \
        --key "$APP_PROJECT_KEY" \
        --version "$RELEASE_VERSION" \
        --channel "$RELEASE_CHANNEL" >/dev/null
    final_status=$(python3 "$APP_DOWNLOAD_CLI" status --key "$APP_PROJECT_KEY" --channel "$RELEASE_CHANNEL")
    final_state=$(inspect_release_state "$final_status")
    [[ "$final_state" == "PUBLISHED:ASSET_MATCH" ]] \
        || fail "发布后状态核对未通过：${final_state}"
    log "发布完成并已核对 SHA-256（${DMG_SHA256}）。"
else
    final_status=$(python3 "$APP_DOWNLOAD_CLI" status --key "$APP_PROJECT_KEY" --channel "$RELEASE_CHANNEL")
    final_state=$(inspect_release_state "$final_status")
    log "AUTO_PUBLISH=0，制品已留在草稿并核对完成（${final_state}）。"
fi
