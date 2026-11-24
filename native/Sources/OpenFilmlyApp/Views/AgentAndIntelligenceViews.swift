import OpenFilmlyCore
import SwiftUI

// MARK: - Media Agent 多轮对话与计划回滚工作台

public struct AgentWorkbenchView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var promptInput: String = ""
    @State private var isSending = false

    public init() {}

    private var slashSuggestions: [AgentSlashCommand] {
        let trimmed = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("/") ? AgentSlashCommand.matching(prefix: trimmed) : []
    }

    public var body: some View {
        VStack(spacing: 0) {
            conversationStrip
            Divider().overlay(t.divider)

            if !appState.entitlementStore.isEntitled {
                lockedOverlay
            } else {
                messagesArea
                if !slashSuggestions.isEmpty {
                    slashSuggestionBar
                }
                composerBar
            }
        }
        .background(t.canvas.ignoresSafeArea())
        .navigationTitle("Media Agent 工作台")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var conversationStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    Task { await appState.createNewConversation() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                        Text("新对话")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(t.onAccent)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Capsule().fill(t.accent))
                }
                .buttonStyle(.plain)

                ForEach(appState.conversations) { conv in
                    let active = conv.id == appState.activeConversationId
                    Button {
                        Task { await appState.selectConversation(conv.id) }
                    } label: {
                        Text(conv.title)
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? t.textPrimary : t.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(Capsule().fill(active ? t.surface2 : t.surface1))
                            .overlay(Capsule().strokeBorder(active ? t.accent.opacity(0.45) : t.borderSubtle, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var lockedOverlay: some View {
        ScrollView {
            VStack(spacing: 16) {
                FilmlyCard {
                    FilmlyEmptyState(
                        icon: "sparkles",
                        title: "解锁 Media Agent 智能工作台",
                        message: "一次买断 Open Filmly AI Pro，体验多轮对话工具调用、片库体检、可审批重命名方案与安全快照回滚。",
                        actionTitle: "了解并解锁 AI Pro"
                    ) {
                        appState.pushDestination(.paywall)
                    }
                }
            }
            .padding(20)
        }
    }

    private var messagesArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if appState.activeMessages.isEmpty {
                    welcomePromptCard
                } else {
                    ForEach(appState.activeMessages) { msg in
                        messageCard(msg)
                    }
                }
            }
            .padding(16)
            .padding(.bottom, 12)
        }
    }

    private var welcomePromptCard: some View {
        FilmlyCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    FilmlyIconPlate(systemName: "sparkles", emphasized: true, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Open Filmly 智能影视管家")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(t.textPrimary)
                        Text("支持 `/` 快捷斜杠指令与自然语言工具链执行")
                            .font(.system(size: 12))
                            .foregroundStyle(t.textSecondary)
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
                    ForEach(AgentSlashCommand.allCases) { cmd in
                        Button {
                            Task {
                                isSending = true
                                defer { isSending = false }
                                await appState.sendAgentMessage(cmd.rawValue)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(cmd.rawValue)
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .foregroundStyle(t.accent)
                                Text(cmd.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(t.textPrimary)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(t.borderSubtle, lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("agent_slash_chip_\(cmd.rawValue.dropFirst())")
                    }
                }
            }
        }
    }

    private func messageCard(_ msg: AgentConversationMessage) -> some View {
        let isUser = msg.role == .user
        return HStack {
            if isUser { Spacer(minLength: 40) }
            FilmlyCard(
                radius: 16,
                padding: 13,
                backgroundColor: isUser ? t.accentSoft : t.surface1
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(isUser ? "我" : "Filmly Agent")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(isUser ? t.accent : t.textSecondary)
                        Spacer()
                        ForEach(msg.toolTraces) { trace in
                            FilmlyBadge("\(trace.toolName) · \(trace.durationMs)ms", tone: trace.succeeded ? .success : .danger)
                        }
                    }

                    Text(msg.content)
                        .font(.system(size: 14))
                        .lineSpacing(3.5)
                        .foregroundStyle(t.textPrimary)

                    if !msg.items.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(msg.items.prefix(6)) { item in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(t.textPrimary)
                                        if !item.subtitle.isEmpty {
                                            Text(item.subtitle)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(t.textSecondary)
                                        }
                                    }
                                    Spacer()
                                    if let badge = item.badge {
                                        FilmlyBadge(badge, tone: .accent)
                                    }
                                }
                                .padding(9)
                                .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                            }
                        }
                    }

                    if let runId = msg.runId,
                       let run = appState.pendingAgentRuns.first(where: { $0.id == runId }) {
                        planExecutionBanner(run)
                    }

                    if !msg.actions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(msg.actions) { action in
                                    Button {
                                        handleAction(action)
                                    } label: {
                                        Text(action.label)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(t.accent)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(t.accentSoft))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            if !isUser { Spacer(minLength: 24) }
        }
    }

    private func planExecutionBanner(_ run: MediaAgentRun) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("计划状态：\(run.status.displayLabel)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(t.accent)
                Spacer()
                if run.status == .awaitingApproval || run.status == .planned {
                    FilmlyButton("审批并执行", variant: .accent) {
                        Task { await appState.approveAgentRun(runId: run.id) }
                    }
                    .accessibilityIdentifier("agent_approve_plan_button")
                } else if run.status == .completed && run.backupPath != nil {
                    FilmlyButton("一键回滚", variant: .danger) {
                        Task { await appState.rollbackAgentRun(runId: run.id) }
                    }
                    .accessibilityIdentifier("agent_rollback_button")
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
    }

    private var slashSuggestionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(slashSuggestions) { cmd in
                    Button {
                        promptInput = cmd.rawValue
                    } label: {
                        HStack(spacing: 5) {
                            Text(cmd.rawValue)
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundStyle(t.accent)
                            Text(cmd.title)
                                .font(.system(size: 12))
                                .foregroundStyle(t.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(t.surface2))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    private var composerBar: some View {
        HStack(spacing: 10) {
            TextField("输入指令（例如 /audit、/rename 或自然语言…）", text: $promptInput)
                .textFieldStyle(.plain)
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 12).fill(t.surface1))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
                .foregroundStyle(t.textPrimary)
                .accessibilityIdentifier("agent_prompt_field")

            FilmlyButton(isSending ? "思考中" : "发送", variant: .accent) {
                let text = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                promptInput = ""
                Task {
                    isSending = true
                    defer { isSending = false }
                    await appState.sendAgentMessage(text)
                }
            }
            .accessibilityIdentifier("agent_send_button")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(t.canvas)
    }

    private func handleAction(_ action: AgentResultAction) {
        switch action.actionType {
        case "open_media":
            if let id = action.targetId {
                appState.pushDestination(.mediaDetail(id))
            }
        case "approve_plan":
            if let runId = action.targetId {
                Task { await appState.approveAgentRun(runId: runId) }
            }
        case "open_collection":
            appState.pushDestination(.intelligenceHub)
        case "run_command":
            if let json = action.payloadJson,
               let data = json.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let cmd = obj["command"] as? String {
                Task { await appState.sendAgentMessage(cmd) }
            }
        default:
            break
        }
    }
}

// MARK: - AI 智能索引、合集、体检与个人观影记忆中心

public struct IntelligenceHubView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var newCollectionName = ""
    @State private var newCollectionQuery = ""

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. 全库智能索引操作
                FilmlyCard {
                    HStack(spacing: 12) {
                        FilmlyIconPlate(systemName: "cpu", emphasized: true, size: 40)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("全库智能语义与硬解索引")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(t.textPrimary)
                            Text("本地中文/英文向量投影 + 字幕分段 + 编码画像，无需上传影片文件")
                                .font(.system(size: 12))
                                .foregroundStyle(t.textSecondary)
                        }
                        Spacer()
                        FilmlyButton(appState.isBusy ? "索引中" : "重建索引", variant: .accent) {
                            Task { await appState.rebuildIntelligenceIndex() }
                        }
                    }
                }

                // 2. 片库健康体检结果
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("片库健康体检")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(t.textPrimary)
                            Spacer()
                            FilmlyButton("立即体检", variant: .secondary) {
                                Task { await appState.runHealthAudit() }
                            }
                        }
                        if let report = appState.healthReport {
                            HStack(spacing: 8) {
                                FilmlyBadge("共 \(report.totalItems) 部")
                                FilmlyBadge("重复 \(report.duplicateCount)", tone: report.duplicateCount > 0 ? .danger : .success)
                                FilmlyBadge("缺海报 \(report.missingPosterCount)", tone: report.missingPosterCount > 0 ? .gold : .success)
                                FilmlyBadge("待清理命名 \(report.dirtyTitleCount)", tone: report.dirtyTitleCount > 0 ? .accent : .success)
                            }
                        }
                    }
                }

                // 3. 个人观影记忆画像
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("个人观影记忆画像")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(t.textPrimary)
                            Spacer()
                            FilmlyButton("刷新画像", variant: .secondary) {
                                Task { await appState.refreshPersonalMemory() }
                            }
                        }
                        if let profile = appState.memoryProfile {
                            Text(profile.summaryText)
                                .font(.system(size: 13.5))
                                .foregroundStyle(t.textSecondary)
                            HStack(spacing: 6) {
                                ForEach(profile.favoriteGenres, id: \.self) { genre in
                                    FilmlyBadge(genre, tone: .accent)
                                }
                            }
                        } else {
                            Text("累计观影事件将自动归纳偏爱题材、跳过片头习惯与口碑偏好。")
                                .font(.system(size: 13))
                                .foregroundStyle(t.textSecondary)
                        }
                    }
                }

                // 4. 智能合集管理
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 12) {
                        FilmlySectionHeader("智能合集", subtitle: "共 \(appState.smartCollections.count) 个动态影单")
                        HStack(spacing: 8) {
                            TextField("合集名称（如 4K 科幻）", text: $newCollectionName)
                                .textFieldStyle(.plain)
                                .padding(9)
                                .background(RoundedRectangle(cornerRadius: 9).fill(t.surface2))
                                .foregroundStyle(t.textPrimary)
                            TextField("筛选词（如 4k 科幻）", text: $newCollectionQuery)
                                .textFieldStyle(.plain)
                                .padding(9)
                                .background(RoundedRectangle(cornerRadius: 9).fill(t.surface2))
                                .foregroundStyle(t.textPrimary)
                            FilmlyButton("创建", variant: .accent) {
                                let name = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
                                let q = newCollectionQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !q.isEmpty else { return }
                                Task {
                                    await appState.buildSmartCollection(name: name.isEmpty ? q : name, query: q)
                                    newCollectionName = ""
                                    newCollectionQuery = ""
                                }
                            }
                        }
                        ForEach(appState.smartCollections) { collection in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(collection.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(t.textPrimary)
                                    Text(collection.description)
                                        .font(.system(size: 12))
                                        .foregroundStyle(t.textSecondary)
                                }
                                Spacer()
                                FilmlyBadge("\(collection.mediaIds.count) 部", tone: .gold)
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                        }
                    }
                }
            }
            .padding(18)
            .padding(.bottom, 108)
        }
        .background(t.canvas.ignoresSafeArea())
        .navigationTitle("AI 智能中心")
    }
}
