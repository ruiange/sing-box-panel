# 开发与部署参考

趣多多流量冠军的日常安装、升级和面板操作见 [使用指南](../README.md)。

- 管理后台使用 React、Ant Design Pro、Ant Design Charts、TypeScript、Vite 和 pnpm。
- Go 管理接口返回 `{code,data,message}`，`code: 0` 表示成功。订阅端点返回客户端所需的原始格式。
- SQLite 保存设备、流量、访问记录和采集游标。OpenAPI 规范位于 `/openapi.yaml`，Scalar 页面位于 `/docs`。

## 本地开发

需要 Go 1.26 或更新的兼容版本、Node.js 22.12+ 和 pnpm 11。可用 `PANEL_NODE_MODE=disabled` 先开发管理流程。此模式可操作设备，采集状态为等待，订阅接口在节点配置后可用。

```bash
export PANEL_ADMIN_PASSWORD='自行设置至少 12 字节的开发密码'
export PANEL_NODE_MODE=disabled
export PANEL_DEV_ORIGIN=http://127.0.0.1:5173
go run ./cmd/panel
```

另开终端启动网页，访问 `http://127.0.0.1:5173`。

```bash
pnpm --dir web install --frozen-lockfile
pnpm --dir web dev
```

管理接口和文档也可直接访问 `http://127.0.0.1:8080/docs`。Scalar 页面从 CDN 加载固定版本的脚本。

## 打包、离线部署与修复

在有 Go 和前端构建产物的机器上打包。如果 `web/dist` 尚未生成，先运行 `pnpm --dir web install --frozen-lockfile` 和 `pnpm --dir web build`。

```bash
bash deploy/package.sh amd64
# ARM VPS 改用 bash deploy/package.sh arm64
```

将 `bin/sing-box-panel-linux-amd64.tar.gz` 上传到 VPS，在上传目录执行：

```bash
mkdir sing-box-panel-install
tar -xzf sing-box-panel-linux-amd64.tar.gz -C sing-box-panel-install
cd sing-box-panel-install
sudo bash install.sh --http --multiprotocol 203.0.113.10
```

把 `203.0.113.10` 换成你的实际公网 IP。执行 `install.sh --http 公网IP` 可只启用 VLESS Reality，此时需要放行 TCP `9443` 和 `8443`。HTTP 模式下管理员和订阅客户端都需要访问后台端口，建议将管理访问限制在可信来源。自定义端口时，在地址后依次追加节点起始端口和网页端口。IPv6 在访问地址中使用方括号。

使用在线引导脚本时也可手动指定公网 IP。将 README 安装命令末尾的 `bash -c "$sbp"` 改为 `bash -c "$sbp" -- 203.0.113.10`，并换成服务器实际地址。需要自定义端口时，继续追加节点起始端口和网页端口。例如 `bash -c "$sbp" -- 203.0.113.10 18443 19443`。

默认 IP + HTTP 安装完成后，可从网页[加开域名 HTTPS](#域名-https-配置)。若希望首次安装就只使用 HTTPS，执行 `sudo bash install.sh 公网IP`（省略 `--http`），或 `sudo bash install.sh panel.example.com`。IP 模式的后台仍使用 `9443`，域名模式用标准 HTTPS 端口 `443`。两种 HTTPS 模式均须放行 TCP `443` 进行证书验证和续期，以及 `8443` 用于设备连接。域名的 DNS 记录应全部指向这台 VPS，Cloudflare DNS 使用「仅 DNS」。IP 模式在启动时申请证书，域名模式在首次访问时申请证书。执行 HTTPS 安装即同意 [Let’s Encrypt 服务条款](https://letsencrypt.org/repository/)。

脚本安装预编译产物，自动生成管理员密码和 Reality 密钥，并启动面板及专用节点。服务器需要 `iproute2`、`openssl` 及支持 JavaScript 规则的 `polkitd`，一键引导脚本会按需安装这些依赖。

安装脚本面向首次部署，遇到已有同名配置或端口占用会停止。数据位于 `/var/lib/sing-box-panel`。管理员密码在 `/etc/sing-box-panel/panel.env` 中，文件由 root 读取。服务未就绪时可运行 `sudo journalctl -u sing-box-panel.service -u sing-box-panel-node.service -u polkit -n 80`。

如果旧版安装后面板日志显示 `sing-box 应用配置失败: exit status 1`，并确认 systemd 沙箱的 `NoNewPrivileges` 阻止了 `sudo`，可从修复后的安装包解压并运行 `sudo bash repair-node-control.sh`。脚本会备份环境文件，并将节点重启切换到 polkit 授权，沿用原有数据库、面板密码和节点凭据。

离线升级时，先校验安装包的 SHA-256 并解包，再在包目录运行 `sudo bash update.sh`。脚本沿用已安装实例的配置，并在升级前备份状态。

## 域名 HTTPS 配置

网页「网站设置 → 域名与证书」适用于直接用公网 IP + HTTP 访问的面板。它在原有入口之外提供一个 TCP `443` 的 HTTPS 入口。已经用环境变量启动为 HTTPS，或通过 Nginx、Caddy 等反向代理访问的实例，继续在原有部署层管理域名和证书。

- **自动申请和续期：** A/AAAA 记录须指向能够访问本机面板的公网地址；如果同时发布 IPv4 和 IPv6 记录，两条线路都要能访问 TCP `443`。云安全组、系统防火墙和有 NAT 时的端口转发均需允许该端口，且不能有其他服务占用。Let’s Encrypt 通过 [TLS-ALPN-01](https://letsencrypt.org/docs/challenge-types/#tls-alpn-01) 直接连接 `443` 验证域名，因此 Cloudflare 等服务应使用「仅 DNS」。申请失败时先核对解析结果和端口是否能从外部访问，再查看 `journalctl -u sing-box-panel.service -n 80 --no-pager`。
- **导入自己的证书：** 先通过可用的 HTTPS 域名入口登录，再导入 PEM 格式的完整证书链（如 `fullchain.pem`）和配套的未加密私钥（如 `privkey.pem`）。面板会检查域名、有效期和私钥是否匹配，页面可查看证书到期时间。证书由外部签发和续期，续期后需要重新导入。公网 HTTP 页面不接收私钥。

面板将网页设置及证书保存在面板数据目录中，标准部署为 `/var/lib/sing-box-panel`，备份时应一并保留。切换到 HTTPS 地址后需要重新登录。维护期间可继续用原 IP + HTTP 地址进入后台或关闭域名访问；已发出的 IP 订阅链接仍有效，面板上新复制的订阅和二维码使用当前配置的地址。停用或更换域名后，通过旧域名下载订阅的客户端需换用新的地址。

## GitHub 自动发布

先推送待发布的提交，再推送形如 `vX.Y.Z` 的版本标签，触发 [发布工作流](../.github/workflows/release.yml)。GitHub Actions 构建前端、运行 Go 测试，并构建 Linux `amd64` 和 `arm64` 两个安装包。工作流在 amd64 上验证新机安装和从 `v0.1.3` 原地升级，并将标签写入面板二进制及引导脚本，使引导使用同一 Release 的安装包与校验文件。

两种架构的安装包、各自的 `.tar.gz.sha256`、`install-from-release.sh` 和对应的 sing-box 核心源码上传完成后，工作流公开该 Release 并将其标记为 Latest。需要手动选择发行版或镜像仓库时，可在引导脚本中使用 `--version` 或 `--repo`。

## 节点协议与端口

下表列出多协议模式下的全部 28 个可选节点（E01–E13 原有 13 个节点 + N01–N15 新增 15 个节点）。需求设计、兼容性基线与验收记录见 [28 个节点开发交接](protocol-expansion.md)。

新服务器使用一键安装或 `install.sh --multiprotocol` 即可启用。已安装的单协议面板可使用安装包内的 `sudo bash upgrade.sh` 开启多协议；已有 13 节点实例可通过 `sudo dsb 4` 或 `update.sh` 原地升级到 28 节点。脚本先备份环境、节点配置、数据库和二进制，再启用多协议并等待全部服务就绪。原面板地址、设备、VLESS Reality 的 UUID、Reality 密钥、既有凭据和订阅 URL 保留。核心重载时连接会短暂中断。升级成功后，在客户端刷新当前订阅。

| 编号 | 默认端口 | 传输 | 节点 | 承载服务 |
| --- | --- | --- | --- | --- |
| E01 | 8443 | TCP | VLESS Reality / XTLS Vision | `sing-box-panel-core` |
| E02 | 8444 | UDP | Hysteria2 | `sing-box-panel-core` |
| E03 | 8445 | UDP | TUIC v5 | `sing-box-panel-core` |
| E04 | 8446 | TCP | ShadowTLS v3 + Shadowsocks | `sing-box-panel-core` |
| E05 | 8447 | TCP、UDP | Shadowsocks | `sing-box-panel-core` |
| E06 | 8448 | TCP | Trojan | `sing-box-panel-core` |
| E07 | 8449 | TCP | VMess WebSocket | `sing-box-panel-core` |
| E08 | 8450 | TCP | VLESS WebSocket TLS | `sing-box-panel-core` |
| E09 | 8451 | TCP | VLESS H2 Reality | `sing-box-panel-core` |
| E10 | 8452 | TCP | VLESS gRPC Reality | `sing-box-panel-core` |
| E11 | 8453 | TCP | AnyTLS | `sing-box-panel-core` |
| E12 | 8454 | TCP | Naive HTTP/2 | `sing-box-panel-core` |
| E13 | 8455 | UDP | Naive HTTP/3 | `sing-box-panel-core` |
| N01 | 8456 | UDP | WireGuard | `sing-box-panel-core` |
| N04 | 8457 | TCP | VLESS TCP TLS | `sing-box-panel-core` |
| N05 | 8458 | TCP | Trojan WebSocket TLS | `sing-box-panel-core` |
| N06 | 8459 | TCP | Trojan gRPC TLS | `sing-box-panel-core` |
| N07 | 8460 | TCP | VLESS HTTPUpgrade TLS | `sing-box-panel-core` |
| N09 | 8461 | UDP | Hysteria 1 | `sing-box-panel-core` |
| N10 | 8462 | TCP | HTTPS Proxy | `sing-box-panel-core` |
| N02 | 8463 | TCP | Snell v5 | `sing-box-panel-core` |
| N03 | 8464 | TCP | Snell v6 | `sing-box-panel-core` |
| N08 | 8465 | TCP、UDP | OpenVPN（UDP / TCP） | `sing-box-panel-openvpn` |
| N11 | 8466 | TCP | VLESS XHTTP | `sing-box-panel-xray` |
| N12 | 8467 | TCP、UDP | Mieru（TCP / UDP） | `sing-box-panel-mieru` |
| N13 | 8468 | UDP | Juicity | `sing-box-panel-juicity` |
| N14 | 8469 | TCP、UDP | TrustTunnel（HTTP/2 / HTTP/3） | `sing-box-panel-trusttunnel` |
| N15 | 8470 | TCP、UDP | MASQUE（CONNECT-UDP / CONNECT-IP） | `sing-box-panel-masque` |

默认节点端口如上，若原安装指定了不同的基准端口（上限 `65508`），额外节点在基准端口后依次加 1 到 27；本机回环统计端口从 `127.0.0.1:10085` 起连续占用 7 个端口（`10085–10091`，不对外开放）。HTTP 面板仍可走 `9443`，这些协议不要求服务器开放 `443`。所有 7 个服务均以同一个设备 ID 独立维护游标并汇总到设备用量与实时速率。节点使用独立保存在数据目录中的证书，OpenVPN 单独维护 `node-tls/openvpn/` 下的 CA 与 `tls-crypt` 密钥。

Shadowrocket 可使用原有链接，或在基础订阅 URL 后加 `/shadowrocket`。多协议订阅保留原有前 5 项固定顺序（Hysteria2、VLESS Reality 仅显示设备名、TUIC、AnyTLS、Trojan）及原有 13 项次序，新增支持项追加在后。

各订阅只导出对应客户端可表达的协议：
- **sing-box**（含 macOS 客户端）：导出 24 项（21 个 outbound + 3 个 endpoint：WireGuard、OpenVPN UDP、OpenVPN TCP）。其中 Naive 需要 `with_naive_outbound`，WireGuard 需要 `with_gvisor,with_wireguard`，OpenVPN 需要 `with_openvpn`。
- **Clash / Mihomo**：导出 24 项（含 WireGuard、VLESS TCP TLS / HTTPUpgrade / XHTTP、Trojan WS / gRPC、Hysteria 1、HTTPS Proxy、Snell v6、Mieru TCP/UDP、TrustTunnel H2/H3；不含 Naive、Snell v5、OpenVPN、Juicity、MASQUE）。
- **v2rayN / Shadowrocket**：导出所有标准分享链接支持的协议（含 WireGuard、VLESS TCP/HTTPUpgrade/XHTTP、Trojan WS/gRPC、Hysteria 1、HTTPS Proxy、Snell v5/v6、Juicity 等）。
- **独立配置下载**：`/sub/{token}/{format}` 额外支持 `wireguard`（`.conf`）、`openvpn-udp` / `openvpn-tcp`（`.ovpn`）、`trusttunnel` / `trusttunnel-h3`（`.toml`）、`trusttunnel-uri`（`tt://` 深链）、`masque`（`.json`）。

## 手动部署和已有反向代理

1. 从 [sing-box 上游](https://github.com/SagerNet/sing-box/tree/v1.14.4) 构建经过验证的 v1.14.4。在源码目录运行下列命令，安装到 `/usr/local/bin/sing-box-panel-core`。确认 `version` 的 Tags 中有 `with_gvisor`、`with_utls`、`with_v2ray_api`、`with_quic`、`with_grpc` 和 `with_wireguard`，并与现有核心使用不同路径。

   ```bash
   go build -tags with_gvisor,with_utls,with_v2ray_api,with_quic,with_grpc,with_wireguard -o sing-box-panel-core ./cmd/sing-box
   ./sing-box-panel-core version
   ./sing-box-panel-core generate reality-keypair
   openssl rand -hex 8
   ```

2. 在本仓库构建面板和前端，将二进制安装到 `/usr/local/bin/sing-box-panel`，将 `web/dist` 的内容放到 `/opt/sing-box-panel/web`。

   ```bash
   mkdir -p bin
   go build -o bin/sing-box-panel ./cmd/panel
   pnpm --dir web install --frozen-lockfile
   pnpm --dir web build
   ```

3. 创建系统用户和组 `sing-box-panel`，将 [部署模板](../deploy/) 中的面板、主节点及 6 个辅助节点 `.service` 安装到 `/etc/systemd/system/`（辅助服务二进制放到 `/usr/local/bin/sing-box-panel-{xray,openvpn,mieru,juicity,trusttunnel,masque}` 后会自动发现）。把 `panel.env.example` 复制到 `/etc/sing-box-panel/panel.env`，权限设为 `0600`，所有者为 root。填写管理员密码、面板 HTTPS 地址、节点公网 IP 或域名、Reality 握手域名、私钥及 short ID。订阅的 Reality 公钥由私钥推导。`PANEL_REALITY_HANDSHAKE_HOST` 默认与握手域名相同。
4. 安装 `polkitd`，将 `deploy/49-sing-box-panel.rules` 以 `0644` 权限安装到 `/etc/polkit-1/rules.d/`。该规则仅授权 `sing-box-panel` 系统账户重启 `sing-box-panel-node.service` 与 6 个辅助节点服务。可执行文件、systemd unit、环境文件和 polkit 规则均由 root 管理。默认使用非特权端口 8443，若使用低于 1024 的端口，须为节点 unit 配置 `CAP_NET_BIND_SERVICE`。默认 Web 和统计端口只接受本机连接，公网仅开放管理端口与节点端口。`deploy/Caddyfile.example` 可作反向代理参考。只有代理会覆盖 `X-Real-IP` 且面板端口仅本机开放时，才设 `PANEL_TRUST_LOCAL_PROXY=true` 以按真实地址限制登录尝试。
5. 如需管理菜单，从仓库根目录运行 `sudo install -m 0755 -o root -g root deploy/dsb.sh /usr/local/bin/dsb`。本地编译且未注入发布版本时，`dsb 1` 显示 `dev`。
6. 执行 `sudo systemctl daemon-reload` 与 `sudo systemctl enable --now sing-box-panel.service`。面板首次启动会写入配置并启动节点服务。`journalctl -u sing-box-panel.service -u sing-box-panel-node.service` 可查看日志。

环境变量的可选项包括 `PANEL_DEV_ORIGIN`、`PANEL_REALITY_PUBLIC_KEY`（同时提供时校验与私钥匹配）、`PANEL_REALITY_HANDSHAKE_PORT`（默认 `443`）和 `PANEL_NODE_CONTROL`。部署模板使用 `PANEL_NODE_CONTROL=systemctl`。旧的 `sudo` 模式保留给自行配置节点重启权限的部署。修改核心路径或配置路径时，请同步修改节点 unit。配置和数据库所在目录应由服务账户独占写权限。

## 数据保存与采集

- Go 使用不清零的 gRPC 累计值，增量和游标在同一数据库事务中保存。配置发布前先采集，成功重载后重建采集基线。节点异常退出时，上次成功采集后的流量可能漏记。流量计在采集时按配置时区归属日期，跨零点的一个采集间隔可能落入新的一天。
- 节点生成的路由拒绝向回环地址和常见私网地址转发。订阅 URL 含访问凭据，生产反向代理应避免记录 `/sub/` 路径。备份时使用 SQLite 备份工具，或在停止面板后备份数据库文件。

## 后端验证

```bash
go test -count=1 ./...
go vet ./...
(cd services/openvpn && go vet -tags with_gvisor ./...)
(cd services/mieru && go vet ./...)
(cd services/juicity && go vet ./... && go test -count=1 ./...)
(cd services/masque && go vet -tags with_gvisor ./...)
TEST_SING_BOX_BINARY=/path/to/sing-box-panel-core go test ./...
TEST_SING_BOX_MULTIPROTOCOL_BINARY=/path/to/sing-box-panel-core go test ./internal/node -run TestMultiProtocolWithoutDevices
TEST_FULL_SING_BOX_BINARY=/path/to/sing-box-with-naive-outbound TEST_REALITY_TARGET=https://1.1.1.1/cdn-cgi/trace go test ./internal/panel -run TestTrafficThroughEveryProfile
TEST_SING_BOX_BINARY=/path/to/sing-box-panel-core TEST_SING_BOX_CLIENT_BINARY=/path/to/sing-box-full TEST_MIHOMO_BINARY=/path/to/mihomo TEST_AUX_BIN_DIR=/path/to/aux-bins TEST_REALITY_TARGET=https://1.1.1.1/cdn-cgi/trace go test -v ./internal/panel -run 'TestAll28ProtocolsSubscriptionAndMihomoValidation|TestAuxiliaryServicesRealE2E'
```
