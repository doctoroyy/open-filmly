import OpenFilmlyCore
import SwiftUI

// MARK: - Filmly Agent 统一对话工作台

/// Filmly Agent 统一对话工作台，逐个 widget 移植自 Flutter `MediaAgentPage`
///（`lib/features/intelligence/media_agent_page.dart`）。
///
/// 收敛找片、体检、观看记忆、智能合集与媒体库整理计划为单一流式会话界面：
/// - 顶栏提供轻量 Provider / 模型快捷切换入口；
/// - 完整渲染流式与最终 Markdown 回复；
/// - 精准区分错误状态并提供直达操作按钮（去配置、重试、切换模型、解锁 Pro）；
/// - 宽屏（≥820）显示会话侧栏，（≥1120）内联计划详情抽屉；手机走底部弹层。
public struct AgentWorkbenchView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    private static let railWidth: CGFloat = 244
    private static let detailDrawerWidth: CGFloat = 310
    private static let maxContentWidth: CGFloat = 760
    private static let bottomAnchorId = "agent_thread_bottom"

    private struct StarterSuggestion {
        let label: String
        let prompt: String

        init(_ label: String, prompt: String? = nil) {
            self.label = label
            self.prompt = prompt ?? label
        }
    }

    private var starterSuggestions: [StarterSuggestion] {
        let resumeTitle = appState.libraryContinueWatching.first?.media.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return [
            StarterSuggestion("体检我的影视库健康度"),
            StarterSuggestion(resumeTitle.isEmpty ? "推荐几部高分未看的科幻片" : "继续播放《\(resumeTitle)》"),
            StarterSuggestion("查看已接入片源"),
            StarterSuggestion("预览文件名整理方案", prompt: "/rename"),
        ]
    }

    /// 针对当前最后一条助手回复，推导下一步可点的上下文追问建议。
    private func followUpSuggestions(for message: AgentConversationMessage, hasPlan: Bool) -> [String] {
        guard message.role == .assistant, message.status == .completed else { return [] }
        if hasPlan {
            return session.hasApiKey ? ["说明这批修改的影响"] : []
        }
        guard let first = message.items.first, let id = first.mediaId, !id.isEmpty else {
            return ["查看已接入片源", "查看我的观看记忆与口味"]
        }
        let saved = appState.media(byId: id)?.isFavorite ?? (first.metadata["isFavorite"] == "true")
        var choices = ["播放第一部", saved ? "取消收藏第一部" : "收藏第一部"]
        if message.items.count > 1, let secondId = message.items[1].mediaId, !secondId.isEmpty {
            choices.append("播放第二部")
        }
        return choices
    }

    /// 仅供没有经过壳层 `openAgent(prompt:)` 的入口使用（如 `IntelligenceHubView`）。
    private let initialPrompt: String?

    @State private var inputText = ""
    @State private var expandedResultLists: Set<String> = []
    @State private var resultActionLoading: Set<String> = []
    @State private var resultActionErrors: [String: String] = [:]
    @State private var detailPlanId: String?
    @State private var sheetPlanId: String?
    @State private var dismissedErrorKey: String?
    @State private var showHistorySheet = false
    @State private var showProviderDialog = false
    @State private var showProviderSheet = false
    @State private var renameTarget: AgentConversation?
    @State private var renameText = ""
    @State private var deleteTarget: AgentConversation?
    @State private var editingMessageTarget: AgentConversationMessage?
    @State private var editingMessageText = ""
    @State private var didSendInitialPrompt = false
    @State private var layoutWidth: CGFloat = 0
    @State private var pendingConsentPrompt: (text: String, initial: Bool)?

    public init() {
        self.initialPrompt = nil
    }

    init(initialPrompt: String?) {
        self.initialPrompt = initialPrompt
    }

    private var session: AgentSessionController { appState.agentSession }
    private var isMobile: Bool { FilmlyMetrics.isMobilePlatform }

    /// 手机端即使横屏也不弹出桌面侧边栏，避免挤压聊天视口。
    private var isPhone: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone
        #else
        return false
        #endif
    }

    private var currentErrorSignature: String? {
        guard let message = session.errorMessage else { return nil }
        return "\(session.errorKind?.rawValue ?? "")|\(message)"
    }

    private var showErrorCard: Bool {
        guard let message = session.errorMessage,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return dismissedErrorKey != currentErrorSignature
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let railVisible = !isPhone && width >= 820
            let detailRun = detailPlanId.flatMap { session.planRuns[$0] }
            let detailInline = !isPhone && width >= 1120 && detailRun != nil
            // 对应 Flutter `MediaQuery.size.height < 480`（整窗高度，不随键盘弹起收缩；键盘计入底部安全区）
            let fullHeight = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
            let compactHeight = fullHeight < 480

            HStack(spacing: 0) {
                if railVisible {
                    conversationRail(inSheet: false)
                        .frame(width: Self.railWidth)
                    Rectangle().fill(t.divider).frame(width: 0.5)
                }

                VStack(spacing: 0) {
                    topBar(railVisible: railVisible, contentWidth: width)
                    Rectangle().fill(t.divider).frame(height: 0.5)
                    conversationCanvas(compactHeight: compactHeight)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if showErrorCard, let signature = currentErrorSignature {
                        errorCard(signature: signature, contentWidth: width)
                    }
                    AgentComposer(
                        text: $inputText,
                        isRunning: session.isRunning,
                        hasApiKey: session.hasApiKey,
                        compactHeight: compactHeight,
                        queuedPrompts: session.queuedPrompts,
                        onSend: sendPrompt,
                        onStop: { session.stopGeneration() },
                        onTapModeBadge: openAiSettings,
                        onClearSession: startNewConversation,
                        onRemoveQueued: { idx in session.removeQueuedPrompt(at: idx) }
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if detailInline, let detailRun {
                    Rectangle().fill(t.divider).frame(width: 0.5)
                    planDetailPanel(detailRun) { detailPlanId = nil }
                        .frame(width: Self.detailDrawerWidth)
                }
            }
            .onChange(of: width, initial: true) { _, value in
                layoutWidth = value
            }
            .onChange(of: width >= 1120) { _, wide in
                // 窗口收窄到抽屉放不下时，改用底部面板继续展示同一份计划详情
                if !wide, let current = detailPlanId {
                    detailPlanId = nil
                    sheetPlanId = current
                }
            }
            .background {
                // Esc：关闭最上层面板或停止生成（输入框未聚焦时同样生效）
                Button("") { handleEscape() }
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .disabled(!session.isRunning && !hasBlockingOverlay)
            }
            .overlay { dialogOverlays(contentWidth: width) }
            .overlay {
                if let consentPrompt = pendingConsentPrompt {
                    AiPrivacyConsentModal(
                        access: appState.contentAccess,
                        onDecline: { pendingConsentPrompt = nil },
                        onAccept: {
                            pendingConsentPrompt = nil
                            let controller = session
                            dismissedErrorKey = nil
                            Task {
                                if consentPrompt.initial {
                                    await controller.loadInitialPrompt(consentPrompt.text)
                                } else {
                                    await controller.enqueueOrSend(consentPrompt.text)
                                }
                            }
                        }
                    )
                }
            }
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        #if os(iOS)
        .modifier(AgentMobileSheets(
            showHistory: $showHistorySheet,
            showProvider: $showProviderSheet,
            planSheetId: $sheetPlanId,
            history: { conversationRail(inSheet: true) },
            provider: {
                AgentProviderSwitcherPanel(
                    isSheet: true,
                    onClose: { showProviderSheet = false },
                    onOpenSettings: {
                        showProviderSheet = false
                        openAiSettings()
                    }
                )
            },
            planDetail: { planId in
                if let run = session.planRuns[planId] {
                    planDetailPanel(run) { sheetPlanId = nil }
                }
            }
        ))
        #endif
        .task(id: appState.shellAgentEpoch) {
            await bootstrap()
        }
    }

    private var hasBlockingOverlay: Bool {
        showProviderDialog || renameTarget != nil || deleteTarget != nil || editingMessageTarget != nil
            || showHistorySheet || showProviderSheet || sheetPlanId != nil
    }

    /// Esc：优先关闭最上层的对话框 / 面板，其次停止生成。
    private func handleEscape() {
        if editingMessageTarget != nil {
            editingMessageTarget = nil
        } else if renameTarget != nil {
            renameTarget = nil
        } else if deleteTarget != nil {
            deleteTarget = nil
        } else if showProviderDialog {
            showProviderDialog = false
        } else if showProviderSheet {
            showProviderSheet = false
        } else if sheetPlanId != nil {
            sheetPlanId = nil
        } else if showHistorySheet {
            showHistorySheet = false
        } else if session.isRunning {
            session.stopGeneration()
        }
    }

    // MARK: 启动与路由参数

    /// 对应 Flutter `_bootstrapRouteArgs`：带初始提示词进入时，开启新会话并立即发送。
    private func bootstrap() async {
        await session.loadConversationsIfNeeded()
        var prompt = appState.pendingAgentPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !prompt.isEmpty {
            appState.pendingAgentPrompt = nil
        } else if !didSendInitialPrompt, let initialPrompt {
            prompt = initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        didSendInitialPrompt = true
        guard !prompt.isEmpty else { return }
        detailPlanId = nil
        dismissedErrorKey = nil
        let controller = session
        if appState.contentAccess.needsConsent {
            pendingConsentPrompt = (prompt, true)
            return
        }
        // 不绑定页面生命周期：离开页面后本轮对话继续在后台完成
        Task { await controller.loadInitialPrompt(prompt) }
    }

    // MARK: 行为

    private func sendPrompt(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let command = AgentSlashCommands.parse(trimmed)?.type
        if appState.contentAccess.needsConsent, command != .clear, command != .learning {
            pendingConsentPrompt = (trimmed, false)
            return
        }
        dismissedErrorKey = nil
        let controller = session
        Task { await controller.enqueueOrSend(trimmed) }
    }

    private func startNewConversation() {
        detailPlanId = nil
        sheetPlanId = nil
        dismissedErrorKey = nil
        let controller = session
        Task { await controller.newSession() }
    }

    private func selectConversation(_ id: String) {
        detailPlanId = nil
        sheetPlanId = nil
        dismissedErrorKey = nil
        let controller = session
        Task { await controller.selectSession(id) }
    }

    private func openAiSettings() {
        appState.shellPush(.aiSettings)
    }

    /// 桌面端用居中对话框，移动端（含 iPad）用底部弹层。
    private func openProviderSwitcher() {
        if isMobile {
            showProviderSheet = true
        } else {
            showProviderDialog = true
        }
    }

    /// 与内联抽屉使用同一宽度口径（内容区宽度），避免「窗口够宽但内容区不够宽」时详情无处显示。
    private func openPlanDetail(_ run: AgentPlanRun) {
        if !isPhone && layoutWidth >= 1120 {
            detailPlanId = run.id
        } else {
            sheetPlanId = run.id
        }
    }

    private func retryLastMessage(dismissing signature: String) {
        dismissedErrorKey = signature
        let controller = session
        Task { await controller.retryLastMessage() }
    }

    private func activateResultItem(messageId: String, item: AgentResultItem, index: Int) {
        let key = "\(messageId):\(index)"
        guard !resultActionLoading.contains(key) else { return }
        resultActionLoading.insert(key)
        resultActionErrors[key] = nil

        Task {
            defer { resultActionLoading.remove(key) }
            guard let mediaId = item.mediaId, !mediaId.isEmpty,
                  (try? await appState.mediaRepo?.findById(mediaId)) != nil else {
                resultActionErrors[key] = Self.friendlyError("媒体条目已不存在，可能已被移出媒体库")
                return
            }
            if item.isPlayable {
                await session.openPlayback(from: item)
            } else {
                appState.shellPush(.mediaDetail(mediaId))
            }
        }
    }

    private static func friendlyError(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count <= 48 ? trimmed : String(trimmed.prefix(45)) + "…"
    }

    private func toggleExpanded(_ id: String) {
        if expandedResultLists.contains(id) {
            expandedResultLists.remove(id)
        } else {
            expandedResultLists.insert(id)
        }
    }

    // MARK: 顶栏

    private func topBar(railVisible: Bool, contentWidth: CGFloat) -> some View {
        let title = session.activeConversation?.title ?? "Filmly Agent"
        let chipLabel = session.hasApiKey ? session.modeLabel : "本地模式"
        let iconExtent: CGFloat = isMobile ? 48 : 36

        return HStack(spacing: 0) {
            if !railVisible {
                #if !os(macOS)
                if appState.shellCanPop {
                    Button {
                        appState.shellGoBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(t.textPrimary)
                            .frame(width: iconExtent, height: iconExtent)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("返回")
                    .accessibilityLabel("返回")
                    .accessibilityIdentifier("agent_back_button")
                }
                #endif
                Button {
                    showHistorySheet = true
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(t.textPrimary)
                        .frame(width: iconExtent, height: iconExtent)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("会话历史")
                .accessibilityLabel("会话历史")
                .accessibilityIdentifier("agent_open_history")
            }

            Text(title)
                .font(.system(size: 16, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(t.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("agent_thread_title")

            Button {
                openProviderSwitcher()
            } label: {
                HStack(spacing: 0) {
                    Circle()
                        .fill(session.hasApiKey ? t.success : t.textMuted)
                        .frame(width: 6, height: 6)
                    Text(chipLabel)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(t.textPrimary)
                        .lineLimit(1)
                        .padding(.leading, 6)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(t.textMuted)
                        .frame(width: 16, height: 16)
                        .padding(.leading, 2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(t.surface1))
                .overlay(Capsule().strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: isMobile ? 148 : 220)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("agent_provider_chip")

            if !railVisible {
                Button(action: startNewConversation) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(t.textPrimary)
                        .frame(width: iconExtent, height: iconExtent)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("新对话")
                .accessibilityLabel("新对话")
                .accessibilityIdentifier("agent_new_conversation")
                .padding(.leading, 4)
            }
        }
        .padding(.horizontal, isMobile ? 10 : 20)
        .frame(height: isMobile ? 52 : 54)
        .background(t.canvas)
    }

    // MARK: 会话侧栏 / 历史弹层

    private func conversationRail(inSheet: Bool) -> some View {
        VStack(spacing: 0) {
            FilmlyButton(
                "新对话",
                systemImage: "plus",
                variant: .secondary,
                fullWidth: true,
                height: 40,
                radius: 10
            ) {
                if inSheet { showHistorySheet = false }
                startNewConversation()
            }
            .padding(EdgeInsets(top: 14, leading: 14, bottom: 10, trailing: 14))
            .accessibilityIdentifier(inSheet ? "agent_sheet_new_conversation" : "agent_new_conversation")

            Rectangle().fill(t.divider).frame(height: 0.5)

            if session.conversations.isEmpty {
                Text("暂无历史对话")
                    .font(.system(size: 12.5))
                    .foregroundStyle(t.textMuted)
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groupedHistory, id: \.title) { group in
                            Text(group.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(t.textMuted)
                                .padding(EdgeInsets(top: 10, leading: 10, bottom: 4, trailing: 10))
                            ForEach(group.conversations) { conversation in
                                AgentConversationRow(
                                    conversation: conversation,
                                    active: conversation.id == session.conversationId,
                                    onSelect: {
                                        if inSheet { showHistorySheet = false }
                                        selectConversation(conversation.id)
                                    },
                                    onRename: {
                                        if inSheet { showHistorySheet = false }
                                        renameText = conversation.title
                                        renameTarget = conversation
                                    },
                                    onDelete: {
                                        if inSheet { showHistorySheet = false }
                                        deleteTarget = conversation
                                    }
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }
                .accessibilityIdentifier("agent_conversation_history")
            }
        }
        .frame(maxHeight: .infinity)
        .background(t.surface1)
    }

    /// 按「今天 / 昨天 / 最近 7 天 / 更早」对已按更新时间倒序的会话分组。
    private var groupedHistory: [(title: String, conversations: [AgentConversation])] {
        var groups: [(title: String, conversations: [AgentConversation])] = []
        for conversation in session.conversations {
            let title = Self.dateGroup(conversation.updatedAt)
            if let last = groups.indices.last, groups[last].title == title {
                groups[last].conversations.append(conversation)
            } else if let existing = groups.firstIndex(where: { $0.title == title }) {
                groups[existing].conversations.append(conversation)
            } else {
                groups.append((title, [conversation]))
            }
        }
        return groups
    }

    private static func dateGroup(_ value: Date) -> String {
        let calendar = Calendar.current
        let now = Date()
        if calendar.isDate(now, inSameDayAs: value) { return "今天" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(yesterday, inSameDayAs: value) {
            return "昨天"
        }
        if now.timeIntervalSince(value) < 7 * 86_400 { return "最近 7 天" }
        return "更早"
    }

    // MARK: 对话画布

    @ViewBuilder
    private func conversationCanvas(compactHeight: Bool) -> some View {
        if session.messages.isEmpty && !session.hasLiveTurn {
            emptyState(compact: compactHeight)
        } else {
            let hPad = FilmlyMetrics.pageHorizontalPadding(isMobile: isMobile)
            let scrollToken = session.messages.count * 10 + session.liveToolTraces.count + (session.isRunning ? 1 : 0)

            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(session.messages.enumerated()), id: \.element.id) { index, message in
                            persistedMessageView(message, isLastMessage: index == session.messages.count - 1)
                        }
                        if session.hasLiveTurn {
                            liveTurnView
                        }
                        Color.clear.frame(height: 1).id(Self.bottomAnchorId)
                    }
                    .padding(EdgeInsets(top: 20, leading: hPad, bottom: 19, trailing: hPad))
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.immediately)
                .accessibilityIdentifier("agent_conversation_thread")
                .onChange(of: scrollToken) { _, _ in
                    withAnimation(.easeOut(duration: 0.18)) {
                        reader.scrollTo(Self.bottomAnchorId, anchor: .bottom)
                    }
                }
                .onAppear {
                    reader.scrollTo(Self.bottomAnchorId, anchor: .bottom)
                }
            }
        }
    }

    /// 极简空态：居中标题 + 轻盈副标题 + 建议胶囊。
    private func emptyState(compact: Bool) -> some View {
        let hPad = FilmlyMetrics.pageHorizontalPadding(isMobile: isMobile)
        return GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Text("Filmly Agent")
                        .font(.system(size: compact ? 22 : 28, weight: .heavy))
                        .tracking(-0.7)
                        .foregroundStyle(t.textPrimary)
                        .multilineTextAlignment(.center)
                    Text("用自然语言找片、体检媒体库或规划整理任务")
                        .font(.system(size: 14))
                        .foregroundStyle(t.textSecondary)
                        .lineSpacing(14 * 0.3)
                        .multilineTextAlignment(.center)
                        .frame(minHeight: 21)
                        .padding(.top, compact ? 4 : 8)
                    AgentWrapLayout(spacing: 8, alignment: .center) {
                        ForEach(Array(starterSuggestions.enumerated()), id: \.offset) { index, suggestion in
                            AgentSuggestionChip(label: suggestion.label, enabled: !session.isRunning) {
                                sendPrompt(suggestion.prompt)
                            }
                            // 首个胶囊沿用旧版体检快捷入口的标识，供既有 UI 测试定位
                            .accessibilityIdentifier(index == 0 ? "agent_slash_chip_audit" : "agent_suggestion_\(index)")
                        }
                    }
                    .padding(.top, compact ? 16 : 28)
                }
                .frame(maxWidth: 580)
                .padding(.horizontal, hPad)
                .padding(.vertical, compact ? 14 : 32)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.immediately)
            .accessibilityIdentifier("agent_conversation_empty")
        }
    }

    @ViewBuilder
    private func persistedMessageView(_ message: AgentConversationMessage, isLastMessage: Bool) -> some View {
        if message.role == .user {
            userBubble(message)
        } else {
            let content = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            // 当底部结构化错误卡已呈现同一条最新错误时，避免在列表末尾重复展示两条相同错误文本
            let isRedundantActiveError = isLastMessage
                && message.status == .error
                && session.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) == content
                && dismissedErrorKey == nil
            let run = message.runId.flatMap { session.planRuns[$0] }

            if !(isRedundantActiveError && message.toolTraces.isEmpty && message.items.isEmpty && message.runId == nil) {
                let savedReasoning = session.reasoningByMessageId[message.id] ?? ""
                VStack(alignment: .leading, spacing: 0) {
                    if !savedReasoning.isEmpty {
                        AgentReasoningCard(reasoningText: savedReasoning, isStreaming: false, identifier: message.id)
                            .padding(.bottom, 10)
                    }
                    if !message.toolTraces.isEmpty {
                        AgentToolTraceBar(
                            traces: message.toolTraces.map(AgentToolTraceViewModel.init(trace:)),
                            groupId: message.id
                        )
                        .padding(.bottom, 10)
                    }
                    if !content.isEmpty && !isRedundantActiveError {
                        AgentMarkdownView(data: content, textColor: message.role == .system ? t.danger : t.textPrimary)
                    }
                    if message.status == .cancelled {
                        Text("已停止生成")
                            .font(.system(size: 11.5))
                            .foregroundStyle(t.textMuted)
                            .padding(.top, 6)
                    }
                    if message.role == .assistant && !content.isEmpty && !isRedundantActiveError {
                        AgentAssistantActionBar(
                            content: content,
                            canRegenerate: !session.isRunning && isLastMessage,
                            onRegenerate: {
                                let controller = session
                                Task { await controller.regenerateLastReply() }
                            }
                        )
                        .padding(.top, 6)
                    }
                    if !message.items.isEmpty {
                        posterStrip(messageId: message.id, items: message.items)
                            .padding(.top, 12)
                    }
                    if let run {
                        planCard(run)
                            .padding(.top, 12)
                    }
                    if !session.isRunning, message.id == session.messages.last?.id {
                        let followUps = followUpSuggestions(for: message, hasPlan: run != nil)
                        if !followUps.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(Array(followUps.enumerated()), id: \.offset) { idx, prompt in
                                        AgentSuggestionChip(label: prompt, enabled: !session.isRunning) {
                                            sendPrompt(prompt)
                                        }
                                        .accessibilityIdentifier("agent_followup_\(idx)")
                                    }
                                }
                            }
                            .padding(.top, 10)
                        }
                    }
                }
                .frame(maxWidth: Self.maxContentWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 22)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("agent_message_\(message.id)")
            }
        }
    }

    private var liveTurnView: some View {
        let traces = session.liveToolTraces.map(AgentToolTraceViewModel.init(live:))
        var liveText = session.liveText
        while let last = liveText.last, last.isWhitespace { liveText.removeLast() }
        let liveRun = session.livePlan.flatMap { session.planRuns[$0.id] }

        return VStack(alignment: .leading, spacing: 0) {
            if !session.liveReasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AgentReasoningCard(
                    reasoningText: session.liveReasoningText,
                    isStreaming: session.isRunning && liveText.isEmpty,
                    identifier: "live"
                )
                .padding(.bottom, 10)
            }
            if !traces.isEmpty {
                AgentToolTraceBar(traces: traces, groupId: "live")
                    .padding(.bottom, 10)
            }
            if !liveText.isEmpty {
                AgentMarkdownView(data: liveText, isStreaming: true)
                if session.isRunning {
                    AgentStreamingPulseBar(onStop: { session.stopGeneration() })
                        .padding(.top, 8)
                }
            } else if session.isRunning {
                HStack(spacing: 8) {
                    FilmlyLoadingIndicator(radius: 7)
                    Text(session.liveThinkingText ?? "正在思考…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(t.textMuted)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("agent_thinking_indicator")
            }
            if !session.liveResultItems.isEmpty {
                posterStrip(messageId: "live", items: session.liveResultItems)
                    .padding(.top, 12)
            }
            if let liveRun {
                planCard(liveRun)
                    .padding(.top, 12)
            }
        }
        .frame(maxWidth: Self.maxContentWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 22)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent_live_turn")
    }

    private func userBubble(_ message: AgentConversationMessage) -> some View {
        Text(message.content)
            .font(.system(size: 14.5, weight: .medium))
            .foregroundStyle(t.onAccent)
            .lineSpacing(14.5 * 0.25)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(t.accent))
            .contextMenu {
                Button("复制") {
                    AgentAssistantActionBar.copyToPasteboard(message.content)
                }
                if !session.isRunning {
                    Button("编辑并重发") {
                        editingMessageText = message.content
                        editingMessageTarget = message
                    }
                }
            }
            .frame(maxWidth: 540, alignment: .trailing)
            .frame(maxWidth: Self.maxContentWidth, alignment: .trailing)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 18)
            .accessibilityIdentifier("agent_message_\(message.id)")
    }

    private func posterStrip(messageId: String, items: [AgentResultItem]) -> some View {
        AgentPosterStrip(
            messageId: messageId,
            items: items,
            expanded: expandedResultLists.contains(messageId),
            loadingKeys: resultActionLoading,
            errorMessages: resultActionErrors,
            onTapItem: { item, index in activateResultItem(messageId: messageId, item: item, index: index) },
            onToggleExpand: { toggleExpanded(messageId) },
            onPlayItem: { item in
                Task { await session.openPlayback(from: item) }
            }
        )
    }

    // MARK: 计划卡片与详情

    private func planCard(_ run: AgentPlanRun) -> some View {
        let controller = session
        return AgentPlanCard(
            run: run,
            isBusy: controller.busyPlanIds.contains(run.id),
            onApprove: { Task { await controller.approvePlan(run.plan) } },
            onExecute: { Task { await controller.approvePlan(run.plan) } },
            onCancel: { Task { await controller.cancelPlan(run.plan) } },
            onUndo: { Task { await controller.undoPlan(run) } },
            onOpenDetail: { openPlanDetail(run) }
        )
    }

    private func planDetailPanel(_ run: AgentPlanRun, onClose: @escaping () -> Void) -> some View {
        let controller = session
        return AgentPlanDetailPanel(
            run: run,
            isBusy: controller.busyPlanIds.contains(run.id),
            onClose: onClose,
            onApprove: { Task { await controller.approvePlan(run.plan) } },
            onExecute: { Task { await controller.approvePlan(run.plan) } },
            onCancel: { Task { await controller.cancelPlan(run.plan) } },
            onUndo: { Task { await controller.undoPlan(run) } },
            onTapMedia: { mediaId in
                sheetPlanId = nil
                appState.shellPush(.mediaDetail(mediaId))
            },
            onExcludeItem: { mediaId in
                Task { await controller.excludePlanItem(run, mediaId: mediaId) }
            }
        )
    }

    // MARK: 错误卡片

    private var effectiveErrorKind: AgentErrorKind {
        let kind = session.errorKind
        if (kind == nil || kind == .unknown) && session.isErrorMissingKey { return .notConfigured }
        return kind ?? .unknown
    }

    private func errorCard(signature: String, contentWidth: CGFloat) -> some View {
        let message = session.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let kind = effectiveErrorKind
        let hPad = FilmlyMetrics.pageHorizontalPadding(isMobile: isMobile)

        let title: String
        let icon: String
        switch kind {
        case .auth: (title, icon) = ("API Key 无效或无访问权限", "key.slash")
        case .rateLimit: (title, icon) = ("请求限流或配额已耗尽", "speedometer")
        case .network: (title, icon) = ("无法连接到模型服务", "wifi.slash")
        case .timeout: (title, icon) = ("连接模型服务超时", "clock")
        case .notConfigured: (title, icon) = ("尚未配置 AI 服务", "slider.horizontal.3")
        case .notEntitled: (title, icon) = ("需要解锁 Filmly AI Pro", "lock")
        case .badRequest: (title, icon) = ("模型请求参数有误", "exclamationmark.circle")
        case .server: (title, icon) = ("模型服务暂时异常", "icloud.slash")
        case .unknown: (title, icon) = ("对话未能完成", "exclamationmark.circle")
        }
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.danger)
                    .frame(width: 16, height: 16)
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(t.textPrimary)
                    .padding(.leading, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    dismissedErrorKey = signature
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(t.textMuted)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("关闭提示")
                .accessibilityLabel("关闭提示")
            }
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(t.danger)
                .lineSpacing(12.5 * 0.2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.top, 4)
                .accessibilityIdentifier("agent_error_text")
            AgentWrapLayout(spacing: 8, alignment: .leading) {
                errorActions(kind: kind, signature: signature, contentWidth: contentWidth)
            }
            .padding(.top, 10)
        }
        .padding(EdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            shape.fill(t.surface1)
                .shadow(color: t.cardShadowColor, radius: t.cardShadowRadius, x: 0, y: t.cardShadowY)
        )
        .overlay(shape.strokeBorder(t.danger.opacity(0.35), lineWidth: FilmlyThemeTokens.borderWidth))
        .frame(maxWidth: Self.maxContentWidth)
        .frame(maxWidth: .infinity)
        .padding(EdgeInsets(top: 0, leading: hPad, bottom: 6, trailing: hPad))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent_error_card")
    }

    @ViewBuilder
    private func errorActions(kind: AgentErrorKind, signature: String, contentWidth: CGFloat) -> some View {
        switch kind {
        case .auth:
            errorAction("前往 AI 设置", primary: true, id: "agent_error_action_settings", action: openAiSettings)
        case .rateLimit:
            errorAction("重试", primary: true, id: "agent_error_action_retry") {
                retryLastMessage(dismissing: signature)
            }
            errorAction("切换模型", primary: false, id: "agent_error_action_switch_model") {
                openProviderSwitcher()
            }
        case .network, .timeout, .server, .unknown:
            errorAction("重试", primary: true, id: "agent_error_action_retry") {
                retryLastMessage(dismissing: signature)
            }
        case .badRequest:
            errorAction("重试", primary: false, id: "agent_error_action_retry") {
                retryLastMessage(dismissing: signature)
            }
            errorAction("前往 AI 设置", primary: true, id: "agent_error_action_settings", action: openAiSettings)
        case .notConfigured:
            errorAction("配置 AI 服务", primary: true, id: "agent_error_action_settings", action: openAiSettings)
        case .notEntitled:
            errorAction("立即解锁 Pro", primary: true, id: "agent_error_action_unlock_pro") {
                appState.presentAiProPaywall {
                    dismissedErrorKey = signature
                }
            }
        }
    }

    private func errorAction(
        _ label: String,
        primary: Bool,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        FilmlyButton(
            label,
            variant: primary ? .primary : .secondary,
            height: 32,
            radius: 9,
            horizontalPadding: 12,
            action: action
        )
        .accessibilityIdentifier(id)
    }

    // MARK: 对话框（模型切换 / 重命名 / 删除确认）

    @ViewBuilder
    private func dialogOverlays(contentWidth: CGFloat) -> some View {
        #if os(macOS)
        if showHistorySheet {
            AgentBottomSheetOverlay(heightFraction: 0.76, onDismiss: { showHistorySheet = false }) {
                conversationRail(inSheet: true)
            }
        }
        if let planId = sheetPlanId, let run = session.planRuns[planId] {
            AgentBottomSheetOverlay(heightFraction: 0.8, onDismiss: { sheetPlanId = nil }) {
                planDetailPanel(run) { sheetPlanId = nil }
            }
        }
        #endif
        if showProviderDialog {
            AgentDialogScrim(opacity: 0.28, onDismiss: { showProviderDialog = false }) {
                AgentProviderSwitcherPanel(
                    isSheet: false,
                    onClose: { showProviderDialog = false },
                    onOpenSettings: {
                        showProviderDialog = false
                        openAiSettings()
                    }
                )
                .frame(maxWidth: 440)
                .frame(maxHeight: 560)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .padding(.vertical, 28)
            }
        }
        if let target = editingMessageTarget {
            AgentDialogScrim(opacity: 0.54, onDismiss: { editingMessageTarget = nil }) {
                AgentAlertCard(title: "编辑并重发") {
                    FilmlyTextField(
                        text: $editingMessageText,
                        placeholder: "修改后将从此处重新生成后续对话",
                        fieldIdentifier: "agent_edit_message_field",
                        onSubmit: { commitEditMessage(target) }
                    )
                } actions: {
                    FilmlyButton("取消", variant: .ghost, height: 36, horizontalPadding: 14) {
                        editingMessageTarget = nil
                    }
                    FilmlyButton("重新发送", variant: .primary, height: 36, horizontalPadding: 16) {
                        commitEditMessage(target)
                    }
                }
            }
        }
        if let target = renameTarget {
            AgentDialogScrim(opacity: 0.54, onDismiss: { renameTarget = nil }) {
                AgentAlertCard(title: "重命名对话") {
                    FilmlyTextField(
                        text: $renameText,
                        placeholder: "输入对话标题",
                        fieldIdentifier: "agent_rename_field",
                        onSubmit: { commitRename(target) }
                    )
                } actions: {
                    FilmlyButton("取消", variant: .ghost, height: 36, horizontalPadding: 14) {
                        renameTarget = nil
                    }
                    FilmlyButton("保存", variant: .primary, height: 36, horizontalPadding: 16) {
                        commitRename(target)
                    }
                }
            }
        }
        if let target = deleteTarget {
            AgentDialogScrim(opacity: 0.54, onDismiss: { deleteTarget = nil }) {
                AgentAlertCard(title: "删除此对话？") {
                    Text("将删除“\(target.title)”的本地记录，不影响媒体库与已执行计划。")
                        .font(.system(size: 13.5))
                        .foregroundStyle(t.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } actions: {
                    FilmlyButton("取消", variant: .ghost, height: 36, horizontalPadding: 14) {
                        deleteTarget = nil
                    }
                    FilmlyButton("删除", variant: .danger, height: 36, horizontalPadding: 16) {
                        deleteTarget = nil
                        detailPlanId = nil
                        sheetPlanId = nil
                        let controller = session
                        Task { await controller.deleteSession(target.id) }
                    }
                }
            }
        }
    }

    private func commitEditMessage(_ target: AgentConversationMessage) {
        let updated = editingMessageText.trimmingCharacters(in: .whitespacesAndNewlines)
        editingMessageTarget = nil
        guard !updated.isEmpty else { return }
        dismissedErrorKey = nil
        let controller = session
        Task { await controller.editAndResend(messageId: target.id, newPrompt: updated) }
    }

    private func commitRename(_ target: AgentConversation) {
        let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renameTarget = nil
        guard !title.isEmpty else { return }
        let controller = session
        Task { await controller.renameSession(target.id, title: title) }
    }
}

// MARK: - 子组件

private struct AgentSheetHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 历史会话行：点击切换，右侧「更多」菜单与右键菜单提供重命名 / 删除。
private struct AgentConversationRow: View {
    @Environment(\.filmlyTokens) private var t

    let conversation: AgentConversation
    let active: Bool
    let onSelect: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var hovered = false

    private var menuExtent: CGFloat { FilmlyMetrics.isMobilePlatform ? 48 : 32 }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onSelect) {
                Text(conversation.title)
                    .font(.system(size: 13, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? t.accent : t.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: menuExtent, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button("重命名", action: onRename)
                Button("删除", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.textMuted)
                    .frame(width: menuExtent, height: menuExtent)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("会话操作")
            .accessibilityLabel("会话操作")
        }
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 4))
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(active ? t.accentSoft : (hovered ? t.surface2 : Color.clear))
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovered = $0 }
        .contextMenu {
            Button("重命名", action: onRename)
            Button("删除", role: .destructive, action: onDelete)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent_conversation_\(conversation.id)")
    }
}

/// 空态建议胶囊（对应 Flutter `_SuggestionChip` → `FilmlyChip` padding 14×10）。
private struct AgentSuggestionChip: View {
    @Environment(\.filmlyTokens) private var t

    let label: String
    let enabled: Bool
    let onTap: () -> Void

    var body: some View {
        Button {
            FilmlyHaptics.lightImpact()
            onTap()
        } label: {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .kerning(-0.1)
                .foregroundStyle(t.textPrimary)
                .lineLimit(1)
                .frame(minHeight: 20)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    Capsule()
                        .fill(t.surface1)
                        .shadow(color: t.cardShadowColor, radius: t.cardShadowRadius, x: 0, y: t.cardShadowY)
                )
                .overlay(Capsule().strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
                .contentShape(Capsule())
        }
        .buttonStyle(FilmlyTapScaleButtonStyle(pressedScale: 0.95))
        .disabled(!enabled)
    }
}

#if os(iOS)
/// 移动端的三个底部弹层（会话历史 / 模型切换 / 计划详情），对应 Flutter `showModalBottomSheet`。
private struct AgentMobileSheets<History: View, Provider: View, PlanDetail: View>: ViewModifier {
    @Binding var showHistory: Bool
    @Binding var showProvider: Bool
    @Binding var planSheetId: String?
    @ViewBuilder let history: () -> History
    @ViewBuilder let provider: () -> Provider
    @ViewBuilder let planDetail: (String) -> PlanDetail

    @State private var providerHeight: CGFloat = 420

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showHistory) {
                history()
                    .presentationDetents([.fraction(0.76)])
                    .modifier(AgentSheetChrome(radius: 20))
            }
            .sheet(isPresented: $showProvider) {
                provider()
                    .fixedSize(horizontal: false, vertical: true)
                    .background(
                        GeometryReader { inner in
                            Color.clear.preference(key: AgentSheetHeightKey.self, value: inner.size.height)
                        }
                    )
                    .onPreferenceChange(AgentSheetHeightKey.self) { height in
                        if height > 0 { providerHeight = height }
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .presentationDetents([.height(providerHeight), .fraction(0.72)])
                    .modifier(AgentSheetChrome(radius: 22))
            }
            .sheet(
                isPresented: Binding(
                    get: { planSheetId != nil },
                    set: { if !$0 { planSheetId = nil } }
                )
            ) {
                Group {
                    if let planId = planSheetId {
                        planDetail(planId)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .presentationDetents([.fraction(0.8)])
                .modifier(AgentSheetChrome(radius: 20))
            }
    }
}

/// 弹层外观：surface1 底色、顶部圆角，并把主题 Token 与全局状态透传进弹层。
private struct AgentSheetChrome: ViewModifier {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let radius: CGFloat

    func body(content: Content) -> some View {
        content
            .presentationCornerRadius(radius)
            .presentationBackground(t.surface1)
            .presentationDragIndicator(.hidden)
            .environment(\.filmlyTokens, t)
            .environment(appState)
    }
}
#else
/// 桌面端的页面内底部面板（对应 Flutter `showModalBottomSheet` 在桌面上的呈现：
/// 半透明遮罩 + 底部居中、最大宽度 640、顶部圆角 20 的面板）。
private struct AgentBottomSheetOverlay<Content: View>: View {
    let heightFraction: CGFloat
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var shown = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                Color.black.opacity(shown ? 0.54 : 0)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onDismiss)
                content()
                    .frame(maxWidth: 640)
                    .frame(height: proxy.size.height * heightFraction)
                    .clipShape(
                        UnevenRoundedRectangle(
                            topLeadingRadius: 20,
                            topTrailingRadius: 20,
                            style: .continuous
                        )
                    )
                    .offset(y: shown ? 0 : proxy.size.height * heightFraction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.22)) { shown = true }
        }
    }
}
#endif

/// 居中对话框的半透明遮罩：点击空白处关闭。
private struct AgentDialogScrim<Content: View>: View {
    let opacity: Double
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Color.black.opacity(opacity)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
            content()
        }
        .transition(.opacity)
    }
}

/// 语义化确认对话框卡片（对应 Flutter 自定义样式的 `AlertDialog`）。
private struct AgentAlertCard<Body: View, Actions: View>: View {
    @Environment(\.filmlyTokens) private var t

    let title: String
    @ViewBuilder let content: () -> Body
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(t.textPrimary)
                .padding(.bottom, 16)
            content()
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                actions()
            }
            .padding(.top, 24)
        }
        .padding(24)
        .frame(maxWidth: 420)
        .background(
            shape.fill(t.surface1)
                .shadow(color: t.floatingShadowColor, radius: t.floatingShadowRadius, x: 0, y: t.floatingShadowY)
        )
        .overlay(shape.strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
        .padding(.horizontal, 40)
    }
}

// MARK: - 智能中心兼容入口

/// Flutter 中 `/intelligence`、`/memory`、`/collections` 等旧页面已全部重定向到 Agent 并附带预置指令，
/// 独立的「智能中心 / 观看记忆」页面没有任何可达入口。这里保留类型供壳层引用，
/// 行为与 `/intelligence` 重定向一致：进入 Agent 并自动执行 `/audit` 媒体库体检。
public struct IntelligenceHubView: View {
    public init() {}

    public var body: some View {
        // 与 `/agent` 路由一致：未解锁 AI Pro 时展示整页买断门控视图。
        AiProRouteGuard {
            AgentWorkbenchView(initialPrompt: "/audit")
        }
    }
}
