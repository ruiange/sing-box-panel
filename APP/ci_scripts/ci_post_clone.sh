#!/usr/bin/env bash
set -euo pipefail

# Xcode Cloud post-clone hook (located next to APP/NodeSpeed.xcodeproj):
# 1. Ensure Go >= 1.25.5 is installed and build APP/Frameworks/Libbox.xcframework (macos/arm64 + Naive).
# 2. On tag builds (CI_TAG=vX.Y.Z), synchronize MARKETING_VERSION and CURRENT_PROJECT_VERSION
#    across both targets in the ephemeral Xcode Cloud workspace.

log() {
    printf '[ci_post_clone] %s\n' "$*"
}

fail() {
    printf '[ci_post_clone] ERROR: %s\n' "$*" >&2
    exit 1
}

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT="${CI_PRIMARY_REPOSITORY_PATH:-$(cd -- "${SCRIPT_DIR}/../.." && pwd)}"
APP_DIR="${REPO_ROOT}/APP"
PBXPROJ="${APP_DIR}/NodeSpeed.xcodeproj/project.pbxproj"

MIN_GO_VERSION="1.25.5"

go_version_meets_min() {
    local go_bin="$1"
    local raw
    raw=$("$go_bin" version 2>/dev/null | awk '{print $3}' | sed 's/^go//')
    [[ -n "$raw" ]] || return 1
    python3 - "$raw" "$MIN_GO_VERSION" <<'PY'
import re
import sys

def parse(ver):
    m = re.match(r"(\d+)\.(\d+)(?:\.(\d+))?", ver)
    if not m:
        return (0, 0, 0)
    return (int(m.group(1)), int(m.group(2)), int(m.group(3) or 0))

sys.exit(0 if parse(sys.argv[1]) >= parse(sys.argv[2]) else 1)
PY
}

find_valid_go() {
    local candidate
    for candidate in "${GO:-}" "$(command -v go 2>/dev/null || true)" \
        "$HOME"/sdk/go*/bin/go /opt/homebrew/bin/go /usr/local/go/bin/go; do
        if [[ -n "$candidate" && -x "$candidate" ]] && go_version_meets_min "$candidate"; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

install_go_toolchain() {
    local arch go_arch go_ver dl_url tmp_dir target_dir
    arch=$(uname -m)
    case "$arch" in
        arm64|aarch64) go_arch="arm64" ;;
        x86_64) go_arch="amd64" ;;
        *) fail "Unsupported runner architecture: $arch" ;;
    esac

    go_ver=$(curl --fail --silent --show-error --location --max-time 20 "https://go.dev/VERSION?m=text" | head -n 1 | tr -d '\r\n' || true)
    if [[ "$go_ver" =~ ^go[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
        dl_url="https://go.dev/dl/${go_ver}.darwin-${go_arch}.tar.gz"
        target_dir="${HOME}/sdk/${go_ver}"
        if [[ ! -x "${target_dir}/bin/go" ]]; then
            tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/quduoduo-go.XXXXXX")
            log "下载官方 Go 工具链：${dl_url}"
            curl --fail --silent --show-error --location --retry 3 "$dl_url" -o "${tmp_dir}/go.tar.gz"
            mkdir -p -- "${HOME}/sdk"
            rm -rf -- "$target_dir"
            tar -xzf "${tmp_dir}/go.tar.gz" -C "$tmp_dir"
            mv "${tmp_dir}/go" "$target_dir"
            rm -rf -- "$tmp_dir"
        fi
        printf '%s\n' "${target_dir}/bin/go"
        return 0
    fi

    if command -v brew >/dev/null 2>&1; then
        log "回退使用 Homebrew 安装 Go…"
        HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install go
        find_valid_go && return 0
    fi

    fail "无法自动安装 Go >= ${MIN_GO_VERSION}"
}

export GOPATH="${GOPATH:-$HOME/go}"
export GOCACHE="${GOCACHE:-$HOME/Library/Caches/go-build}"

GO_BIN=$(find_valid_go || true)
if [[ -z "$GO_BIN" ]]; then
    GO_BIN=$(install_go_toolchain)
fi
log "使用 Go 工具链：${GO_BIN} ($("$GO_BIN" version))"

if [[ ! -d "${APP_DIR}/Frameworks/Libbox.xcframework" ]]; then
    log "开始构建 Libbox.xcframework (target=macos/arm64)…"
    GO="$GO_BIN" LIBBOX_TARGET="macos/arm64" bash "${APP_DIR}/Scripts/build-libbox.sh"
else
    log "已存在 Libbox.xcframework，跳过重复编译。"
fi

if [[ -n "${CI_TAG:-}" ]]; then
    tag_semver="${CI_TAG#v}"
    tag_semver="${tag_semver#V}"
    if [[ "$tag_semver" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]; then
        build_num="${CI_BUILD_NUMBER:-}"
        log "按 Git Tag (${CI_TAG}) 同步云端构建版本号：MARKETING_VERSION=${tag_semver}, CI_BUILD_NUMBER=${build_num:-unchanged}"
        python3 - "$PBXPROJ" "$tag_semver" "$build_num" <<'PY'
import re
import sys
from pathlib import Path

pbx_path = Path(sys.argv[1])
version = sys.argv[2]
build_num = sys.argv[3].strip()

content = pbx_path.read_text(encoding="utf-8")
content, ver_count = re.subn(
    r"(MARKETING_VERSION = )[^;]+(;)",
    rf"\g<1>{version}\g<2>",
    content,
)
if ver_count < 2:
    raise SystemExit(f"Expected >= 2 MARKETING_VERSION entries, updated {ver_count}")

if build_num.isdigit() and int(build_num) > 0:
    content, build_count = re.subn(
        r"(CURRENT_PROJECT_VERSION = )[^;]+(;)",
        rf"\g<1>{int(build_num)}\g<2>",
        content,
    )
    if build_count < 2:
        raise SystemExit(f"Expected >= 2 CURRENT_PROJECT_VERSION entries, updated {build_count}")

pbx_path.write_text(content, encoding="utf-8")
PY
    else
        log "提示：CI_TAG=${CI_TAG} 非标准 SemVer，保持工程内现有版本号。"
    fi
fi

log "ci_post_clone 完成。"
