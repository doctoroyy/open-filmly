import OpenFilmlyCore
import SwiftUI

extension AppState {
    /// 仅切换当前激活的模型服务商（需已完成配置）。对应 Flutter `LlmSettingsNotifier.setActiveProvider`。
    func agentSetActiveLlmProvider(_ providerId: String) async {
        guard let configRepo else { return }
        let updated = try? await configRepo.updateAppConfig { cfg in
            var llm = cfg.effectiveLlmSettings
            llm.activeProviderId = providerId
            cfg.llm = llm
        }
        if let updated { config = updated }
    }
}

/// Agent 顶栏的 Provider / 模型快捷切换面板（桌面为居中对话框，移动端为底部弹层）。
/// 移植自 Flutter `_ProviderSwitcherPanel`。
struct AgentProviderSwitcherPanel: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let isSheet: Bool
    let onClose: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        let settings = appState.config.effectiveLlmSettings
        let configuredIds = settings.configuredProviderIds

        VStack(alignment: .leading, spacing: 0) {
            if isSheet {
                RoundedRectangle(cornerRadius: 2)
                    .fill(t.surface3)
                    .frame(width: 36, height: 4)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 12)
            }

            HStack(spacing: 0) {
                Text("切换模型服务")
                    .font(.system(size: 16.5, weight: .bold))
                    .tracking(-0.3)
                    .foregroundStyle(t.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(t.textMuted)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("关闭")
            }

            Text("可直接在已配置的服务商或推荐模型间切换。")
                .font(.system(size: 12))
                .foregroundStyle(t.textMuted)
                .padding(.top, 4)
                .padding(.bottom, 12)

            if configuredIds.isEmpty {
                Text("当前还没有已配置凭证的模型服务商。请先前往 AI 服务配置页填入 API Key 或连接本地 Ollama。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(t.textSecondary)
                    .lineSpacing(12.5 * 0.25)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .filmlyInsetDecoration(radius: 12)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(configuredIds, id: \.self) { id in
                            providerCard(id: id, settings: settings)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: isSheet ? nil : 360)
            }

            FilmlyButton(
                configuredIds.isEmpty ? "前往配置 AI 服务" : "管理 AI 服务设置",
                systemImage: "slider.horizontal.3",
                variant: configuredIds.isEmpty ? .primary : .secondary,
                fullWidth: true,
                action: onOpenSettings
            )
            .padding(.top, 14)
            .accessibilityIdentifier("agent_switcher_open_settings")
        }
        .padding(EdgeInsets(top: isSheet ? 10 : 18, leading: 18, bottom: 16, trailing: 18))
        .background(panelBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent_provider_switcher")
    }

    @ViewBuilder
    private var panelBackground: some View {
        if isSheet {
            // 底部弹层的圆角与底色由 sheet 自身提供
            Color.clear
        } else {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(t.surface1)
                .shadow(color: t.floatingShadowColor, radius: t.floatingShadowRadius, x: 0, y: t.floatingShadowY)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                )
        }
    }

    private func providerCard(id: String, settings: LlmSettings) -> some View {
        let preset = LlmProviderPresets.byIdOrCustom(id)
        let resolved = settings.resolveCredential(id)
        let active = settings.activeProviderId == id
        let currentModel = (resolved?.model.isEmpty == false) ? resolved!.model : preset.defaultModel
        var models: [String] = currentModel.isEmpty ? [] : [currentModel]
        for model in preset.suggestedModels where !models.contains(model) {
            models.append(model)
        }
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                Task {
                    await appState.agentSetActiveLlmProvider(id)
                    onClose()
                }
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(active ? t.accent : t.success).frame(width: 7, height: 7)
                    Text(preset.displayName)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(active ? t.accent : t.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(active ? "当前使用" : "切换")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(active ? t.accent : t.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("agent_switch_provider_\(preset.id)")

            if !models.isEmpty, let resolved {
                AgentWrapLayout(spacing: 6, alignment: .leading) {
                    ForEach(models, id: \.self) { model in
                        AgentSwitcherModelChip(label: model, selected: active && currentModel == model) {
                            Task {
                                try? await appState.saveLlmCredentialAndActivate(
                                    providerId: id,
                                    credential: LlmProviderConfig(
                                        apiKey: resolved.apiKey,
                                        baseUrl: resolved.baseUrl,
                                        model: model
                                    )
                                )
                                onClose()
                            }
                        }
                        .accessibilityIdentifier("agent_switch_model_\(preset.id)_\(model)")
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(active ? t.accentSoft : t.surface2))
        .overlay(shape.strokeBorder(active ? t.accent : Color.clear, lineWidth: FilmlyThemeTokens.borderWidth))
    }
}

private struct AgentSwitcherModelChip: View {
    @Environment(\.filmlyTokens) private var t

    let label: String
    let selected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Text(label)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? t.onAccent : t.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(selected ? t.accent : t.surface1))
                .overlay(
                    Capsule().strokeBorder(
                        selected ? t.accent : t.borderSubtle,
                        lineWidth: FilmlyThemeTokens.borderWidth
                    )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// 自动换行的流式布局（对应 Flutter `Wrap`），支持行内左对齐或居中。
struct AgentWrapLayout: Layout {
    enum RowAlignment {
        case leading
        case center
    }

    var spacing: CGFloat = 8
    var alignment: RowAlignment = .leading

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if !current.indices.isEmpty && needed > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        let rows = rows(maxWidth: maxWidth, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: alignment == .center && proposal.width != nil ? maxWidth : width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(maxWidth: bounds.width, subviews: subviews) {
            var x = alignment == .center ? bounds.minX + (bounds.width - row.width) / 2 : bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
}
