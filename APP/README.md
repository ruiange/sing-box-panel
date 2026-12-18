# 趣多多 · macOS VPN 与测速客户端开发交接

**当前定位（2026-12-18 · 与仓库当前 tag `v0.1.18` 对齐）**：「趣多多」macOS **VPN 代理 + 定时智能优选 + 节点测速 + 协议对比 + 分流规则与实时诊断** 一体客户端。采用苹果官方 `NEPacketTunnelProvider`（Network Extension）全机透明代理架构，支持 **规则分流 / 全局代理 / 自定义分流规则** 与 **28 节点面板中全部 24 项 sing-box / endpoint 协议（含 WireGuard、OpenVPN、Snell v5/v6、Hysteria 1、HTTPS Proxy、VLESS TCP/HTTPUpgrade TLS、Trojan WS/gRPC TLS 及基于 Cronet 编译的 Naive HTTP/2 与 Naive HTTP/3）**，内置实时隧道遥测与日志、定时后台测速与最优节点自动切换、8 大常用测速网站（及自定义 HTTPS 网站）、基于隔离 `Libbox` 环回代理的真实测速、多协议串行对比及本地历史记录。

## 功能总览（阶段 1–5 均已实现）

- **设备订阅管理（`Subscriptions/`）**：支持剪贴板一键「粘贴并导入」、`/sub/{token}` 自动补全 `/sing-box`、HTTP 9443 兼容提示、IPv6 解析、脱敏展示、Keychain 持久化、刷新失败保留上次可用节点，以及移除订阅时自动安全断开 VPN。
- **全部 13 种面板协议（内置 `sing-box` + `Cronet` Naive 出站）**：VLESS Reality / Vision、Hysteria2、TUIC v5、ShadowTLS v3 + Shadowsocks（自动附带 `shadowtls-transport` 前置出站）、独立 Shadowsocks、Trojan、VMess WS、VLESS WS TLS、VLESS H2 Reality、VLESS gRPC Reality、AnyTLS、Naive HTTP/2（UoT）、Naive HTTP/3（QUIC BBR）。
- **系统级 VPN + 实时遥测（`VPN/` + `PacketTunnel/`）**：
  - 基于固定版本 `sing-box v1.14.4`（启用 `with_naive_outbound`）的 `APP/Frameworks/Libbox.xcframework`（macos/arm64）与 `PacketTunnel` Network Extension（`com.ruiange.quduoduo.PacketTunnel`）。
  - 支持「规则分流（私网 + `geosite-cn` / `geoip-cn` 直连）」与「全局代理」热重载，并可选同步开启本地环回混合代理端口（默认 `127.0.0.1:7890`），支持一键复制终端代理环境变量。
  - 通过 App Group Unix Socket（`LibboxCommandServer` ↔ `LibboxCommandClient`）实时回传连接时长、上下行速率、会话累计流量、活跃连接数、核心内存与脱敏运行日志；支持一键「关闭全部活跃连接」和基于 Cloudflare 元数据的「当前出口 IP 与延迟检测」。
  - 主页支持 **「一键测延迟」** 轻量批量探测全部 13 协议 HTTPS TTFB 并 **「选最快」** 一键切换。
  - 在「代理连接 → 定时设置」选择 15 分钟、30 分钟、1 小时、2 小时或 6 小时。默认每 30 分钟按均衡档测当前订阅各可用节点的延迟、探针成功率和 1 MB 下载速度；关闭「自动切换」可只看推荐。自动切换要求比当前节点高至少 12 分，或当前节点未取得有效成绩。关闭主窗口后仍可通过菜单栏常驻执行，退出 App 后停止。手动测速进行中会推迟本轮。当前 VPN 的节点直连路径无法确认时，本轮后台优选会跳过，原因显示在主页。
- **规则与设置（`Settings/`）**：
  - 自定义分流规则（域名后缀 / 精确域名 / 域名关键词 / IP 网段 → 走代理 / 直连 / 屏蔽），内置常用规则包一键导入，已连接时支持一键热重载生效。
  - `geosite-cn.srs` / `geoip-cn.srs` 规则集本地离线缓存状态查看、一键更新与清除。
  - 远程 DoH DNS 预设（Cloudflare / Google / Quad9）、自定义防回环直连绕过列表、日志级别切换，以及 macOS 13 原生开机自启（`SMAppService.mainApp`）。
- **真实节点测速与协议对比（`Core/` + `Measurements/` + `Dashboard/` + `Comparison/` + `History/`）**：
  - 进程内独立 `Libbox` 环回代理测速（不修改系统路由），自动暂挂与恢复本 App VPN 防套娃，同时检测第三方活跃 `utun` 提醒。
  - 支持「完整测速」「只测网站」、动态坐标曲线、可展开 5 次网站明细、多协议严格串行对比（支持直接将对比胜出节点设为 VPN 节点）、最近 30 次原子持久化历史记录，以及一键复制脱敏 Markdown 测速/对比报告。
- **菜单栏常驻与原生快捷键**：菜单栏实时展示连接速率/累计流量、一键切换节点/路由模式/复制终端代理；支持 `⌘K` 连接/断开、`⌘R` 刷新订阅、`⇧⌘C` 复制终端代理、`⌘1`–`⌘6` 切换功能页。

## 从这里打开

用 Xcode 16 或更新版本打开本目录的 [NodeSpeed.xcodeproj](NodeSpeed.xcodeproj)，选择 **NodeSpeed** scheme 和 **My Mac** 目标。部署目标为 macOS 13。工程通过 `PBXFileSystemSynchronizedRootGroup` 自动纳入 `NodeSpeed/Sources/`、`Shared/` 与 `PacketTunnel/Sources/` 下的全部 Swift 文件；[Info.plist](NodeSpeed/Info.plist) 已开启 `NSAllowsArbitraryLoads` 以兼容默认 HTTP 9443 面板订阅。

接手时先核对所在工作目录和 Git 状态。仓库根目录协作约定同样适用于本子项目（中文回复、UI 源码默认不主动构建、推送前验证构建）。[协作约定](../AGENTS.md) · [项目交接](../PROJECT_CONTEXT.md) · [新版视觉参考](Design/节点测速参考图.png) · [前期测速方案](../docs/macos-node-speed-test.md)

## 模块索引（相对于 `APP/`）

| 功能模块 | 现有入口 |
| --- | --- |
| App 生命周期、菜单栏常驻控制与快捷键 | [NodeSpeedApp.swift](NodeSpeed/Sources/App/NodeSpeedApp.swift) · [AppShell.swift](NodeSpeed/Sources/App/AppShell.swift) |
| VPN 主页、配置生成器、连接控制器与实时遥测 | [VPNHomeView.swift](NodeSpeed/Sources/VPN/VPNHomeView.swift) · [VPNModels.swift](NodeSpeed/Sources/VPN/VPNModels.swift) · [SingBoxConfigBuilder.swift](NodeSpeed/Sources/VPN/SingBoxConfigBuilder.swift) · [VPNConnectionController.swift](NodeSpeed/Sources/VPN/VPNConnectionController.swift) · [TunnelTelemetryMonitor.swift](NodeSpeed/Sources/VPN/TunnelTelemetryMonitor.swift) |
| 规则与设置（自定义规则、本地代理、DNS、规则集缓存、诊断日志） | [AppSettingsStore.swift](NodeSpeed/Sources/Settings/AppSettingsStore.swift) · [SettingsView.swift](NodeSpeed/Sources/Settings/SettingsView.swift) |
| 软件中心在线更新（SemVer + 构建号对比、DMG 下载与 SHA-256 校验） | [AppUpdateController.swift](NodeSpeed/Sources/Updates/AppUpdateController.swift) |
| Xcode Cloud 构建、精美 DMG 视觉引导与软件中心发布脚本 | [ci_post_clone.sh](ci_scripts/ci_post_clone.sh) · [ci_post_xcodebuild.sh](ci_scripts/ci_post_xcodebuild.sh) · [build-dmg.sh](Scripts/build-dmg.sh) · [render-dmg-background.swift](Scripts/render-dmg-background.swift) · [generate-dmg-dsstore.py](Scripts/generate-dmg-dsstore.py) · [publish-software-center.sh](Scripts/publish-software-center.sh) · [app_download.py](Scripts/app_download.py) |
| Network Extension 隧道扩展与共享容器 | [PacketTunnelProvider.swift](PacketTunnel/Sources/PacketTunnelProvider.swift) · [TunnelPlatformInterface.swift](PacketTunnel/Sources/TunnelPlatformInterface.swift) · [SharedTunnelContainer.swift](Shared/SharedTunnelContainer.swift) |
| 主 App Libbox 启动器与独立测速环回会话 | [MainAppLibboxBootstrap.swift](NodeSpeed/Sources/Core/MainAppLibboxBootstrap.swift) · [MeasurementCoreSession.swift](NodeSpeed/Sources/Core/MeasurementCoreSession.swift) |
| 测速模型、代理 HTTP 客户端、控制器、历史存储与报告导出 | [MeasurementModels.swift](NodeSpeed/Sources/Measurements/MeasurementModels.swift) · [ProxyHTTPMeasureClient.swift](NodeSpeed/Sources/Measurements/ProxyHTTPMeasureClient.swift) · [SpeedTestController.swift](NodeSpeed/Sources/Measurements/SpeedTestController.swift) · [MeasurementHistoryStore.swift](NodeSpeed/Sources/Measurements/MeasurementHistoryStore.swift) · [MeasurementReportExporter.swift](NodeSpeed/Sources/Measurements/MeasurementReportExporter.swift) |
| 节点测速页、协议对比页与历史记录页 | [DashboardView.swift](NodeSpeed/Sources/Dashboard/DashboardView.swift) · [SiteResultsView.swift](NodeSpeed/Sources/Dashboard/SiteResultsView.swift) · [ThroughputChart.swift](NodeSpeed/Sources/Design/ThroughputChart.swift) · [ComparisonView.swift](NodeSpeed/Sources/Comparison/ComparisonView.swift) · [HistoryView.swift](NodeSpeed/Sources/History/HistoryView.swift) |
| 设备订阅管理 | [SubscriptionModels.swift](NodeSpeed/Sources/Subscriptions/SubscriptionModels.swift) · [SubscriptionURLNormalizer.swift](NodeSpeed/Sources/Subscriptions/SubscriptionURLNormalizer.swift) · [SingBoxSubscriptionParser.swift](NodeSpeed/Sources/Subscriptions/SingBoxSubscriptionParser.swift) · [SubscriptionFetcher.swift](NodeSpeed/Sources/Subscriptions/SubscriptionFetcher.swift) · [SubscriptionKeychainStore.swift](NodeSpeed/Sources/Subscriptions/SubscriptionKeychainStore.swift) · [SubscriptionStore.swift](NodeSpeed/Sources/Subscriptions/SubscriptionStore.swift) · [SubscriptionsView.swift](NodeSpeed/Sources/Subscriptions/SubscriptionsView.swift) |
| 玻璃视觉样式 | [GlassDesign.swift](NodeSpeed/Sources/Design/GlassDesign.swift) |

## Xcode Cloud 与软件中心自动发布

- **触发方式**：在 Xcode Cloud 为 `APP/NodeSpeed.xcodeproj`（Scheme `NodeSpeed`，架构锁定 `arm64`）配置按 `v*` Git Tag 触发的 **Archive - macOS** 工作流，并勾选 **Developer ID / 公证（Notarize - macOS）**。
- **云端钩子**：
  - `APP/ci_scripts/ci_post_clone.sh`：自动准备 Go `>= 1.25.5` 并构建 `APP/Frameworks/Libbox.xcframework`（`macos/arm64`，含 `with_naive_outbound`），按 `CI_TAG` 与 `CI_BUILD_NUMBER` 同步两个 Target 的云端构建版本号。
  - `APP/ci_scripts/ci_post_xcodebuild.sh`：在 Tag 触发的 `archive` 成功后，读取 `$CI_DEVELOPER_ID_SIGNED_APP_PATH`，经由 `APP/Scripts/build-dmg.sh`（无头渲染 Retina 玻璃风拖拽背景图、生成 `.DS_Store` 窗口布局与 `.VolumeIcon.icns` 自定义卷图标，零 Finder GUI / 第三方依赖）打包为 `Quduoduo-<version>-arm64.dmg`（可选按秘密变量执行 `notarytool` + `stapler`），再调用 `APP/Scripts/publish-software-center.sh` 幂等完成 `quduoduo`（趣多多）项目登记、草稿创建、上传 `darwin/aarch64/dmg` 并自动 `publish` 至 `https://download.ruiange.work`（设 `DMG_PLAIN=1` 可回退纯 DMG）。
- **必需密钥（在 Xcode Cloud 环境变量中设为 Secret）**：`UPDATE_UPLOAD_TOKEN`。如需脚本直接对 DMG 做公证装订，可额外配置 `ASC_KEY_ID` + `ASC_ISSUER_ID` + `ASC_KEY_P8_BASE64`（或 `NOTARY_APPLE_ID` + `NOTARY_PASSWORD` + `NOTARY_TEAM_ID`）。
- **客户端在线更新**：通过 `https://download.ruiange.work/api/v1/desktop-updates/quduoduo/darwin/aarch64?channel=stable&bundle_type=dmg` 检查更新，支持下载 DMG 后校验字节大小与 SHA-256 摘要再挂载安装。

## 验收与交付约定

用户明确要求验证时，才在目标 Mac 上使用 `NodeSpeed` scheme 构建和运行。向用户交付时分别记录本轮修改路径、数据来源、实际完成的验证与待验项。Git 推送、GitHub 发包和服务器部署各自按用户授权处理。
