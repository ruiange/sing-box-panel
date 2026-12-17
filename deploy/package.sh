#!/usr/bin/env bash
set -euo pipefail

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

arch=${1:-amd64}
if [[ $# -gt 1 || ( "$arch" != amd64 && "$arch" != arm64 ) ]]; then
    fail '用法：bash deploy/package.sh [amd64|arm64]'
fi
panel_version=${PANEL_VERSION:-dev}
if [[ $panel_version != dev && ! $panel_version =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    fail 'PANEL_VERSION 格式须为 v主版本.次版本.修订号，例如 v0.1.3。'
fi

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
go_command=$(command -v "${GO:-go}") || fail '需要 Go 1.26.0 或更新版本，请将 go 加入 PATH，或通过 GO 指定可执行文件。'
if [[ "$go_command" != /* ]]; then
    go_command=$(cd -- "$(dirname -- "$go_command")" && pwd)/$(basename -- "$go_command")
fi
if command -v sha256sum >/dev/null; then
    checksum_command=(sha256sum)
    verify_sha256() { printf '%s  %s\n' "$1" "$2" | sha256sum -c --status -; }
elif command -v shasum >/dev/null; then
    checksum_command=(shasum -a 256)
    verify_sha256() { printf '%s  %s\n' "$1" "$2" | shasum -a 256 -c --status -; }
else
    fail '需要 sha256sum 或 shasum 来生成安装包校验文件。'
fi
for tool in curl unzip tar; do
    command -v "$tool" >/dev/null || fail "需要 ${tool} 工具以打包辅助服务组件。"
done

web_dist="$project/web/dist"
[[ -f "$web_dist/index.html" && -d "$web_dist/assets" ]] || fail '找不到前端构建产物，请先执行 pnpm --dir web build。'
scripts=(install.sh update.sh upgrade.sh repair-node-control.sh)
for script in "${scripts[@]}"; do
    [[ -f "$project/deploy/$script" ]] || fail "找不到 deploy/${script}。"
done

core_module='github.com/sagernet/sing-box'
core_version='v1.14.4'
core_tags='with_gvisor,with_utls,with_v2ray_api,with_quic,with_grpc,with_wireguard'
core_checksum='h1:KV6J8v1zMUu7BZA93nD9HGMmQnNC46VTuYaKEHkP+gA='

xray_version='v26.11.9'
trusttunnel_version='v1.3.1'
if [[ $arch == amd64 ]]; then
    xray_asset='Xray-linux-64.zip'
    xray_sha256='b651f7e1d9966ee2c1b1ee1bf8b52c72771824d3065dce96bbc8bcc19ed95f82'
    trusttunnel_asset="trusttunnel-${trusttunnel_version}-linux-x86_64.tar.gz"
    trusttunnel_sha256='29fd330eafab37eb8ab668dcbd57aa8f99b46e26b268e5dc9b416a483fadca97'
else
    xray_asset='Xray-linux-arm64-v8a.zip'
    xray_sha256='64ed6858982a7f5eb85d88b811089063bd4f17561f4c8f44e0f1dc8e6f6430be'
    trusttunnel_asset="trusttunnel-${trusttunnel_version}-linux-aarch64.tar.gz"
    trusttunnel_sha256='b82795893d50ea1ffe92fe5712d14282a024e87ee968cca25afdc4cb0aae6238'
fi
xray_url="https://github.com/XTLS/Xray-core/releases/download/${xray_version}/${xray_asset}"
trusttunnel_url="https://github.com/TrustTunnel/TrustTunnel/releases/download/${trusttunnel_version}/${trusttunnel_asset}"

fetch_verified() {
    local url=$1 expected_sha=$2 dest=$3 cache_name=$4
    if [[ -n ${UPSTREAM_CACHE_DIR:-} && -f "${UPSTREAM_CACHE_DIR}/${cache_name}" ]]; then
        cp -- "${UPSTREAM_CACHE_DIR}/${cache_name}" "$dest"
    else
        curl --disable --fail --silent --show-error --location --max-redirs 8 \
            --proto '=https' --proto-redir '=https' --connect-timeout 20 --retry 3 \
            --output "$dest" -- "$url"
    fi
    verify_sha256 "$expected_sha" "$dest" || fail "上游产物 SHA-256 校验失败：${cache_name}"
}

output_dir="$project/bin"
mkdir -p -- "$output_dir"
stage=$(mktemp -d "$output_dir/.package.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/bundle"
mkdir -p -- "$bundle/bin" "$bundle/web" "$bundle/deploy" "$bundle/licenses"

printf '构建 Linux %s 面板 %s…\n' "$arch" "$panel_version"
(
    cd -- "$project"
    GOWORK=off CGO_ENABLED=0 GOOS=linux GOARCH="$arch" "$go_command" build \
        -mod=readonly -trimpath -buildvcs=false -ldflags "-s -w -X main.version=$panel_version" \
        -o "$bundle/bin/sing-box-panel" ./cmd/panel
)

printf '校验并构建 sing-box %s…\n' "$core_version"
core_source=$(
    cd -- /
    download=$(GOWORK=off "$go_command" mod download -json "$core_module@$core_version")
    checksum=$(awk -F '"' '$2 == "Sum" {print $4}' <<< "$download")
    [[ "$checksum" == "$core_checksum" ]] || fail "sing-box $core_version 源码校验失败。"
    module_cache=$(GOWORK=off "$go_command" env GOMODCACHE)
    printf '%s/%s@%s\n' "$module_cache" "$core_module" "$core_version"
)
(
    cd -- "$core_source"
    GOWORK=off CGO_ENABLED=0 GOOS=linux GOARCH="$arch" "$go_command" build \
        -mod=readonly -trimpath -buildvcs=false -tags "$core_tags" \
        -ldflags "-s -w -X $core_module/constant.Version=${core_version#v}" \
        -o "$bundle/bin/sing-box-panel-core" ./cmd/sing-box
)

build_companion() {
    local svc=$1 tags=$2
    printf '构建辅助服务 sing-box-panel-%s (Linux %s)…\n' "$svc" "$arch"
    (
        cd -- "$project/services/$svc"
        if [[ -n $tags ]]; then
            GOWORK=off CGO_ENABLED=0 GOOS=linux GOARCH="$arch" "$go_command" build \
                -mod=readonly -trimpath -buildvcs=false -tags "$tags" -ldflags "-s -w" \
                -o "$bundle/bin/sing-box-panel-$svc" .
        else
            GOWORK=off CGO_ENABLED=0 GOOS=linux GOARCH="$arch" "$go_command" build \
                -mod=readonly -trimpath -buildvcs=false -ldflags "-s -w" \
                -o "$bundle/bin/sing-box-panel-$svc" .
        fi
    )
    if [[ -f "$project/services/$svc/LICENSE" ]]; then
        install -m 0644 "$project/services/$svc/LICENSE" "$bundle/licenses/sing-box-panel-$svc-LICENSE"
    fi
}

build_companion openvpn with_gvisor
build_companion mieru ''
build_companion juicity ''
build_companion masque with_gvisor

printf '下载并校验 Xray-core %s (%s)…\n' "$xray_version" "$xray_asset"
fetch_verified "$xray_url" "$xray_sha256" "$stage/$xray_asset" "$xray_asset"
mkdir -p -- "$stage/xray"
unzip -q "$stage/$xray_asset" -d "$stage/xray"
[[ -f "$stage/xray/xray" ]] || fail 'Xray 压缩包中缺少 xray 可执行文件。'
install -m 0755 "$stage/xray/xray" "$bundle/bin/sing-box-panel-xray"
if [[ -f "$stage/xray/LICENSE" ]]; then
    install -m 0644 "$stage/xray/LICENSE" "$bundle/licenses/xray-LICENSE"
fi
cat > "$bundle/licenses/xray-SOURCE.txt" <<EOF
Upstream: https://github.com/XTLS/Xray-core/releases/tag/$xray_version
License: MPL-2.0
Asset: $xray_asset
Download URL: $xray_url
SHA-256: $xray_sha256
EOF

printf '下载并校验 TrustTunnel %s (%s)…\n' "$trusttunnel_version" "$trusttunnel_asset"
fetch_verified "$trusttunnel_url" "$trusttunnel_sha256" "$stage/$trusttunnel_asset" "$trusttunnel_asset"
mkdir -p -- "$stage/trusttunnel"
tar -xzf "$stage/$trusttunnel_asset" -C "$stage/trusttunnel"
tt_bin=$(find "$stage/trusttunnel" -type f -name trusttunnel_endpoint -print -quit)
[[ -n $tt_bin && -f $tt_bin ]] || fail 'TrustTunnel 压缩包中缺少 trusttunnel_endpoint 可执行文件。'
install -m 0755 "$tt_bin" "$bundle/bin/sing-box-panel-trusttunnel"
tt_license=$(find "$stage/trusttunnel" -type f -iname 'LICENSE*' -print -quit)
if [[ -n $tt_license && -f $tt_license ]]; then
    install -m 0644 "$tt_license" "$bundle/licenses/trusttunnel-LICENSE"
fi
cat > "$bundle/licenses/trusttunnel-SOURCE.txt" <<EOF
Upstream: https://github.com/TrustTunnel/TrustTunnel/releases/tag/$trusttunnel_version
License: Apache-2.0
Asset: $trusttunnel_asset
Download URL: $trusttunnel_url
SHA-256: $trusttunnel_sha256
EOF

for script in "${scripts[@]}"; do
    install -m 0755 "$project/deploy/$script" "$bundle/$script"
done
install -m 0644 "$web_dist/index.html" "$bundle/web/index.html"
cp -R -- "$web_dist/assets" "$bundle/web/assets"
if [[ -f "$web_dist/favicon.svg" ]]; then
    install -m 0644 "$web_dist/favicon.svg" "$bundle/web/favicon.svg"
fi
for name in \
    sing-box-panel.service \
    sing-box-panel-node.service \
    sing-box-panel-xray.service \
    sing-box-panel-openvpn.service \
    sing-box-panel-mieru.service \
    sing-box-panel-juicity.service \
    sing-box-panel-trusttunnel.service \
    sing-box-panel-masque.service \
    49-sing-box-panel.rules \
    check-node-restart.sh \
    dsb.sh; do
    install -m 0644 "$project/deploy/$name" "$bundle/deploy/$name"
done
install -m 0644 "$core_source/LICENSE" "$bundle/licenses/sing-box-LICENSE"
cat > "$bundle/licenses/sing-box-SOURCE.txt" <<EOF
Upstream source: https://github.com/SagerNet/sing-box/tree/$core_version
Go module: $core_module@$core_version
Module checksum: $core_checksum
Build environment: GOWORK=off CGO_ENABLED=0 GOOS=linux GOARCH=$arch
Build command: go build -mod=readonly -trimpath -buildvcs=false -tags $core_tags -ldflags "-s -w -X $core_module/constant.Version=${core_version#v}" ./cmd/sing-box
EOF

archive="sing-box-panel-linux-$arch.tar.gz"
COPYFILE_DISABLE=1 tar --format ustar -czf "$stage/$archive" -C "$bundle" "${scripts[@]}" bin web deploy licenses
(
    cd -- "$stage"
    "${checksum_command[@]}" "$archive" > "$archive.sha256"
)
mv -f -- "$stage/$archive" "$output_dir/$archive"
mv -f -- "$stage/$archive.sha256" "$output_dir/$archive.sha256"
printf '安装包：%s/%s\n' "$output_dir" "$archive"
printf 'SHA-256 校验文件：%s/%s.sha256\n' "$output_dir" "$archive"
