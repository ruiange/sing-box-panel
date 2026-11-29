import AppKit
import SwiftUI

struct SettingsView: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case rules = "分流规则"
        case general = "通用与代理"
        case diagnostics = "运行日志与诊断"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .rules: return "arrow.triangle.branch"
            case .general: return "slider.horizontal.3"
            case .diagnostics: return "waveform.path.ecg.rectangle"
            }
        }
    }

    @ObservedObject var subscriptionStore: SubscriptionStore
    @ObservedObject var vpnController: VPNConnectionController
    @ObservedObject var telemetry: TunnelTelemetryMonitor
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var speedTestController: SpeedTestController
    @ObservedObject var updateController: AppUpdateController

    @Binding var selectedTab: SectionTab
    @State private var showingSitePicker = false

    // Custom rule input
    @State private var newRuleMatchType: CustomRuleMatchType = .domainSuffix
    @State private var newRuleValue: String = ""
    @State private var newRuleAction: CustomRuleAction = .proxy
    @State private var newRuleNote: String = ""
    @State private var ruleFormFeedback: String?

    // Local proxy port & bypass host inputs
    @State private var portInputText: String = "7890"
    @State private var portErrorText: String?
    @State private var newBypassHost: String = ""
    @State private var bypassFeedback: String?
    @State private var copiedShellCommand = false
    @State private var copiedDiagnostic = false

    // Logs filter
    @State private var logSearchText: String = ""
    @State private var onlyWarningsAndErrors: Bool = false

    private let warningTextColor = Color(red: 0.53, green: 0.23, blue: 0.01)
    private let errorTextColor = Color(red: 0.68, green: 0.11, blue: 0.11)
    private let successTextColor = Color(red: 0.04, green: 0.42, blue: 0.12)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if vpnController.hasPendingSettingsReload {
                pendingReloadBanner
            }

            tabBar

            switch selectedTab {
            case .rules:
                rulesTabContent
            case .general:
                generalTabContent
            case .diagnostics:
                diagnosticsTabContent
            }
        }
        .foregroundStyle(GlassPalette.ink)
        .onAppear {
            portInputText = String(settingsStore.options.localProxyPort)
            settingsStore.refreshLaunchAtLoginStatus()
            settingsStore.refreshRuleSetStatuses()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 12) {
                    Capsule()
                        .fill(LinearGradient(colors: [.yellow, .green], startPoint: .top, endPoint: .bottom))
                        .frame(width: 6, height: 36)
                    Text("规则与设置")
                        .font(.system(size: 35, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }
                Text("自定义分流规则、本地终端代理端口、规则集离线缓存与 sing-box 实时运行诊断")
                    .font(.system(size: 14))
                    .foregroundStyle(GlassPalette.secondary)
                    .padding(.leading, 18)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 3)
        .padding(.bottom, 2)
    }

    private var pendingReloadBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(successTextColor)
            Text("规则或代理设置已更新，点击右侧按钮立即热重载当前 VPN 隧道使其生效。")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(successTextColor)
            Spacer(minLength: 8)
            Button {
                vpnController.applySettingsNow(
                    node: subscriptionStore.selectedNode,
                    panelHost: subscriptionStore.activeSubscription?.source.host
                )
            } label: {
                Text("立即热重载生效")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(GlassPalette.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(LinearGradient(
                            colors: [Color(red: 0.95, green: 1, blue: 0.30), Color(red: 0.26, green: 0.87, blue: 0.19)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                    )
                    .overlay(Capsule().strokeBorder(.white.opacity(0.85), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(GlassPalette.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(GlassPalette.green.opacity(0.32), lineWidth: 1)
        )
    }

    private var tabBar: some View {
        HStack(spacing: 8) {
            ForEach(SectionTab.allCases) { tab in
                let selected = selectedTab == tab
                Button {
                    selectedTab = tab
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(selected ? GlassPalette.green : GlassPalette.secondary)
                        Text(tab.rawValue)
                            .font(.system(size: 14, weight: selected ? .semibold : .medium))
                        if tab == .rules, !settingsStore.options.customRules.isEmpty {
                            Text("\(settingsStore.options.customRules.filter(\.enabled).count)")
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(GlassPalette.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.white.opacity(0.6), in: Capsule())
                        }
                        if tab == .general, updateController.hasAvailableUpdate {
                            Circle()
                                .fill(GlassPalette.green)
                                .frame(width: 7, height: 7)
                        }
                        if tab == .diagnostics, !telemetry.recentLogs.isEmpty {
                            Text("\(telemetry.recentLogs.count)")
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(GlassPalette.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.white.opacity(0.6), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .background(
                        (selected ? Color.white.opacity(0.76) : Color.white.opacity(0.32)),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            selected ? GlassPalette.green.opacity(0.55) : Color.white.opacity(0.75),
                            lineWidth: selected ? 1.3 : 1
                        )
                    )
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Tab 1: Custom Routing Rules + Rule-Set Cache

    private var rulesTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            GlassPanel {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        Label("自定义分流规则", systemImage: "plus.circle")
                            .font(.system(size: 18.5, weight: .semibold))
                        Spacer(minLength: 8)
                        Text("优先级高于内置国内规则集，匹配后立即生效")
                            .font(.system(size: 12.5))
                            .foregroundStyle(GlassPalette.secondary)
                    }

                    HStack(spacing: 10) {
                        Picker("匹配类型", selection: $newRuleMatchType) {
                            ForEach(CustomRuleMatchType.allCases) { type in
                                Text(type.displayName).tag(type)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 120)

                        TextField(newRuleMatchType.placeholder, text: $newRuleValue)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13.5, design: .monospaced))
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(.white.opacity(0.58), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.white.opacity(0.84)))
                            .onSubmit { submitNewRule() }

                        Picker("动作", selection: $newRuleAction) {
                            ForEach(CustomRuleAction.allCases) { act in
                                Text(act.displayName).tag(act)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 96)

                        TextField("备注（可选）", text: $newRuleNote)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .padding(.horizontal, 10)
                            .frame(width: 130, height: 36)
                            .background(.white.opacity(0.50), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.white.opacity(0.82)))
                            .onSubmit { submitNewRule() }

                        Button(action: submitNewRule) {
                            Text("添加规则")
                                .font(.system(size: 13.5, weight: .semibold))
                                .padding(.horizontal, 16)
                                .frame(height: 36)
                                .background(
                                    Capsule().fill(LinearGradient(
                                        colors: [Color(red: 0.95, green: 1, blue: 0.30), Color(red: 0.26, green: 0.87, blue: 0.19)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing
                                    ))
                                )
                                .overlay(Capsule().strokeBorder(.white.opacity(0.82), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    if let feedback = ruleFormFeedback {
                        Text(feedback)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(warningTextColor)
                    }

                    HStack(spacing: 8) {
                        Text("常用规则包：")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(GlassPalette.secondary)
                        ForEach(RulePresetPack.allCases) { pack in
                            Button {
                                let count = settingsStore.applyPresetRules(pack)
                                ruleFormFeedback = count > 0
                                    ? "已添加 \(count) 条「\(pack.title)」规则。"
                                    : "「\(pack.title)」中的规则均已存在。"
                            } label: {
                                Text("+ \(pack.title)")
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.white.opacity(0.52), in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.82), lineWidth: 0.9))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if settingsStore.options.customRules.isEmpty {
                        Text("尚未添加自定义规则。当前「规则分流」默认让局域网与中国大陆直连，其余流量经选定节点转发。")
                            .font(.system(size: 13))
                            .foregroundStyle(GlassPalette.secondary)
                            .padding(.vertical, 6)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(settingsStore.options.customRules) { rule in
                                ruleRow(rule)
                            }
                        }
                    }
                }
                .padding(18)
            }

            // Local Rule-Set Cache Card
            GlassPanel {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 10) {
                        Label("国内分流规则集本地缓存（geosite-cn / geoip-cn）", systemImage: "internaldrive")
                            .font(.system(size: 18, weight: .semibold))
                        Spacer(minLength: 8)

                        Button {
                            Task {
                                await settingsStore.updateLocalRuleSets(usingNode: subscriptionStore.selectedNode)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if settingsStore.isUpdatingRuleSets {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.down.circle")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                Text(settingsStore.isUpdatingRuleSets ? "正在更新…" : "更新本地缓存")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(.white.opacity(0.62), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.86), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(settingsStore.isUpdatingRuleSets)

                        Button {
                            settingsStore.clearLocalRuleSets()
                        } label: {
                            Text("清除缓存")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(GlassPalette.secondary)
                                .padding(.horizontal, 12)
                                .frame(height: 34)
                                .background(.white.opacity(0.36), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.72), lineWidth: 0.9))
                        }
                        .buttonStyle(.plain)
                        .disabled(settingsStore.isUpdatingRuleSets)
                    }

                    Text("预先将 .srs 二进制规则集缓存至 App Group 共享目录，启用「规则分流」时可直接离线秒开，无需每次启动从 GitHub 下载。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(GlassPalette.secondary)

                    HStack(spacing: 12) {
                        ForEach(settingsStore.ruleSetStatuses) { status in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(status.exists ? GlassPalette.green : Color.orange)
                                    .frame(width: 9, height: 9)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(status.tag).srs")
                                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                    if status.exists {
                                        let updated = status.updatedAt.map { SubscriptionDateFormat.string(from: $0) } ?? "—"
                                        Text("已缓存 · \(TrafficFormat.bytes(status.sizeBytes)) · 更新于 \(updated)")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(GlassPalette.secondary)
                                    } else {
                                        Text("尚未离线缓存（连接时将按需远端拉取）")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(warningTextColor)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.white.opacity(0.40), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }

                    if let msg = settingsStore.ruleSetUpdateMessage {
                        Text(msg)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(successTextColor)
                    }
                }
                .padding(18)
            }
        }
    }

    private func ruleRow(_ rule: CustomRoutingRule) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { rule.enabled },
                set: { _ in settingsStore.toggleRule(id: rule.id) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)

            actionPill(rule.action)

            Text(rule.matchType.displayName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(GlassPalette.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.white.opacity(0.55), in: Capsule())

            Text(rule.value)
                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)

            if !rule.note.isEmpty {
                Text("· \(rule.note)")
                    .font(.system(size: 12))
                    .foregroundStyle(GlassPalette.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                settingsStore.deleteRule(id: rule.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12.5))
                    .foregroundStyle(GlassPalette.secondary)
                    .frame(width: 28, height: 28)
                    .background(.white.opacity(0.45), in: Circle())
            }
            .buttonStyle(.plain)
            .help("删除此规则")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.white.opacity(rule.enabled ? 0.42 : 0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.68)))
        .opacity(rule.enabled ? 1 : 0.65)
    }

    private func actionPill(_ action: CustomRuleAction) -> some View {
        let fg: Color
        let bg: Color
        switch action {
        case .proxy:
            fg = successTextColor
            bg = GlassPalette.green.opacity(0.16)
        case .direct:
            fg = Color(red: 0.10, green: 0.34, blue: 0.62)
            bg = Color.blue.opacity(0.12)
        case .block:
            fg = errorTextColor
            bg = Color.red.opacity(0.13)
        }
        return Text(action.displayName)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(fg)
            .frame(width: 52)
            .padding(.vertical, 3)
            .background(bg, in: Capsule())
    }

    private func submitNewRule() {
        let err = settingsStore.addCustomRule(
            matchType: newRuleMatchType,
            rawValue: newRuleValue,
            action: newRuleAction,
            note: newRuleNote
        )
        if let err {
            ruleFormFeedback = err
        } else {
            ruleFormFeedback = nil
            newRuleValue = ""
            newRuleNote = ""
        }
    }

    // MARK: - Tab 2: General & Local Proxy & Auto-Benchmark

    private var generalTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            appUpdateSettingsCard

            autoBenchmarkSettingsCard

            // Local Mixed Proxy Card
            GlassPanel {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("本地混合代理端口（HTTP + SOCKS5）", systemImage: "terminal")
                            .font(.system(size: 18, weight: .semibold))
                        Spacer()
                        Toggle("启用本地混合代理", isOn: $settingsStore.options.localProxyEnabled)
                            .toggleStyle(.switch)
                    }

                    Text("在全机 TUN 透明代理之外，同步监听 127.0.0.1 环回端口，供终端命令行（git / curl / brew / npm）按需显式指定代理。")
                        .font(.system(size: 13))
                        .foregroundStyle(GlassPalette.secondary)

                    HStack(spacing: 10) {
                        Text("监听端口")
                            .font(.system(size: 13.5, weight: .medium))
                        TextField("7890", text: $portInputText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13.5, design: .monospaced))
                            .frame(width: 84, height: 34)
                            .padding(.horizontal, 10)
                            .background(.white.opacity(0.56), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.84)))
                            .disabled(!settingsStore.options.localProxyEnabled)
                            .onSubmit { applyPortInput() }

                        Button("保存端口") { applyPortInput() }
                            .buttonStyle(.plain)
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .background(.white.opacity(0.58), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.84)))
                            .disabled(!settingsStore.options.localProxyEnabled)

                        if let err = portErrorText {
                            Text(err)
                                .font(.system(size: 12))
                                .foregroundStyle(errorTextColor)
                        }

                        Spacer(minLength: 0)
                    }

                    if settingsStore.options.localProxyEnabled {
                        HStack(spacing: 10) {
                            Text(settingsStore.options.shellExportCommand)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(GlassPalette.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            Spacer(minLength: 8)
                            Button {
                                copyToPasteboard(settingsStore.options.shellExportCommand)
                                copiedShellCommand = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                    copiedShellCommand = false
                                }
                            } label: {
                                Label(copiedShellCommand ? "已复制" : "复制终端命令", systemImage: copiedShellCommand ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(copiedShellCommand ? successTextColor : GlassPalette.ink)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(.white.opacity(0.62), in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.86)))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(.white.opacity(0.36), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                }
                .padding(18)
            }

            HStack(alignment: .top, spacing: 16) {
                // Remote DNS & Log Level
                GlassPanel {
                    VStack(alignment: .leading, spacing: 14) {
                        Label("DNS 与日志级别", systemImage: "network")
                            .font(.system(size: 18, weight: .semibold))

                        VStack(alignment: .leading, spacing: 6) {
                            Text("海外远程 DoH DNS（经代理节点加密解析）")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(GlassPalette.secondary)
                            Picker("远程 DNS", selection: $settingsStore.options.remoteDNS) {
                                ForEach(RemoteDNSPreset.allCases) { preset in
                                    Text(preset.displayName).tag(preset)
                                }
                            }
                            .labelsHidden()
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("sing-box 运行日志级别")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(GlassPalette.secondary)
                            Picker("日志级别", selection: $settingsStore.options.logLevel) {
                                ForEach(TunnelLogLevel.allCases) { lvl in
                                    Text(lvl.displayName).tag(lvl)
                                }
                            }
                            .labelsHidden()
                        }

                        Divider().opacity(0.35)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("开机自动启动「趣多多」")
                                    .font(.system(size: 14, weight: .semibold))
                                Text(settingsStore.launchAtLoginStatusMessage ?? "登录 macOS 时自动在菜单栏就绪")
                                    .font(.system(size: 12))
                                    .foregroundStyle(GlassPalette.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { settingsStore.launchAtLoginEnabled },
                                set: { settingsStore.setLaunchAtLogin($0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Custom Bypass Hosts Card
                GlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("自定义直连绕过（防回环 / 内网）", systemImage: "arrow.uturn.forward")
                            .font(.system(size: 18, weight: .semibold))

                        Text("这里填写的 IP、网段或域名会在 TUN 路由与 DNS 层双绕过，始终直连本地网络。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(GlassPalette.secondary)

                        HStack(spacing: 8) {
                            TextField("例如 10.20.0.0/16 或 corp.local", text: $newBypassHost)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13, design: .monospaced))
                                .padding(.horizontal, 11)
                                .frame(height: 34)
                                .background(.white.opacity(0.56), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.84)))
                                .onSubmit { submitBypassHost() }

                            Button("添加", action: submitBypassHost)
                                .buttonStyle(.plain)
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14)
                                .frame(height: 34)
                                .background(.white.opacity(0.62), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.86)))
                        }

                        if let fb = bypassFeedback {
                            Text(fb)
                                .font(.system(size: 12))
                                .foregroundStyle(warningTextColor)
                        }

                        if settingsStore.options.customBypassHosts.isEmpty {
                            Text("暂未添加额外绕过项（当前代理服务器 IP 与面板地址已自动绕过）。")
                                .font(.system(size: 12.5))
                                .foregroundStyle(GlassPalette.secondary)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(settingsStore.options.customBypassHosts, id: \.self) { host in
                                    HStack {
                                        Text(host)
                                            .font(.system(size: 13, design: .monospaced))
                                        Spacer()
                                        Button {
                                            settingsStore.removeBypassHost(host)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(GlassPalette.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.white.opacity(0.40), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                }
                            }
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var appUpdateSettingsCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Label("软件版本与在线更新", systemImage: "arrow.down.app")
                        .font(.system(size: 18, weight: .semibold))

                    Text(updateController.currentVersionDisplay)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(GlassPalette.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.55), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.84), lineWidth: 0.9))

                    Text("Apple Silicon · arm64")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(GlassPalette.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.38), in: Capsule())

                    Spacer(minLength: 8)

                    Button {
                        updateController.openDownloadCenterInBrowser()
                    } label: {
                        Label("软件中心", systemImage: "safari")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(GlassPalette.secondary)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(.white.opacity(0.45), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.8), lineWidth: 0.9))
                    }
                    .buttonStyle(.plain)

                    Button {
                        updateController.checkForUpdates(userInitiated: true)
                    } label: {
                        HStack(spacing: 6) {
                            if case .checking = updateController.state {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(updateController.state == .checking ? "检查中…" : "检查更新")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(.white.opacity(0.64), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.88), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(updateController.state.isBusy)
                }

                Text("通过 download.ruiange.work 获取 macOS Apple Silicon (darwin/aarch64) 公开 DMG 更新包，下载后自动校验文件大小与 SHA-256 摘要。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(GlassPalette.secondary)

                updateStateContent
            }
            .padding(18)
        }
    }

    @ViewBuilder
    private var updateStateContent: some View {
        switch updateController.state {
        case .idle:
            EmptyView()

        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在查询软件中心最新已发布版本…")
                    .font(.system(size: 13))
                    .foregroundStyle(GlassPalette.secondary)
            }

        case .upToDate(let checkedAt, let latestVersion, let latestBuild):
            let buildSuffix = latestBuild.map { " (Build \($0))" } ?? ""
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(successTextColor)
                Text("当前已是最新版本（软件中心最新：v\(latestVersion)\(buildSuffix) · 检查于 \(SubscriptionDateFormat.string(from: checkedAt))）")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(successTextColor)
            }

        case .noPublishedPackage(let checkedAt):
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(GlassPalette.secondary)
                Text("软件中心暂未发布适用于当前平台（darwin/aarch64 DMG）的公开版本（检查于 \(SubscriptionDateFormat.string(from: checkedAt))）。")
                    .font(.system(size: 13))
                    .foregroundStyle(GlassPalette.secondary)
            }

        case .updateAvailable(let release, let asset, _):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(successTextColor)
                    let buildText = release.buildNumber.map { " (Build \($0))" } ?? ""
                    Text("发现新版本 v\(release.normalizedVersion)\(buildText) · \(TrafficFormat.bytes(asset.size))")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(successTextColor)
                    Spacer(minLength: 8)
                    Button {
                        updateController.downloadUpdate(release: release, asset: asset)
                    } label: {
                        Label("下载并校验 DMG", systemImage: "arrow.down.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(GlassPalette.ink)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(
                                Capsule().fill(LinearGradient(
                                    colors: [Color(red: 0.95, green: 1, blue: 0.30), Color(red: 0.26, green: 0.87, blue: 0.19)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing
                                ))
                            )
                            .overlay(Capsule().strokeBorder(.white.opacity(0.86), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                if !release.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(release.notes.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.system(size: 12.5))
                        .foregroundStyle(GlassPalette.ink)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.42), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(12)
            .background(GlassPalette.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(GlassPalette.green.opacity(0.28), lineWidth: 1))

        case .downloading(let release, _, let received, let total):
            let fraction = total > 0 ? min(max(Double(received) / Double(total), 0), 1) : 0
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("正在下载 v\(release.normalizedVersion) · \(TrafficFormat.bytes(received)) / \(TrafficFormat.bytes(total))")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                    Spacer()
                    Button("取消") {
                        updateController.cancelDownload()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(errorTextColor)
                }
                ProgressView(value: fraction)
                    .tint(GlassPalette.green)
            }
            .padding(12)
            .background(.white.opacity(0.42), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        case .verifying(let release, _):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在校验 v\(release.normalizedVersion) 安装包大小与 SHA-256 摘要…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(GlassPalette.secondary)
            }

        case .readyToInstall(let release, let asset, let dmgURL):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(successTextColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("v\(release.normalizedVersion) 已下载并通过 SHA-256 校验")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(successTextColor)
                        Text("SHA-256: \(asset.normalizedSHA256.prefix(16))… · \(TrafficFormat.bytes(asset.size))")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(GlassPalette.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("在访达中显示") {
                        updateController.revealDownloadedDMG(dmgURL)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(.white.opacity(0.60), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.84)))

                    Button {
                        updateController.openDownloadedDMG(dmgURL)
                    } label: {
                        Label("打开安装包", systemImage: "externaldrive.badge.checkmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(GlassPalette.ink)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(
                                Capsule().fill(LinearGradient(
                                    colors: [Color(red: 0.95, green: 1, blue: 0.30), Color(red: 0.26, green: 0.87, blue: 0.19)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing
                                ))
                            )
                            .overlay(Capsule().strokeBorder(.white.opacity(0.86), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                Text("打开 DMG 后将「趣多多」拖入 Applications 替换旧版即可完成升级。")
                    .font(.system(size: 12))
                    .foregroundStyle(GlassPalette.secondary)
            }
            .padding(12)
            .background(GlassPalette.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(GlassPalette.green.opacity(0.28), lineWidth: 1))

        case .failed(let message, let retryRelease, let retryAsset):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(errorTextColor)
                Text(message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(errorTextColor)
                Spacer(minLength: 8)
                if let retryRelease, let retryAsset {
                    Button("重试下载") {
                        updateController.downloadUpdate(release: retryRelease, asset: retryAsset)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(.white.opacity(0.65), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.86)))
                }
            }
            .padding(10)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var autoBenchmarkSettingsCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    Label("定时测速与智能最优节点", systemImage: "sparkles")
                        .font(.system(size: 18, weight: .semibold))
                    Spacer()

                    Button {
                        showingSitePicker.toggle()
                    } label: {
                        Label("常用测速网站（\(settingsStore.enabledSiteTargets.count)）", systemImage: "globe")
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(.white.opacity(0.56), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.84)))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showingSitePicker, arrowEdge: .bottom) {
                        SiteTargetPickerPopover(settingsStore: settingsStore) {
                            showingSitePicker = false
                        }
                    }

                    Button {
                        if speedTestController.isAutoBenchmarkRunning {
                            speedTestController.cancelCurrentRun()
                        } else {
                            speedTestController.triggerManualAutoBenchmark(
                                settings: settingsStore.autoBenchmark,
                                subscriptionStore: subscriptionStore,
                                vpnController: vpnController
                            )
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if speedTestController.isAutoBenchmarkRunning {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            Text(speedTestController.isAutoBenchmarkRunning ? "停止优选" : "立即优选")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(speedTestController.isAutoBenchmarkRunning ? errorTextColor : GlassPalette.ink)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(
                            Capsule().fill(LinearGradient(
                                colors: [Color(red: 0.95, green: 1, blue: 0.30), Color(red: 0.26, green: 0.87, blue: 0.19)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ))
                        )
                        .overlay(Capsule().strokeBorder(.white.opacity(0.85)))
                    }
                    .buttonStyle(.plain)
                    .disabled(subscriptionStore.supportedNodes.isEmpty || (speedTestController.isRunning && !speedTestController.isAutoBenchmarkRunning))

                    Toggle("开启定时", isOn: $settingsStore.autoBenchmark.enabled)
                        .toggleStyle(.switch)
                }

                Text("当所有节点为 IP 服务器并由 TUN 自动绕过时，定时优选会在后台零断流直测各协议，按延迟与快测带宽综合评分，持续为您保持最优出口。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(GlassPalette.secondary)

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("定时间隔")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(GlassPalette.secondary)
                        Picker("定时间隔", selection: $settingsStore.autoBenchmark.interval) {
                            ForEach(AutoBenchmarkInterval.allCases) { interval in
                                Text(interval.displayName).tag(interval)
                            }
                        }
                        .labelsHidden()
                        .disabled(!settingsStore.autoBenchmark.enabled)
                    }
                    .frame(width: 175)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("优选测速档位")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(GlassPalette.secondary)
                        Picker("优选档位", selection: $settingsStore.autoBenchmark.profile) {
                            ForEach(AutoBenchmarkProfile.allCases) { profile in
                                Text(profile.displayName).tag(profile)
                            }
                        }
                        .labelsHidden()
                    }
                    .frame(width: 240)

                    VStack(alignment: .leading, spacing: 7) {
                        Toggle("自动切换至最优节点（高出 ≥12 分或当前故障时切换）", isOn: $settingsStore.autoBenchmark.autoSwitchEnabled)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.system(size: 12.5, weight: .medium))
                        Toggle("启动应用后自动执行一次优选", isOn: $settingsStore.autoBenchmark.runOnLaunch)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.system(size: 12.5, weight: .medium))
                            .disabled(!settingsStore.autoBenchmark.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let summary = speedTestController.lastAutoBenchmark, !summary.scores.isEmpty {
                    Divider().opacity(0.35)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("最近优选排行（\(summary.trigger.label) · \(SubscriptionDateFormat.string(from: summary.finishedAt))）")
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text(summary.note)
                                .font(.system(size: 12))
                                .foregroundStyle(successTextColor)
                                .lineLimit(1)
                        }

                        ForEach(Array(summary.scores.prefix(6).enumerated()), id: \.element.id) { idx, item in
                            HStack(spacing: 10) {
                                Text(item.hasValidScore ? "#\(idx + 1)" : "—")
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundStyle(idx == 0 && item.hasValidScore ? successTextColor : GlassPalette.secondary)
                                    .frame(width: 28, alignment: .leading)

                                Text(item.nodeTag)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                    .frame(width: 190, alignment: .leading)

                                Text(item.protocolKind.badgeTitle)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(GlassPalette.secondary)
                                    .frame(width: 145, alignment: .leading)

                                Text(item.summaryLine)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .foregroundStyle(
                                        item.hasValidScore
                                            ? GlassPalette.ink
                                            : (item.reachable ? warningTextColor : errorTextColor)
                                    )
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                let isCurrent = subscriptionStore.selectedNodeID == item.id
                                Button(isCurrent ? "当前" : "切换") {
                                    subscriptionStore.selectNode(item.id)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(isCurrent ? successTextColor : GlassPalette.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(
                                    isCurrent ? GlassPalette.green.opacity(0.16) : Color.white.opacity(0.55),
                                    in: Capsule()
                                )
                                .disabled(isCurrent || !item.reachable)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.white.opacity(0.36), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func applyPortInput() {
        let trimmed = portInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(trimmed), (1024...65535).contains(port) else {
            portErrorText = "端口须为 1024–65535 之间的整数"
            return
        }
        portErrorText = nil
        settingsStore.options.localProxyPort = port
    }

    private func submitBypassHost() {
        let err = settingsStore.addBypassHost(newBypassHost)
        bypassFeedback = err
        if err == nil {
            newBypassHost = ""
        }
    }

    // MARK: - Tab 3: Live Logs & Diagnostics

    private var filteredLogs: [TunnelLogLine] {
        telemetry.recentLogs.filter { entry in
            if onlyWarningsAndErrors && entry.level.rawValue > TunnelLogLine.Level.warn.rawValue {
                return false
            }
            let q = logSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty {
                return entry.message.localizedCaseInsensitiveContains(q) || entry.level.tag.localizedCaseInsensitiveContains(q)
            }
            return true
        }
    }

    private var diagnosticsTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Core Metrics & Exit Check
            HStack(alignment: .top, spacing: 16) {
                GlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("内核与隧道遥测", systemImage: "cpu")
                                .font(.system(size: 18, weight: .semibold))
                            Spacer()
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(telemetry.isStreaming ? GlassPalette.green : GlassPalette.secondary.opacity(0.4))
                                    .frame(width: 8, height: 8)
                                Text(telemetry.isStreaming ? "实时流已连接" : "等待 VPN 连接")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(GlassPalette.secondary)
                            }
                        }

                        HStack(spacing: 10) {
                            telemetryStatBox("sing-box 核心", MainAppLibboxBootstrap.coreVersion)
                            telemetryStatBox("核心内存", telemetry.isStreaming ? TrafficFormat.memory(telemetry.memoryBytes) : "—")
                            telemetryStatBox("活跃连接", telemetry.isStreaming ? "\(telemetry.connectionsIn)" : "—")
                        }
                        HStack(spacing: 10) {
                            telemetryStatBox("实时速率", telemetry.isStreaming ? "↓ \(TrafficFormat.rate(telemetry.downlinkBytesPerSec)) · ↑ \(TrafficFormat.rate(telemetry.uplinkBytesPerSec))" : "—")
                            telemetryStatBox("会话流量", telemetry.isStreaming ? "↓ \(TrafficFormat.bytes(telemetry.downlinkTotalBytes)) · ↑ \(TrafficFormat.bytes(telemetry.uplinkTotalBytes))" : "—")
                        }

                        HStack(spacing: 8) {
                            Button {
                                telemetry.closeAllConnections()
                            } label: {
                                Label("关闭全部活跃连接", systemImage: "bolt.slash")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(.white.opacity(0.54), in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.84)))
                            }
                            .buttonStyle(.plain)
                            .disabled(!telemetry.isStreaming)
                            .help("立即断开现有长连接，让新规则或新节点即刻生效")

                            Button {
                                let report = telemetry.buildSanitizedDiagnosticSummary(
                                    connectionState: vpnController.connectionState,
                                    routingMode: vpnController.routingMode,
                                    summary: vpnController.lastBuiltSummary,
                                    options: settingsStore.options
                                )
                                copyToPasteboard(report)
                                copiedDiagnostic = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                    copiedDiagnostic = false
                                }
                            } label: {
                                Label(copiedDiagnostic ? "已复制诊断报告" : "复制脱敏诊断报告", systemImage: copiedDiagnostic ? "checkmark" : "doc.on.clipboard")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(copiedDiagnostic ? successTextColor : GlassPalette.ink)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(.white.opacity(0.54), in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.84)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("当前出口 IP 与连通性检测", systemImage: "globe.asia.australia")
                                .font(.system(size: 18, weight: .semibold))
                            Spacer()
                            Button {
                                telemetry.checkExitConnectivity()
                            } label: {
                                HStack(spacing: 5) {
                                    if telemetry.isCheckingExit {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "magnifyingglass")
                                            .font(.system(size: 12, weight: .semibold))
                                    }
                                    Text(telemetry.isCheckingExit ? "检测中…" : "立即检测")
                                        .font(.system(size: 12.5, weight: .semibold))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.white.opacity(0.62), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.86)))
                            }
                            .buttonStyle(.plain)
                            .disabled(telemetry.isCheckingExit)
                        }

                        if let exit = telemetry.exitCheckResult {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text(exit.ip)
                                        .font(.system(size: 18, weight: .bold, design: .monospaced))
                                        .textSelection(.enabled)
                                    Text("\(exit.latencyMs) ms")
                                        .font(.system(size: 12, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(successTextColor)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(GlassPalette.green.opacity(0.16), in: Capsule())
                                }
                                Text("地区 / 节点：\(exit.locationSummary)")
                                    .font(.system(size: 13))
                                    .foregroundStyle(GlassPalette.secondary)
                                if let org = exit.organization, !org.isEmpty {
                                    Text("运营商 / ASN：\(org)")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(GlassPalette.secondary)
                                }
                                Text("检测时间：\(SubscriptionDateFormat.string(from: exit.checkedAt))")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(GlassPalette.secondary)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.white.opacity(0.42), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } else if let err = telemetry.exitCheckError {
                            Text(err)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(errorTextColor)
                        } else {
                            Text("点击「立即检测」向 Cloudflare 测速元数据端点发起一次 HTTPS 请求，快速验证当前系统实际出口 IP、所在国家/城市与响应延迟。")
                                .font(.system(size: 13))
                                .foregroundStyle(GlassPalette.secondary)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            // Live Logs Card
            GlassPanel {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Label("实时隧道日志（已自动脱敏）", systemImage: "doc.plaintext")
                            .font(.system(size: 18, weight: .semibold))
                        Spacer(minLength: 8)

                        TextField("搜索日志关键词…", text: $logSearchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 10)
                            .frame(width: 190, height: 30)
                            .background(.white.opacity(0.55), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.84)))

                        Toggle("仅警告/错误", isOn: $onlyWarningsAndErrors)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.system(size: 12.5))

                        Button {
                            telemetry.clearLogs()
                        } label: {
                            Text("清空")
                                .font(.system(size: 12.5, weight: .semibold))
                                .padding(.horizontal, 11)
                                .frame(height: 30)
                                .background(.white.opacity(0.45), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.76)))
                        }
                        .buttonStyle(.plain)
                        .disabled(telemetry.recentLogs.isEmpty)
                    }

                    if filteredLogs.isEmpty {
                        Text(telemetry.isStreaming
                             ? "当前暂无匹配的运行日志（可在「通用与代理」将日志级别设为「标准」查看连接路由明细）。"
                             : "连接 VPN 后，这里会实时展示 PacketTunnel 内核脱敏后的运行日志。")
                            .font(.system(size: 13))
                            .foregroundStyle(GlassPalette.secondary)
                            .padding(.vertical, 24)
                            .frame(maxWidth: .infinity, alignment: .center)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(filteredLogs.reversed()) { line in
                                    HStack(alignment: .top, spacing: 8) {
                                        Text(line.level.tag)
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(logLevelColor(line.level))
                                            .frame(width: 44, alignment: .leading)
                                        Text(line.message)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(GlassPalette.ink)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(.white.opacity(0.36), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                            }
                        }
                        .frame(height: 290)
                    }
                }
                .padding(18)
            }
        }
    }

    private func telemetryStatBox(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(GlassPalette.secondary)
            Text(value)
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.42), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func logLevelColor(_ level: TunnelLogLine.Level) -> Color {
        switch level {
        case .panic, .fatal, .error: return errorTextColor
        case .warn: return warningTextColor
        case .info: return successTextColor
        case .debug, .trace: return GlassPalette.secondary
        }
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
