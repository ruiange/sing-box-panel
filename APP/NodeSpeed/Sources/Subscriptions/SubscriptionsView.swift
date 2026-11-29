import AppKit
import SwiftUI

struct SubscriptionsView: View {
    @ObservedObject var store: SubscriptionStore
    let onReturnToHome: () -> Void
    var onSubscriptionRemoved: () -> Void = {}

    @State private var showingRemoveConfirmation = false

    private let warningTextColor = Color(red: 0.53, green: 0.23, blue: 0.01)
    private let errorTextColor = Color(red: 0.68, green: 0.11, blue: 0.11)
    private let successTextColor = Color(red: 0.04, green: 0.42, blue: 0.12)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            importCard

            if let active = store.activeSubscription {
                activeSubscriptionCard(active)
                nodesCard(active.parsed)
            } else if store.operationState != .importing {
                onboardingCard
            }
        }
        .foregroundStyle(GlassPalette.ink)
        .onChange(of: store.urlInput) { _ in
            if store.importError != nil {
                store.clearImportError()
            }
        }
        .alert("移除已保存的设备订阅？", isPresented: $showingRemoveConfirmation) {
            Button("取消", role: .cancel) {}
            Button("移除订阅", role: .destructive) {
                onSubscriptionRemoved()
                store.removeSubscription()
            }
        } message: {
            Text("将自动断开当前 VPN 连接并从本机钥匙串删除已保存的订阅地址与节点凭据。")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 12) {
                    Capsule()
                        .fill(LinearGradient(colors: [.yellow, .green], startPoint: .top, endPoint: .bottom))
                        .frame(width: 6, height: 36)
                    Text("订阅管理")
                        .font(.system(size: 35, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }
                Text("导入面板设备的 sing-box 订阅，按配置字段识别协议并选择测速节点")
                    .font(.system(size: 14))
                    .foregroundStyle(GlassPalette.secondary)
                    .padding(.leading, 18)
            }

            Spacer(minLength: 8)

            if store.hasSubscription {
                Button(action: onReturnToHome) {
                    HStack(spacing: 7) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 14, weight: .semibold))
                        Text("返回代理连接")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 41)
                    .background(.white.opacity(0.42), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                            .strokeBorder(.white.opacity(0.87), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 3)
        .padding(.bottom, 4)
    }

    private var importCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Label(store.hasSubscription ? "更换设备订阅" : "导入设备订阅", systemImage: "link.badge.plus")
                        .font(.system(size: 19, weight: .semibold))
                    Spacer(minLength: 8)
                    Text("支持 /sub/{token}/sing-box 或基础路径 /sub/{token}")
                        .font(.system(size: 13))
                        .foregroundStyle(GlassPalette.secondary)
                }

                HStack(spacing: 10) {
                    TextField(
                        store.hasSubscription
                            ? "粘贴新的面板设备订阅地址以替换当前订阅"
                            : "例如 http://服务器IP:9443/sub/…/sing-box",
                        text: $store.urlInput
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    .background(.white.opacity(0.56), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(.white.opacity(0.85), lineWidth: 1)
                    )
                    .disabled(store.isBusy)
                    .onSubmit {
                        store.importFromInput()
                    }
                    .accessibilityLabel("设备订阅地址")

                    Button {
                        if let text = NSPasteboard.general.string(forType: .string)?
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                           !text.isEmpty {
                            store.urlInput = text
                            store.importFromInput()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("粘贴并导入")
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 42)
                        .background(.white.opacity(0.52), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.84), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isBusy)
                    .help("从系统剪贴板读取订阅地址并立即导入")

                    Button {
                        store.importFromInput()
                    } label: {
                        HStack(spacing: 7) {
                            if store.operationState == .importing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            Text(importButtonTitle)
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .padding(.horizontal, 20)
                        .frame(height: 42)
                        .background {
                            Capsule().fill(LinearGradient(
                                colors: [
                                    Color(red: 0.95, green: 1, blue: 0.30),
                                    Color(red: 0.26, green: 0.87, blue: 0.19)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ))
                        }
                        .overlay(Capsule().strokeBorder(.white.opacity(0.78), lineWidth: 1))
                        .opacity(store.isBusy ? 0.7 : 1)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isBusy)
                }

                Text("输入面板基础订阅路径 /sub/{token} 时会自动补齐 /sing-box 并保留原有协议、主机与端口。订阅链接和节点凭据仅保存在本机钥匙串，不写入日志。")
                    .font(.system(size: 13))
                    .foregroundStyle(GlassPalette.secondary)

                if store.inputUsesCleartextHTTP || store.activeUsesCleartextHTTP {
                    httpNoticeBanner
                }

                if store.operationState == .importing {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在从面板拉取并解析 sing-box 订阅配置…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(GlassPalette.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if let error = store.importError {
                    errorBanner(
                        title: "导入失败",
                        message: error.localizedDescription,
                        detail: error.recoverySuggestion,
                        keepsPrevious: store.hasSubscription
                    )
                }

                if let storageError = store.storageError {
                    errorBanner(
                        title: "本地存储提示",
                        message: storageError,
                        detail: nil,
                        keepsPrevious: false
                    )
                }
            }
            .padding(18)
        }
    }

    private var importButtonTitle: String {
        if store.operationState == .importing {
            return "导入中…"
        }
        return store.hasSubscription ? "更换订阅" : "导入订阅"
    }

    private var httpNoticeBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundStyle(.orange)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("明文 HTTP 传输提示")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(warningTextColor)
                Text("默认部署可通过 HTTP 9443 导入设备订阅，但订阅链接与节点配置会以明文经过网络传输。若面板已启用域名 HTTPS，建议改用 HTTPS 订阅地址。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(warningTextColor.opacity(0.92))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 1)
        )
    }

    private func errorBanner(
        title: String,
        message: String,
        detail: String?,
        keepsPrevious: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "xmark.octagon.fill")
                .font(.system(size: 15))
                .foregroundStyle(errorTextColor)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(errorTextColor)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(GlassPalette.ink)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(GlassPalette.secondary)
                }
                if keepsPrevious {
                    Text("已保留上次成功导入的订阅配置与当前节点选择。")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(warningTextColor)
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.red.opacity(0.28), lineWidth: 1)
        )
    }

    private func activeSubscriptionCard(_ active: ActiveSubscription) -> some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Label("当前设备订阅", systemImage: "checkmark.shield")
                                .font(.system(size: 19, weight: .semibold))
                            statusCapsule(
                                active.parsed.structure.displayName,
                                foreground: GlassPalette.secondary,
                                background: .white.opacity(0.55)
                            )
                            statusCapsule(
                                active.source.usesCleartextHTTP ? "明文 HTTP" : "HTTPS",
                                foreground: active.source.usesCleartextHTTP ? warningTextColor : successTextColor,
                                background: active.source.usesCleartextHTTP
                                    ? Color.orange.opacity(0.18)
                                    : GlassPalette.green.opacity(0.16)
                            )
                            statusCapsule(
                                "已存钥匙串",
                                foreground: GlassPalette.secondary,
                                background: .white.opacity(0.45)
                            )
                        }

                        HStack(spacing: 8) {
                            Text(active.source.maskedURLDescription)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(GlassPalette.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if active.source.didAppendSingBoxFormat {
                                Text("已自动补齐 /sing-box")
                                    .font(.system(size: 12))
                                    .foregroundStyle(GlassPalette.secondary)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        Button {
                            store.refreshActiveSubscription()
                        } label: {
                            HStack(spacing: 6) {
                                if store.operationState == .refreshing {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                Text(store.operationState == .refreshing ? "刷新中…" : "刷新订阅")
                                    .font(.system(size: 13.5, weight: .semibold))
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(.white.opacity(0.55), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.85), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isBusy)

                        Button {
                            showingRemoveConfirmation = true
                        } label: {
                            Text("移除订阅")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(errorTextColor)
                                .padding(.horizontal, 13)
                                .frame(height: 36)
                                .background(Color.red.opacity(0.08), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.red.opacity(0.24), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isBusy)
                    }
                }

                HStack(spacing: 10) {
                    summaryCell(
                        title: "上次可用同步",
                        value: SubscriptionDateFormat.string(from: active.source.lastSyncedAt),
                        tint: GlassPalette.ink
                    )
                    summaryCell(
                        title: "识别节点",
                        value: active.parsed.unsupportedNodes.isEmpty
                            ? "\(active.parsed.nodes.count) 个（全部可用）"
                            : "\(active.parsed.nodes.count) 个（可选 \(active.parsed.supportedNodes.count) / 暂未支持 \(active.parsed.unsupportedNodes.count)）",
                        tint: active.parsed.supportedNodes.isEmpty ? warningTextColor : successTextColor
                    )
                    summaryCell(
                        title: "当前选中节点",
                        value: store.selectedNode.map { "\($0.tag) · \($0.protocolKind.badgeTitle)" } ?? "无可选节点",
                        tint: store.selectedNode == nil ? warningTextColor : GlassPalette.ink
                    )
                }

                if let outcome = store.lastRefreshOutcome {
                    refreshOutcomeRow(outcome, lastSyncedAt: active.source.lastSyncedAt)
                }
            }
            .padding(18)
        }
    }

    private func summaryCell(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(GlassPalette.secondary)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .truncationMode(.middle)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.36), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(.white.opacity(0.72), lineWidth: 1)
        )
    }

    private func refreshOutcomeRow(_ outcome: SubscriptionRefreshOutcome, lastSyncedAt: Date) -> some View {
        let failed = outcome.status == .failed
        let accentColor = failed ? errorTextColor : successTextColor
        let dotColor = failed ? Color.red : GlassPalette.green

        return HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 9, height: 9)
                .padding(.top, 5)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(failed ? "最近一次刷新失败" : "最近一次刷新成功")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accentColor)
                    Text(SubscriptionDateFormat.string(from: outcome.timestamp))
                        .font(.system(size: 12))
                        .foregroundStyle(GlassPalette.secondary)
                        .monospacedDigit()
                }
                Text(outcome.message)
                    .font(.system(size: 13))
                    .foregroundStyle(GlassPalette.ink)
                if failed {
                    Text("已保留上次可用同步（\(SubscriptionDateFormat.string(from: lastSyncedAt))）的节点列表与当前选中节点。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(warningTextColor)
                }
                if let detail = outcome.detail, !detail.isEmpty, failed {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(GlassPalette.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (failed ? Color.red.opacity(0.09) : GlassPalette.green.opacity(0.10)),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(failed ? Color.red.opacity(0.24) : GlassPalette.green.opacity(0.25), lineWidth: 1)
        )
    }

    private func nodesCard(_ parsed: ParsedSubscription) -> some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Label("已取得的协议与节点", systemImage: "list.bullet.rectangle")
                        .font(.system(size: 19, weight: .semibold))
                    Spacer(minLength: 8)
                    Text("支持全部 13 种面板协议（含 Naive HTTP/2、HTTP/3）")
                        .font(.system(size: 12.5))
                        .foregroundStyle(GlassPalette.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("可选节点（\(parsed.supportedNodes.count)）")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(GlassPalette.secondary)

                    if parsed.supportedNodes.isEmpty {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 9, height: 9)
                                .accessibilityHidden(true)
                            Text("这份订阅已解析，但没有当前内置 sing-box 核心支持的协议节点。")
                                .font(.system(size: 13.5))
                                .foregroundStyle(warningTextColor)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
                        )
                    } else {
                        ForEach(parsed.supportedNodes) { node in
                            supportedNodeRow(node)
                        }
                    }
                }

                if !parsed.unsupportedNodes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("暂未支持的协议（\(parsed.unsupportedNodes.count)）")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(GlassPalette.secondary)
                            .padding(.top, 4)

                        ForEach(parsed.unsupportedNodes) { node in
                            unsupportedNodeRow(node)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func supportedNodeRow(_ node: SubscriptionNode) -> some View {
        let isSelected = store.selectedNodeID == node.id

        return Button {
            store.selectNode(node.id)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isSelected ? GlassPalette.green : GlassPalette.secondary.opacity(0.55))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(node.tag)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if node.isDefaultInSubscription {
                            statusCapsule(
                                "订阅默认",
                                foreground: GlassPalette.secondary,
                                background: .white.opacity(0.55)
                            )
                        }
                    }

                    HStack(spacing: 8) {
                        Text(node.protocolKind.displayName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(successTextColor)
                        if let endpoint = node.endpointSummary {
                            Text("·")
                                .foregroundStyle(GlassPalette.secondary.opacity(0.6))
                            Text(endpoint)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(GlassPalette.secondary)
                        }
                    }
                }

                Spacer(minLength: 8)

                statusCapsule(
                    isSelected ? "当前选中" : "设为当前节点",
                    foreground: isSelected ? successTextColor : GlassPalette.ink,
                    background: isSelected ? GlassPalette.green.opacity(0.18) : .white.opacity(0.55)
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (isSelected ? Color.white.opacity(0.64) : Color.white.opacity(0.36)),
                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        isSelected ? GlassPalette.green.opacity(0.55) : Color.white.opacity(0.72),
                        lineWidth: isSelected ? 1.4 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func unsupportedNodeRow(_ node: SubscriptionNode) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color.orange)
                .frame(width: 9, height: 9)
                .padding(.horizontal, 4)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(node.tag)
                        .font(.system(size: 14.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(node.protocolKind.displayName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(warningTextColor)
                    if let endpoint = node.endpointSummary {
                        Text(endpoint)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(GlassPalette.secondary)
                    }
                }
                if let reason = node.effectiveUnsupportedReason {
                    Text(reason)
                        .font(.system(size: 12.5))
                        .foregroundStyle(GlassPalette.secondary)
                }
            }

            Spacer(minLength: 8)

            statusCapsule(
                "暂未支持",
                foreground: warningTextColor,
                background: Color.orange.opacity(0.18)
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.24), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(.white.opacity(0.58), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private var onboardingCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 12) {
                Label("尚未导入设备订阅", systemImage: "tray")
                    .font(.system(size: 18, weight: .semibold))
                VStack(alignment: .leading, spacing: 8) {
                    onboardingStep("1", "在面板「设备管理」新增或选择一台设备，复制其 sing-box 订阅链接（或基础链接 /sub/{token}）。")
                    onboardingStep("2", "粘贴到上方输入框导入，支持旧单协议（proxy）与多协议（selector）两种结构。")
                    onboardingStep("3", "导入后在可选节点中切换协议，所选真实节点名与协议会同步显示到「节点测速」顶部。")
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func onboardingStep(_ index: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(index)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(successTextColor)
                .frame(width: 22, height: 22)
                .background(GlassPalette.green.opacity(0.16), in: Circle())
            Text(text)
                .font(.system(size: 13.5))
                .foregroundStyle(GlassPalette.secondary)
                .padding(.top, 2)
        }
    }

    private func statusCapsule(_ title: String, foreground: Color, background: Color) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(background, in: Capsule())
    }
}

struct NodePickerPopoverView: View {
    @ObservedObject var store: SubscriptionStore
    let onSelectAndClose: () -> Void
    let onOpenSubscriptions: () -> Void

    private let warningTextColor = Color(red: 0.53, green: 0.23, blue: 0.01)
    private let errorTextColor = Color(red: 0.68, green: 0.11, blue: 0.11)
    private let successTextColor = Color(red: 0.04, green: 0.42, blue: 0.12)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("选择节点")
                        .font(.system(size: 16, weight: .bold))
                    Text(headerSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(GlassPalette.secondary)
                }
                Spacer(minLength: 8)
                if store.hasSubscription {
                    Button {
                        store.refreshActiveSubscription()
                    } label: {
                        HStack(spacing: 4) {
                            if store.operationState == .refreshing {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            Text(store.operationState == .refreshing ? "刷新中" : "刷新")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isBusy)
                }
            }

            if let active = store.activeSubscription {
                if let outcome = store.lastRefreshOutcome, outcome.status == .failed {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(errorTextColor)
                            .padding(.top, 1)
                        Text("最近刷新失败：\(outcome.message)。当前仍保留上次可用节点。")
                            .font(.system(size: 12))
                            .foregroundStyle(errorTextColor)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if active.parsed.supportedNodes.isEmpty {
                            Text("当前订阅中没有当前内置 sing-box 核心支持的协议节点。")
                                .font(.system(size: 12.5))
                                .foregroundStyle(warningTextColor)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else {
                            sectionLabel("可选节点（\(active.parsed.supportedNodes.count)）")
                            ForEach(active.parsed.supportedNodes) { node in
                                popoverSupportedRow(node)
                            }
                        }

                        if !active.parsed.unsupportedNodes.isEmpty {
                            sectionLabel("暂未支持（\(active.parsed.unsupportedNodes.count)）")
                                .padding(.top, 4)
                            ForEach(active.parsed.unsupportedNodes) { node in
                                popoverUnsupportedRow(node)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 330)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("尚未导入设备订阅，导入后即可在「节点测速」中真实测试节点带宽与网站响应。")
                        .font(.system(size: 13))
                        .foregroundStyle(GlassPalette.secondary)
                    Text("导入面板设备的 sing-box 订阅后，可在此切换全部 13 种面板协议节点。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(GlassPalette.secondary)
                }
                .padding(.vertical, 4)
            }

            Divider()

            HStack {
                if let source = store.activeSubscription?.source {
                    Text(source.hostSummary)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(GlassPalette.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button(action: onOpenSubscriptions) {
                    Label(store.hasSubscription ? "管理订阅" : "前往订阅管理导入", systemImage: "gearshape")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(successTextColor)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(width: 390)
        .foregroundStyle(GlassPalette.ink)
        .preferredColorScheme(.light)
    }

    private var headerSubtitle: String {
        guard let active = store.activeSubscription else {
            return "预览模式 · 尚未导入订阅"
        }
        return "\(active.parsed.structure.displayName) · 可选 \(active.parsed.supportedNodes.count) / 共 \(active.parsed.nodes.count)"
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(GlassPalette.secondary)
    }

    private func popoverSupportedRow(_ node: SubscriptionNode) -> some View {
        let isSelected = store.selectedNodeID == node.id

        return Button {
            store.selectNode(node.id)
            onSelectAndClose()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isSelected ? GlassPalette.green : GlassPalette.secondary.opacity(0.45))

                VStack(alignment: .leading, spacing: 2) {
                    Text(node.tag)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(node.protocolKind.displayName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(successTextColor)
                        if let endpoint = node.endpointSummary {
                            Text(endpoint)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(GlassPalette.secondary)
                        }
                    }
                }

                Spacer(minLength: 4)

                if isSelected {
                    Text("当前")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(successTextColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(GlassPalette.green.opacity(0.16), in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (isSelected ? GlassPalette.green.opacity(0.11) : Color.black.opacity(0.03)),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func popoverUnsupportedRow(_ node: SubscriptionNode) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.orange)
                .frame(width: 7, height: 7)
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 2) {
                Text(node.tag)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(GlassPalette.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(node.protocolKind.displayName)
                    .font(.system(size: 11.5))
                    .foregroundStyle(warningTextColor)
            }

            Spacer(minLength: 4)

            Text("暂未支持")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(warningTextColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.16), in: Capsule())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.02), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
