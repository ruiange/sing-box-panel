#!/usr/bin/env bash
set -euo pipefail

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
target="${LIBBOX_TARGET:-macos/arm64}"
core_module="github.com/sagernet/sing-box"
core_version="v1.14.4"
gomobile_version="v0.1.12"
libbox_tags="with_gvisor,with_quic,with_utls,with_grpc,with_wireguard,with_openvpn,with_naive_outbound,with_clash_api,with_dhcp,grpcnotrace,badlinkname,tfogo_checklinkname0"
ldflags="-X ${core_module}/constant.Version=${core_version#v} -X runtime.godebugDefault=multipathtcp=0,tlssha1=1 -checklinkname=0 -s -w -buildid="

find_go() {
    if [[ -n "${GO:-}" && -x "${GO}" ]]; then
        printf '%s\n' "${GO}"
        return 0
    fi
    if command -v go >/dev/null 2>&1; then
        command -v go
        return 0
    fi
    local candidate
    for candidate in "$HOME"/sdk/go*/bin/go /opt/homebrew/bin/go /usr/local/go/bin/go; do
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

go_bin=$(find_go) || fail "找不到 Go 工具链，请设置 GO=/path/to/go。"
go_dir=$(dirname -- "$go_bin")
gopath=$("$go_bin" env GOPATH)
gobin="${gopath}/bin"
export PATH="${go_dir}:${gobin}:${PATH}"
export GOWORK=off

printf '使用 Go: %s (%s)\n' "$go_bin" "$("$go_bin" version)"

if [[ ! -x "${gobin}/gomobile" || ! -x "${gobin}/gobind" ]]; then
    printf '安装 sagernet/gomobile@%s 与 gobind…\n' "$gomobile_version"
    "$go_bin" install "github.com/sagernet/gomobile/cmd/gomobile@${gomobile_version}"
    "$go_bin" install "github.com/sagernet/gomobile/cmd/gobind@${gomobile_version}"
fi

stage=$(mktemp -d "${TMPDIR:-/tmp}/quduoduo-libbox.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT

source_zip="${project}/bin/github-release/sing-box-core-${core_version}-source.zip"
if [[ -f "$source_zip" ]]; then
    printf '从本地发行源码包解压 sing-box %s…\n' "$core_version"
    unzip -q "$source_zip" -d "$stage/src"
    core_src="$stage/src/${core_module}@${core_version}"
else
    printf '通过 go mod download 获取 sing-box %s…\n' "$core_version"
    (
        cd -- "$stage"
        "$go_bin" mod download "${core_module}@${core_version}"
    )
    modcache=$("$go_bin" env GOMODCACHE)
    cp -R "${modcache}/${core_module}@${core_version}" "$stage/sing-box"
    chmod -R u+w "$stage/sing-box"
    core_src="$stage/sing-box"
fi

[[ -d "$core_src/experimental/libbox" ]] || fail "找不到 sing-box experimental/libbox 源码目录：$core_src"

out_dir="${project}/APP/Frameworks"
mkdir -p -- "$out_dir"
out_xcframework="${out_dir}/Libbox.xcframework"
rm -rf -- "$out_xcframework"

printf '开始编译 Libbox.xcframework (target=%s)…\n' "$target"
(
    cd -- "$core_src"
    "${gobin}/gomobile" bind -v \
        -target "$target" \
        -libname=box \
        -macosversion=13.0 \
        -trimpath \
        -buildvcs=false \
        -ldflags "$ldflags" \
        -tags "$libbox_tags" \
        -o "$out_xcframework" \
        ./experimental/libbox
)

install -m 0644 "$core_src/LICENSE" "${out_dir}/Libbox-LICENSE"
cat > "${out_dir}/Libbox-SOURCE.txt" <<EOF
Upstream: https://github.com/SagerNet/sing-box/tree/${core_version}
Module: ${core_module}@${core_version}
Target: ${target}
Tags: ${libbox_tags}
Go: $("$go_bin" version)
gomobile: github.com/sagernet/gomobile@${gomobile_version}
EOF

printf '构建完成：%s\n' "$out_xcframework"
