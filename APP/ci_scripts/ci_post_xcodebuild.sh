#!/usr/bin/env bash
set -euo pipefail

# Xcode Cloud post-xcodebuild hook (located next to APP/NodeSpeed.xcodeproj):
# On successful archive builds triggered by a Git tag (CI_TAG=vX.Y.Z), locate the
# Developer ID signed macOS .app, package it into an Apple Silicon DMG, and publish
# it to AppDownload (https://download.ruiange.work).

log() {
    printf '[ci_post_xcodebuild] %s\n' "$*"
}

fail() {
    printf '[ci_post_xcodebuild] ERROR: %s\n' "$*" >&2
    exit 1
}

if [[ "${CI_XCODEBUILD_ACTION:-}" != "archive" ]]; then
    log "跳过：CI_XCODEBUILD_ACTION=${CI_XCODEBUILD_ACTION:-<empty>}（仅 archive 后上传）。"
    exit 0
fi

if [[ "${CI_XCODEBUILD_EXIT_CODE:-0}" != "0" ]]; then
    log "跳过：xcodebuild archive 退出码为 ${CI_XCODEBUILD_EXIT_CODE}。"
    exit 0
fi

if [[ -z "${CI_TAG:-}" && "${FORCE_APP_DOWNLOAD_UPLOAD:-0}" != "1" ]]; then
    log "跳过上传：当前构建未由 Git Tag 触发（CI_TAG 为空）。如需分支测试上传可设置 FORCE_APP_DOWNLOAD_UPLOAD=1。"
    exit 0
fi

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT="${CI_PRIMARY_REPOSITORY_PATH:-$(cd -- "${SCRIPT_DIR}/../.." && pwd)}"
PUBLISH_SCRIPT="${REPO_ROOT}/APP/Scripts/publish-software-center.sh"
[[ -x "$PUBLISH_SCRIPT" ]] || fail "找不到或不可执行上传脚本：$PUBLISH_SCRIPT"

find_app_bundle() {
    local candidate="$1"
    if [[ -z "$candidate" || ! -e "$candidate" ]]; then
        return 1
    fi
    if [[ -d "$candidate" && "$candidate" == *.app ]]; then
        printf '%s\n' "$candidate"
        return 0
    fi
    if [[ -d "$candidate" ]]; then
        local found
        found=$(find "$candidate" -maxdepth 3 -type d -name '*.app' | head -n 1 || true)
        if [[ -n "$found" ]]; then
            printf '%s\n' "$found"
            return 0
        fi
    fi
    return 1
}

SIGNED_APP_PATH=""
if SIGNED_APP_PATH=$(find_app_bundle "${CI_DEVELOPER_ID_SIGNED_APP_PATH:-}"); then
    log "定位到 Developer ID 签名应用包：${SIGNED_APP_PATH}"
elif SIGNED_APP_PATH=$(find_app_bundle "${CI_ARCHIVE_PATH:-}/Products/Applications"); then
    log "警告：未检测到 CI_DEVELOPER_ID_SIGNED_APP_PATH，回退使用 Archive 内应用包：${SIGNED_APP_PATH}"
    log "请在 Xcode Cloud 工作流中确认 Archive - macOS 已配置为 Developer ID / 公证分发。"
else
    fail "找不到导出的 .app（CI_DEVELOPER_ID_SIGNED_APP_PATH=${CI_DEVELOPER_ID_SIGNED_APP_PATH:-<empty>}, CI_ARCHIVE_PATH=${CI_ARCHIVE_PATH:-<empty>}）"
fi

NOTES_FILE=$(mktemp "${TMPDIR:-/tmp}/quduoduo-notes.XXXXXX")
cleanup() {
    rm -f -- "$NOTES_FILE"
}
trap cleanup EXIT

generate_release_notes() {
    local tag="${CI_TAG:-}"
    if [[ -n "$tag" ]] && git -C "$REPO_ROOT" rev-parse --verify "refs/tags/${tag}" >/dev/null 2>&1; then
        local annotation
        annotation=$(git -C "$REPO_ROOT" tag -l --format='%(contents)' "$tag" 2>/dev/null | sed '/^[[:space:]]*$/d' || true)
        if [[ -n "$annotation" ]]; then
            printf '%s\n' "$annotation" > "$NOTES_FILE"
            return 0
        fi
        local prev_tag
        prev_tag=$(git -C "$REPO_ROOT" describe --tags --abbrev=0 "${tag}^" 2>/dev/null || true)
        if [[ -n "$prev_tag" ]]; then
            {
                printf '趣多多 macOS %s\n\n变更记录（自 %s 起）：\n' "${tag#v}" "$prev_tag"
                git -C "$REPO_ROOT" log --no-merges --pretty=format:'- %s' "${prev_tag}..${tag}" -- APP/ || true
            } > "$NOTES_FILE"
            return 0
        fi
    fi
    printf '趣多多 macOS %s (Build %s)\n' "${CI_TAG:-$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo dev)}" "${CI_BUILD_NUMBER:-1}" > "$NOTES_FILE"
}

generate_release_notes

: "${UPDATE_UPLOAD_TOKEN:?请先在 Xcode Cloud 工作流环境变量中配置密文 UPDATE_UPLOAD_TOKEN}"

export APP_PROJECT_KEY="${APP_PROJECT_KEY:-quduoduo}"
export APP_PROJECT_NAME="${APP_PROJECT_NAME:-趣多多}"
export RELEASE_CHANNEL="${RELEASE_CHANNEL:-stable}"
export AUTO_PUBLISH="${AUTO_PUBLISH:-1}"

ARGS=(--app "$SIGNED_APP_PATH" --notes-file "$NOTES_FILE")
if [[ -n "${CI_TAG:-}" ]]; then
    ARGS+=(--version "${CI_TAG#v}")
fi
if [[ -n "${CI_BUILD_NUMBER:-}" && "${CI_BUILD_NUMBER}" =~ ^[1-9][0-9]*$ ]]; then
    ARGS+=(--build-number "$CI_BUILD_NUMBER")
fi

log "开始打包 DMG 并上传发布至软件中心（project=${APP_PROJECT_KEY}, channel=${RELEASE_CHANNEL}, auto_publish=${AUTO_PUBLISH}）…"
bash "$PUBLISH_SCRIPT" "${ARGS[@]}"
log "ci_post_xcodebuild 完成。"
