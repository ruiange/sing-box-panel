# 趣多多流量冠军 · 28 个节点开发交接

> **当前进度 · 2026-12-18**　仓库已包含 28 项服务端配置，清单以 `internal/node/manifest.go` 为准。下文的「尚未开发」描述的是交接时的历史基线。N11 VLESS XHTTP 和 N14 TrustTunnel 的访问目标记录尚未接入。各服务流量采集现可独立保存，单个服务故障时仍保留其他服务的计数，设备变更继续要求采集完整。实际协议连通、撤销和计量仍需使用对应核心进行端到端验收。可通过 `TEST_XRAY_BINARY` 运行 Xray 配置校验测试。

> **接手结论**　保留现有 13 个节点，完整接入下表 15 个新增节点。用户已确认全部都要，分批开发时也要保留全部范围。此次交接只整理需求，15 项均未开发。
>
> **代码基线**　2026-12-17，`sing-box-panel` 的 `v0.1.16`，提交 `a48eda5`。本文中的“现有”指该版本源码。接手时先核对实际分支、标签和工作区，不能据此推定某台服务器或客户端已经升级。

## 1. 下一位 AI 从哪里开始

1. 阅读 [用户手册](../README.md) 和 [开发与部署参考](development.md)。如果项目根目录有 `AGENTS.md` 和 `PROJECT_CONTEXT.md`，也先阅读。这两份文件在交接机器上被 Git 本地排除，重新克隆后可能不存在。旧记录里的版本、端口及源码状态以实际检出版本为准。
2. 先运行 `git status --short --branch --untracked-files=all` 和 `git describe --tags --always`。交接时 `APP/Installer/`、Xcode 工程与 Scheme、DMG 脚本、云构建脚本和 `APP/README.md` 中有独立的本地安装器工作。保留这些改动，遇到同文件时按差异块处理。
3. **收到开发指令后**，先为现有 13 项建立可重复的回归基线，再按第 6 节推进。不要要求用户重新挑选协议。探索技术方案时，明确区分“服务端能运行”“客户端能导入”“已真实连通并正确计量”。
4. 全程使用中文。Web 和 Node.js 使用 pnpm。前端默认只改源码，用户明确要求验证、构建部署或推送时才做对应检查。管理接口变更同步更新 OpenAPI 和 Scalar 文档。
5. 用户要求推送时先验证构建，失败则修复并重新验证。仅在明确要求打标签发版时统一更新版本号，先推分支，再推标签。GitHub Release、macOS 云发布和服务器部署分别核验。本文件不授权修改生产数据、推送、打标签、发包或部署。

**计数口径**　按用户可选的节点配置计数。14 类新增方案中 Snell v5、v6 分列，得到 15 项。OpenVPN 的 TCP/UDP 及同一方案的不同客户端编码不重复计数。ShadowTLS 前置出站、选择器和内部转发也不另计。目标为全项目覆盖 28 项，各客户端按实际兼容情况展示子集。

## 2. 现有 13 项 · 全部保留

端口基准 `PANEL_NODE_PORT` 默认为 `8443`。已有自定义基准时保留偏移及原协议映射。下表按端口列出，Shadowrocket 的推荐顺序见第 4 节。

| 编号 | 现有节点 | 默认端口 | 传输 | 回归重点 |
| --- | --- | --- | --- | --- |
| E01 | VLESS Reality / XTLS Vision | 8443 | TCP | 原始分享链接、UUID、Reality 参数与仅显示设备名的行为 |
| E02 | Hysteria2 | 8444 | UDP | 原认证、TLS 和小火箭首选位置 |
| E03 | TUIC v5 | 8445 | UDP | UUID、密码及各客户端的字段顺序 |
| E04 | ShadowTLS v3 + Shadowsocks | 8446 | TCP | 外层与内层绑定，客户端显示为一个可选节点 |
| E05 | Shadowsocks 2022 | 8447 | TCP、UDP | 现有加密方法、两种传输和设备凭据 |
| E06 | Trojan | 8448 | TCP | 原 TLS 直连仍可用，与新增 WS、gRPC 分开 |
| E07 | VMess WebSocket | 8449 | TCP | 路径、Host 和 VMess UUID |
| E08 | VLESS WebSocket TLS | 8450 | TCP | 路径、TLS 校验和节点名称 |
| E09 | VLESS H2 Reality | 8451 | TCP | HTTP/2 传输及 Reality 参数 |
| E10 | VLESS gRPC Reality | 8452 | TCP | gRPC 服务名及 Reality 参数 |
| E11 | AnyTLS | 8453 | TCP | 设备密码和 TLS 校验 |
| E12 | Naive HTTP/2 | 8454 | TCP | 独立账号、HTTP/2 和客户端 Naive 能力 |
| E13 | Naive HTTP/3 | 8455 | UDP | HTTP/3、QUIC 和客户端 Naive 能力 |

保留单协议安装模式。旧单协议实例仍能只使用 E01，既有多协议实例在扩展失败或回退时仍能使用 E01–E13。

## 3. 新增 15 项 · 全部纳入开发

下表是逐项工作清单。**接入方向是工程建议**，具体版本、端口、分发格式和第三方实现按联调结果确定。每行都需要通过第 7 节的通用验收。表中只写该项额外要验证的内容。

### 3.1 现有 sing-box 技术体系内的 10 项

Linux 打包脚本固定 sing-box `v1.14.4`，当前标签为 `with_utls,with_v2ray_api,with_quic,with_grpc`。macOS 的 Libbox 有单独的构建标签。两端均需按实际编译能力核对，尤其是 WireGuard、OpenVPN。优先对照 [固定版本源码](https://github.com/SagerNet/sing-box/tree/v1.14.4) 和实际二进制，在线文档可能已描述更高版本。

| 编号 | 待接入节点 | 接入方向 | 该项验收重点 |
| --- | --- | --- | --- |
| N01 | [WireGuard](https://sing-box.sagernet.org/en/docs/configuration/endpoint/wireguard/) | UDP，使用 endpoint，核对 `with_wireguard` | 每台设备有独立 peer、公钥和隧道地址。验证地址不冲突、设备停用后不能重连、流量能按 peer 归属 |
| N02 | [Snell v5](https://sing-box.sagernet.org/en/docs/configuration/inbound/snell/) | TCP，多用户入站。该内核不提供 v5 的 QUIC 代理模式 | 验证服务端 v5 与 [sing-box v4 出站](https://sing-box.sagernet.org/en/docs/configuration/outbound/snell/) 的对应关系及 `userkey`。小火箭需单独实测，不能用 v2 的导入结果代替 |
| N03 | [Snell v6](https://sing-box.sagernet.org/en/docs/configuration/inbound/snell/) | TCP，独立版本配置 | 检查 v6 密钥约束、模式参数、用户隔离，确认不会被解析成 N02 |
| N04 | [VLESS TCP TLS](https://sing-box.sagernet.org/en/docs/configuration/inbound/vless/) | TCP，标准 TLS | 检查证书信任、服务器名称和 UUID，订阅中不携带 E01 的 Reality 参数 |
| N05 | [Trojan WS TLS](https://sing-box.sagernet.org/en/docs/configuration/inbound/trojan/) | TCP，WebSocket + TLS | 校验 Host、路径、认证和 TLS，确认 E06 仍可独立使用 |
| N06 | Trojan gRPC TLS | TCP，gRPC + TLS | 校验服务名、HTTP/2 协商与客户端传输字段，避免与 E10 混淆 |
| N07 | [VLESS HTTPUpgrade TLS](https://sing-box.sagernet.org/en/docs/configuration/shared/v2ray-transport/) | TCP，HTTPUpgrade + TLS | 独立校验传输类型、Host、路径与证书，不能按 WebSocket 导出 |
| N08 | [OpenVPN](https://sing-box.sagernet.org/en/docs/configuration/endpoint/openvpn-server/) | 服务端 endpoint，核对 `with_openvpn`。分别验证 TCP、UDP | 核对客户端证书或账号、地址池、撤销与按设备计量。验证独立配置文件导入，记录两种传输的测试结果 |
| N09 | [Hysteria 1](https://sing-box.sagernet.org/en/docs/configuration/inbound/hysteria/) | UDP，原版 Hysteria | 单独处理认证、上下行参数与 TLS，验证导入后不会被识别成 Hysteria2 |
| N10 | [HTTPS Proxy](https://sing-box.sagernet.org/en/docs/configuration/inbound/http/) | TCP，HTTP 代理开启 TLS | 强制设备认证，验证无凭据及错误凭据被拒绝，验证 HTTPS CONNECT 和服务端证书校验 |

### 3.2 需要评估额外服务或内核升级的 5 项

以下五项与 N01–N10 同等纳入交付范围。先核实可用版本、许可证、双架构制品、客户端能力、按用户统计接口和撤销机制。若所选实现只能提供全局流量，保留该项为“计量待解决”，继续评估可按设备归属的实现。

| 编号 | 待接入节点 | 候选实现 | 该项验收重点 |
| --- | --- | --- | --- |
| N11 | VLESS XHTTP | [Xray-core 的 XHTTP](https://github.com/XTLS/Xray-core/discussions/4113) 或兼容实现 | 验证服务端与客户端的传输模式、路径、TLS 及用户统计。不与 N07 混用 |
| N12 | Mieru | [Mieru 上游](https://github.com/enfein/mieru) 的服务端 | 验证 TCP、UDP 配置的实际支持范围，测试多设备认证、撤销和按用户计量 |
| N13 | Juicity | [Juicity 上游](https://github.com/juicity/juicity) 的服务端 | 验证 QUIC 连接、证书、设备认证和重连后的计量连续性 |
| N14 | TrustTunnel | [TrustTunnel 上游](https://github.com/TrustTunnel/TrustTunnel) 的服务端 | 分别核实 HTTP/2、HTTP/3 支持、证书要求、客户端配置格式及账号撤销 |
| N15 | MASQUE | 评估支持目标模式的 [sing-box MASQUE Server](https://sing-box.sagernet.org/en/docs/configuration/endpoint/masque-server/) 或独立实现 | 先确定客户端与服务端共有的模式。区分 [CONNECT-UDP](https://www.rfc-editor.org/rfc/rfc9298.html) 与 [CONNECT-IP](https://www.rfc-editor.org/rfc/rfc9484.html)，分别记录实际可用范围 |

**新端口尚未定案。** 前期曾建议默认基准下给 WireGuard、VLESS TCP TLS、Trojan WS TLS、Trojan gRPC TLS 分别预留 `8456–8459`。这四个端口只是草案，当前安装器尚未分配。其余端口、同一协议多种传输是否需要独立监听，均按最终实现登记。不要根据清单编号直接推导端口或提前要求用户放行。

## 4. 订阅与客户端如何兼容

### 现有行为必须保留

- `GET /sub/{token}` 和 `GET /sub/{token}/{format}` 继续可用。旧链接无格式或以 `/v2ray` 结尾，且 User-Agent 包含 Shadowrocket 时，仍走小火箭格式。未知格式、已停用设备和失效令牌返回 404。
- 小火箭、v2rayN、Clash/Mihomo 和 sing-box 的订阅按统一固定优先级排列，支持的前五项依次为 **Hysteria2 → VLESS Reality → TUIC → AnyTLS → Trojan**。完整顺序维护在 `internal/panel/subscription_order.go`。各格式只包含自身支持的协议，ShadowTLS 辅助链接保持原有顺序。固定顺序与客户端测速优选是两种功能，节点监听端口保持不变。
- 轮换订阅令牌后，所有旧下载地址失效，已导入节点的认证凭据保持不变。停用设备需要在所有运行服务撤销对应身份。重命名设备仅影响展示，不能按设备名关联流量。
- 区分面板地址、订阅下载地址、节点连接地址和 TLS 服务器名。当前启用面板 HTTPS 域名后，`subscriptionEndpoint()` 会将原本为 IP 的节点主机替换为生效域名。IPv6 备用下载地址取决于直连 HTTP 监听和公网 IPv6 判定，不能由此推断节点已经支持 IPv6。
- `GET /api/devices/{id}/subscription` 的 `url` 和可选 `ipv6Url`、`POST /api/devices/{id}/rotate-subscription`、`GET /api/devices/{id}/subscription-qr?format=…&address=ipv6` 要联动。桌面和移动端复制的地址要与同一选择下的二维码内容一致。

### 客户端验收基线

以下数量取自 `v0.1.16` 的多协议导出逻辑与测试断言。实际导入、认证和流量归属要分开验收。

| 客户端 | 现有入口及计数 | 新增协议接入时核对 |
| --- | --- | --- |
| Shadowrocket | `/shadowrocket`，Base64 编码的 13 条链接 | 分享格式、版本、证书字段、显示顺序、刷新后能否重新连接 |
| Clash Meta / Mihomo | `/clash`，11 个代理，当前不导出两个 Naive | 代理组只引用实际输出的节点，使用目标版本检查配置 |
| sing-box | `/sing-box`，15 个 outbound，选择器中 13 项 | 去掉辅助项再计数。检查 endpoint、传输依赖和编译能力，包括 Naive 出站 |
| v2rayN | `/v2ray`，13 个节点及 2 个 ShadowTLS 辅助项 | 验证核心选择、代理链、依赖引用和特殊字符转义 |
| 趣多多 macOS | 读取 sing-box 订阅，使用自建 Libbox | 同步解析、模型、配置生成、Packet Tunnel、测速及自动优选，不能只增加展示名称 |

为每项记录“客户端 + 版本 + 实际核心 + 导入方式 + 测试结果”。不能表达的条目要按客户端过滤，单项失败不得破坏整份订阅。若需要独立配置文件，例如 OpenVPN 的 `.ovpn`，先定义受控下载与撤销方式，不能将文件内容直接混进现有链接列表。

## 5. 源码入口与容易漏改的位置

| 工作范围 | 从这里读起 | 接手要点 |
| --- | --- | --- |
| 配置、身份与端口 | [面板多协议配置](../internal/panel/profiles.go)、[节点配置](../internal/node/config.go)、[节点组合和凭据](../internal/node/profiles.go) | `configureProfiles`、`NewProfiles`、`Device.Credentials`、`renderProfiles`。保留原有凭据派生规则，区分入站与 endpoint |
| 设备变更和失败恢复 | [面板服务](../internal/panel/service.go)、[节点应用流程](../internal/node/node.go) | `changeDevice`、`applyLocked`、`Node.Apply`。增加服务后覆盖预检、应用、就绪、部分失败恢复和断线重试 |
| 订阅与二维码 | [订阅生成](../internal/panel/subscription.go)、[域名处理](../internal/panel/access.go)、[二维码](../internal/panel/qr.go) | 分别检查 `shadowrocketLinks`、`v2rayLinks`、`clashConfig`、`clashAdditional`、`singBoxConfig`。端口排序与展示排序分开维护 |
| 统计和访问记录 | [核心采样](../internal/node/stats.go)、[流量存储](../internal/store/traffic.go)、[实时流量](../internal/panel/live.go)、[访问记录](../internal/panel/destinations.go) | 当前以 `device_` 加设备 ID 关联用户，按累计计数差落库。外部服务要有独立基线和重启识别 |
| 管理接口和 Web | [接口路由](../internal/panel/http.go)、[OpenAPI](../internal/panel/openapi.yaml)、[前端 API](../web/src/api.ts)、[桌面订阅](../web/src/components/DeviceDialogs.tsx)、[移动订阅](../web/src/mobile/MobileDeviceDetails.tsx)、[二维码组件](../web/src/components/SubscriptionQR.tsx) | 管理接口继续返回 `{code,data,message}`。订阅、图片、WebSocket 保留原格式。新增节点不自动等于新增订阅格式 |
| macOS | [订阅解析](../APP/NodeSpeed/Sources/Subscriptions/SingBoxSubscriptionParser.swift)、[协议模型](../APP/NodeSpeed/Sources/Subscriptions/SubscriptionModels.swift)、[配置生成](../APP/NodeSpeed/Sources/VPN/SingBoxConfigBuilder.swift)、[隧道](../APP/PacketTunnel/Sources/PacketTunnelProvider.swift)、[Libbox 编译](../APP/Scripts/build-libbox.sh) | 结合 [客户端说明](../APP/README.md) 和 `SubscriptionFixtures.swift`。分别验证主程序与扩展能加载相同配置 |
| 打包和部署 | [打包](../deploy/package.sh)、[安装引导](../deploy/install-from-release.sh)、[新装](../deploy/install.sh)、[版本升级](../deploy/update.sh)、[单协议转多协议](../deploy/upgrade.sh)、[发布流水线](../.github/workflows/release.yml) | 搜索 `65523`、`base+12`、`node_port + 12`、`13`、TCP/UDP 偏移数组及编译标签检查。逐处核对用途，不能全局替换数字 |

### 多服务接入要解决的四个问题

1. **配置来源。** 建议共用一份节点清单，描述稳定标识、显示名、服务、端口与传输、凭据类型、计量来源和支持的导出格式。只下发已经配置生效的节点。端口冲突或依赖缺失要能定位到具体项。
2. **身份和一致性。** 设备 ID 是关联键。新增服务的密钥或证书单独管理，避免泄露到日志、截图和测试样例。配置下发中途失败，记录各服务的实际状态。尤其要防止面板显示已停用而某个服务仍允许新连接。
3. **流量归属。** 按“服务实例、设备、计数器生命周期”计算增量再汇总。单个服务重启不能清空其他服务的基线。同一条连接经过两层转发时只计一次。无法获取按设备统计或访问目标时明确标为待解决，不可拿整机流量代替。
4. **安装与回滚。** 保持 Ubuntu/Debian + systemd、默认 IP/HTTP 管理端口 `9443` 和一键入口。不要给所有安装强加域名或 `443` 依赖。核对自定义基准、端口越界、管理端口、统计端口 `127.0.0.1:10085` 和已有监听。外部组件固定版本并校验来源、摘要和许可，覆盖 amd64、arm64 的启动、停止、异常恢复和旧版本回退。

## 6. 建议实施顺序

分批是为了隔离风险，全部 15 项都要跟踪到交付。外部服务的可行性调查可以在第一批开始时进行。

| 批次 | 范围 | 完成标志 |
| --- | --- | --- |
| 0 | E01–E13 | 固化旧配置、导出数量、设备计量、单协议模式和旧版本升级测试。建立客户端兼容记录 |
| 1 | N04、N05、N06、N07、N09、N10 | 在现有核心内打通从设备创建到订阅、连接、计量、停用的完整流程 |
| 2 | N02、N03 | 两个 Snell 版本独立可选，完成版本配对及多用户验证 |
| 3 | N01、N08 | 两类隧道完成地址分配、身份撤销、按设备计量和客户端导入 |
| 4 | N11、N12、N13、N14、N15 | 逐项验证候选实现，完成服务管理、订阅分发、异常恢复和双架构打包 |
| 5 | 全部 28 项 | 按服务端覆盖清单和客户端兼容记录分别验收，复测旧订阅与升级回退 |

## 7. 验收与交付记录

### 每个新增节点都要有的证据

- [ ] **服务端**　配置校验通过，目标服务能启动、监听并通过健康检查。零设备、仅一台设备、两台同名设备都能正常处理。
- [ ] **实际使用**　至少一个支持的客户端真实导入并建立连接，有上下行数据。记录其他目标客户端已验证、暂不支持或待验证的原因。
- [ ] **设备隔离**　A、B 两台设备分别连接，同一台设备切换协议后用量继续累计。停用 A 后，旧订阅和既有凭据不能再建立新连接，B 和两者历史记录不受影响。
- [ ] **链接与地址**　覆盖普通地址、可用时的 IPv6 备用地址、HTTPS 域名、令牌轮换、中文与特殊字符设备名。核对桌面与移动端的链接和二维码。
- [ ] **计量与恢复**　覆盖并发连接、流量统计、实时速率、采样中断、服务重启及部分配置应用失败。说明访问记录可获得的字段和局限。

### 整体回归

- 在隔离环境验证单协议安装、13 项老实例升级、新安装、冲突时安全失败、回滚。保留管理员配置、设备 ID、UUID、原密钥、令牌、域名证书、历史流量和访问记录。使用现有 `dsb 4` 升级链路，勿把 `upgrade.sh` 当作通用版本更新脚本。
- 后端开发后可运行 `go test -count=1 ./...` 和 `go vet ./...`。重点参考 [订阅断言](../internal/panel/subscription_test.go)、[IPv6 用例](../internal/panel/subscription_ipv6_test.go)、[零设备用例](../internal/node/profiles_test.go)、[真实流量测试](../internal/panel/multiprotocol_test.go)、[设备变更回滚](../internal/panel/device_create_test.go)。
- `TestTrafficThroughEveryProfile` 依赖 `TEST_FULL_SING_BOX_BINARY` 和 `TEST_REALITY_TARGET`。另查 `TEST_SING_BOX_MULTIPROTOCOL_BINARY`、`TEST_SING_BOX_BINARY` 与 `TEST_MIHOMO_BINARY`。缺少环境变量时部分测试会跳过。保留原 13 项断言，另建扩展场景。不能用同一个 sing-box 客户端替代全部外部协议联调。
- 前端构建、类型检查与浏览器验收按第 1 节和本地协作规则执行。发布时分别报告源代码、本机验证、Git 推送、Linux Release、macOS 云构建与软件中心、VPS 部署和线上验收状态。

每完成一项，在后续交接中复制并填写下表。尚未运行的检查写“未验证”，把下一步写到具体组件或测试用例。

| 编号 | 实现及版本 | 监听端口与传输 | 客户端版本及导入结果 | 连接、计量与停用证据 | 升级与回滚 | 未解决问题及下一步 |
| --- | --- | --- | --- | --- | --- | --- |
| N01 | WireGuard：`sing-box v1.14.4`（`endpoint/wireguard` + `with_gvisor,with_wireguard`） | `base+13`（默认 `8456`）UDP | `sing-box v1.14.4`（endpoint）、`mihomo v1.19.35 -t`（Clash YAML 校验通过）、标准 `.conf` 下载（`/sub/{token}/wireguard`）、v2ray/Shadowrocket URI 已生成；iOS Shadowrocket 实机与 macOS Xcode 构建未验证 | `TestTrafficThroughEveryProfile` 实机直连 `1.1.1.1/cdn-cgi/trace` 通过；per-device `direct` outbound（`device-wg_<id>`）双向流量增量 + 访问记录 + 零设备启动均验证通过 | `TestMigrationV6ToV7PreservesDataAndBackfillsTunnelSlot`（SQLite v6→v7）、`TestAuxiliaryReloadFailureRollsBackPrimaryAndPreviousServices` 通过；Linux VPS 实机原地升级待 CI/VPS 验证 | 需在发版时经 GitHub Actions 验证 Ubuntu 24.04 新装及 `v0.1.3` 原地升级；macOS 需重新编译含 `with_wireguard` 的 `Libbox.xcframework` |
| N02 | Snell v5：`sing-box v1.14.4`（`inbound/snell` `version=5`） | `base+20`（默认 `8463`）TCP | `sing-box v1.14.4` 订阅实连通过；v2ray/Shadowrocket URI 已生成；Clash/Mihomo 按规范不导出 v5；iOS Shadowrocket 实机未验证 | `TestTrafficThroughEveryProfile` 实连 `1.1.1.1/cdn-cgi/trace` 通过，双向按设备流量计量 + 零设备 dummy PSK 校验通过 | 纳入 `sing-box` 预检/重载/回滚与 SQLite v7 迁移单测；Linux VPS 实机升级未验证 | iOS Shadowrocket / Surge 实机导入待真机联调 |
| N03 | Snell v6：`sing-box v1.14.4`（`inbound/snell` `version=6`） | `base+21`（默认 `8464`）TCP | `sing-box v1.14.4` 订阅实连通过；`mihomo v1.19.35 -t` Clash 校验通过；v2ray/Shadowrocket URI 已生成；iOS Shadowrocket 实机未验证 | `TestTrafficThroughEveryProfile` 实连 `1.1.1.1/cdn-cgi/trace` 通过，双向按设备流量计量 + 零设备 dummy PSK 校验通过 | 同上（单测与回滚已验证，Linux VPS 实机升级未验证） | iOS Shadowrocket / Surge 实机导入待真机联调 |
| N04 | VLESS TCP TLS：`sing-box v1.14.4`（`inbound/vless` + TLS） | `base+14`（默认 `8457`）TCP | `sing-box v1.14.4` 订阅实连通过；`mihomo v1.19.35 -t` Clash 校验通过；v2ray/Shadowrocket URI 已生成；iOS/macOS 实机未验证 | `TestTrafficThroughEveryProfile` 实连 `1.1.1.1/cdn-cgi/trace` 通过，双向按设备流量计量 + 零设备启动通过 | 同上 | iOS Shadowrocket 与 macOS 客户端实机回归待验证 |
| N05 | Trojan WS TLS：`sing-box v1.14.4`（`inbound/trojan` + `ws` + TLS） | `base+15`（默认 `8458`）TCP | `sing-box v1.14.4` 订阅实连通过；`mihomo v1.19.35 -t` Clash 校验通过；v2ray/Shadowrocket URI 已生成；iOS/macOS 实机未验证 | `TestTrafficThroughEveryProfile` 实连 `1.1.1.1/cdn-cgi/trace` 通过，双向按设备流量计量 + 零设备启动通过 | 同上 | iOS Shadowrocket 与 macOS 客户端实机回归待验证 |
| N06 | Trojan gRPC TLS：`sing-box v1.14.4`（`inbound/trojan` + `grpc` + TLS） | `base+16`（默认 `8459`）TCP | `sing-box v1.14.4` 订阅实连通过；`mihomo v1.19.35 -t` Clash 校验通过；v2ray/Shadowrocket URI 已生成；iOS/macOS 实机未验证 | `TestTrafficThroughEveryProfile` 实连 `1.1.1.1/cdn-cgi/trace` 通过，双向按设备流量计量 + 零设备启动通过 | 同上 | iOS Shadowrocket 与 macOS 客户端实机回归待验证 |
| N07 | VLESS HTTPUpgrade TLS：`sing-box v1.14.4`（`inbound/vless` + `httpupgrade` + TLS） | `base+17`（默认 `8460`）TCP | `sing-box v1.14.4` 订阅实连通过；`mihomo v1.19.35 -t` Clash 校验通过；v2ray/Shadowrocket URI 已生成；iOS/macOS 实机未验证 | `TestTrafficThroughEveryProfile` 实连 `1.1.1.1/cdn-cgi/trace` 通过，双向按设备流量计量 + 零设备启动通过 | 同上 | iOS Shadowrocket 与 macOS 客户端实机回归待验证 |
| N08 | OpenVPN：独立模块 `services/openvpn`（`sing-openvpn` + `sing-tun` gVisor，GPL-3.0） | `base+22`（默认 `8465`）TCP+UDP；回环统计 `127.0.0.1:10087` | `sing-box v1.14.4`（`openvpn-client` endpoint，UDP+TCP 均实连通过）；标准 `.ovpn` 下载（`/sub/{token}/openvpn-udp`、`/sub/{token}/openvpn-tcp`，含独立 CA + `tls-crypt`）；OpenVPN Connect 实机导入未验证 | `TestAuxiliaryServicesRealE2E`（`ZeroDevicesAll7Services`、`N08_OpenVPN_UDP`、`N08_OpenVPN_TCP`）实连 `1.1.1.1/cdn-cgi/trace` 通过，按 `AuthenticatedUsername(srcIP)` 精确归属设备双向流量且同名双设备零串户；含私网拒绝与访问记录 | Linux `amd64`/`arm64` 交叉编译通过；systemd 单元、polkit、预检/回滚单测通过；Linux VPS 实机升级未验证 | macOS 需重新编译含 `with_openvpn` 的 `Libbox.xcframework`；OpenVPN Connect 桌面/手机实机导入待验证 |
| N09 | Hysteria 1：`sing-box v1.14.4`（`inbound/hysteria`） | `base+18`（默认 `8461`）UDP | `sing-box v1.14.4` 订阅实连通过；`mihomo v1.19.35 -t` Clash 校验通过；v2ray/Shadowrocket URI 已生成；iOS/macOS 实机未验证 | `TestTrafficThroughEveryProfile` 实连 `1.1.1.1/cdn-cgi/trace` 通过，双向按设备流量计量 + 零设备 dummy auth 校验通过 | 纳入 `sing-box` 预检/重载/回滚单测；Linux VPS 实机升级未验证 | iOS Shadowrocket 与 macOS 客户端实机回归待验证 |
| N10 | HTTPS Proxy：`sing-box v1.14.4`（`inbound/http` + TLS） | `base+19`（默认 `8462`）TCP | `sing-box v1.14.4` 订阅实连通过；`mihomo v1.19.35 -t` Clash 校验通过；v2ray/Shadowrocket URI 已生成；iOS/macOS 实机未验证 | `TestTrafficThroughEveryProfile` 实连 `1.1.1.1/cdn-cgi/trace` 通过，双向按设备流量计量 + 零设备 dummy 用户校验通过 | 同上 | iOS Shadowrocket 与 macOS 客户端实机回归待验证 |
| N11 | VLESS XHTTP：上游官方 `Xray-core v26.11.9`（MPL-2.0，SHA-256 锁定） | `base+23`（默认 `8466`）TCP；回环 gRPC `127.0.0.1:10086` | `mihomo v1.19.35` 真实客户端导入 Clash 订阅并实连通过；v2ray/Shadowrocket URI 已生成；v2rayN/iOS 实机未验证 | `TestAuxiliaryServicesRealE2E/N11_VLESS_XHTTP` 实连 `1.1.1.1/cdn-cgi/trace` 通过，Xray `StatsService` 精确按设备双向计数；零设备启动与私网阻断通过（注：Xray 暂未提供单连接访问记录流） | systemd 单元、polkit、预检/回滚单测及 `package.sh` 双架构校验已接入；Linux VPS 实机升级未验证 | 访问记录暂不覆盖 Xray 节点；待 CI 验证 Linux 双架构打包与升级 |
| N12 | Mieru：独立模块 `services/mieru`（`enfein/mieru/v3 v3.41.0`，GPL-3.0） | `base+24`（默认 `8467`）TCP+UDP；回环统计 `127.0.0.1:10088` | `mihomo v1.19.35` 真实客户端导入 Clash 订阅，TCP 与 UDP 两条线路均实连通过 | `TestAuxiliaryServicesRealE2E`（`N12_Mieru_TCP`、`N12_Mieru_UDP`）实连 `1.1.1.1/cdn-cgi/trace` 通过，按 `UserContext.UserName()` 精确归属设备双向流量 + 私网阻断 + 访问记录 + 零设备启动通过 | Linux `amd64`/`arm64` 交叉编译通过；`TestAuxiliaryReloadFailureRollsBackPrimaryAndPreviousServices` 回滚单测通过；Linux VPS 实机升级未验证 | 待 CI/VPS 验证 Linux 双架构运行与升级 |
| N13 | Juicity：独立模块 `services/juicity`（`daeuniverse/outbound` + `daeuniverse/quic-go`，AGPL-3.0） | `base+25`（默认 `8468`）UDP；回环统计 `127.0.0.1:10089` | v2ray/Shadowrocket `juicity://` URI 已生成；`services/juicity` 内置真实 QUIC 客户端实连通过；Clash/Mihomo 不支持故未导出；Shadowrocket/NekoBox 实机未验证 | `TestJuicityRealE2EAndPerDeviceAccounting` 实连 `1.1.1.1/cdn-cgi/trace` 通过，按设备 UUID 双向计数、错误密码拒绝、私网地址阻断与 `ZeroDevicesAll7Services` 零设备启动通过 | Linux `amd64`/`arm64` 交叉编译通过；预检/回滚单测通过；Linux VPS 实机升级未验证 | Shadowrocket/v2rayN/NekoBox 实机导入待真机验证 |
| N14 | TrustTunnel：上游官方 `TrustTunnel v1.3.1`（Apache-2.0，SHA-256 锁定） | `base+26`（默认 `8469`）TCP+UDP；回环指标 `127.0.0.1:10090` | `mihomo v1.19.35` 真实客户端导入 Clash 订阅，HTTP/2 与 HTTP/3 均实连通过；独立 `.toml` 与 RFC 9000 varint `tt://` 深链下载端点已提供；官方客户端实机导入未验证 | `TestAuxiliaryServicesRealE2E`（`N14_TrustTunnel_H2`、`N14_TrustTunnel_H3`）实连 `1.1.1.1/cdn-cgi/trace` 通过，经 `/clients` 接口精确采集按设备双向流量；零设备启动与 `allow_private_network_connections = false` 通过（注：TrustTunnel 无单连接访问记录流） | systemd 单元、polkit、`package.sh` 双架构校验已接入；Linux VPS 实机升级未验证 | 访问记录暂不覆盖 TrustTunnel；官方 iOS/macOS 客户端导入 `.toml`/`tt://` 待实机验证 |
| N15 | MASQUE：独立模块 `services/masque`（`quic-go/http3` + `http2` + `sing-tun` gVisor，GPL-3.0） | `base+27`（默认 `8470`）TCP+UDP；回环统计 `127.0.0.1:10091` | 独立配置下载端点 `/sub/{token}/masque`（JSON，含 `CONNECT-UDP` 与 `CONNECT-IP` 模板、设备子网 IP 及节点证书/SPKI）；常规 Clash/sing-box/v2ray/Shadowrocket 按规范不导出 | `TestAuxiliaryServicesRealE2E`（`N15_MASQUE_ConnectUDP_and_ConnectIP`、`RevokeDevice1AcrossServices`）实测 RFC 9298 `CONNECT-UDP` 与 RFC 9484 `CONNECT-IP`（含 `ADDRESS_ASSIGN`/`ROUTE_ADVERTISEMENT`/真实 `1.1.1.1:53` IPv4 数据包）全通，按设备双向计数、未认证 407、私网目标 403、停用设备立即 407 拒绝均通过 | Linux `amd64`/`arm64` 交叉编译通过；systemd 单元、polkit、预检/回滚单测通过；Linux VPS 实机升级未验证 | 第三方原生 MASQUE 客户端实机互操作及 HTTP/3 QUIC Datagram 实机网络测试待后续补充 |
