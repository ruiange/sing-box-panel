import SwiftUI

struct SiteTargetPickerPopover: View {
    @ObservedObject var settingsStore: AppSettingsStore
    var onDone: () -> Void = {}

    @State private var customName: String = ""
    @State private var customURL: String = ""
    @State private var feedbackMessage: String?

    private let warningTextColor = Color(red: 0.53, green: 0.23, blue: 0.01)
    private let successTextColor = Color(red: 0.04, green: 0.42, blue: 0.12)

    private var customSites: [SiteTarget] {
        settingsStore.enabledSiteTargets.filter { !$0.isBuiltin }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("选择常用测速网站（已选 \(settingsStore.enabledSiteTargets.count)）")
                    .font(.system(size: 15, weight: .bold))
                Spacer()
                Button("核心 3 站") {
                    settingsStore.selectCoreThreeSites()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(GlassPalette.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.05), in: Capsule())

                Button("全部 8 站") {
                    settingsStore.selectAllBuiltinSites()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(successTextColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(GlassPalette.green.opacity(0.14), in: Capsule())
            }

            let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(SiteTarget.builtinPresets) { site in
                    let enabled = settingsStore.isSiteEnabled(site)
                    Button {
                        settingsStore.toggleBuiltinSite(site)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: enabled ? "checkmark.square.fill" : "square")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(enabled ? GlassPalette.green : GlassPalette.secondary.opacity(0.45))
                            SiteMark(site: site).frame(width: 18, height: 18)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(site.displayName)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                Text(site.category)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(GlassPalette.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(
                            (enabled ? GlassPalette.green.opacity(0.08) : Color.black.opacity(0.03)),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(enabled ? GlassPalette.green.opacity(0.42) : Color.black.opacity(0.08), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 7) {
                Text("更多常用网站快捷添加")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(GlassPalette.secondary)

                HStack(spacing: 6) {
                    ForEach(SiteTarget.quickAddSuggestions) { suggestion in
                        let alreadyAdded = settingsStore.isSiteEnabled(suggestion)
                        Button {
                            settingsStore.addSuggestedSite(suggestion)
                        } label: {
                            Text(alreadyAdded ? "✓ \(suggestion.displayName)" : "+ \(suggestion.displayName)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(alreadyAdded ? successTextColor : GlassPalette.ink)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    alreadyAdded ? GlassPalette.green.opacity(0.14) : Color.black.opacity(0.05),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(alreadyAdded)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("添加自定义 HTTPS 测速网站")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(GlassPalette.secondary)

                HStack(spacing: 6) {
                    TextField("名称（可选）", text: $customName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 96)
                    TextField("https://cursor.com", text: $customURL)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { submitCustomSite() }
                    Button("添加", action: submitCustomSite)
                        .buttonStyle(.borderedProminent)
                        .tint(GlassPalette.green)
                }

                if let msg = feedbackMessage {
                    Text(msg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(warningTextColor)
                }

                if !customSites.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(customSites) { site in
                            HStack(spacing: 8) {
                                SiteMark(site: site).frame(width: 16, height: 16)
                                Text(site.displayName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text(site.urlString)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(GlassPalette.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button {
                                    settingsStore.removeCustomSite(id: site.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(GlassPalette.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 440)
        .foregroundStyle(GlassPalette.ink)
        .preferredColorScheme(.light)
    }

    private func submitCustomSite() {
        let err = settingsStore.addCustomSite(name: customName, rawURL: customURL)
        feedbackMessage = err
        if err == nil {
            customName = ""
            customURL = ""
        }
    }
}
