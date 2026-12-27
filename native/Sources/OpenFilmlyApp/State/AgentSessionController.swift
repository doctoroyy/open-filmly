import Foundation
import OpenFilmlyCore
import SwiftUI

/// 流式进行中的一次工具调用（落库前的临时态）。
struct AgentLiveToolTrace: Identifiable, Equatable {
    var trace: AgentToolTrace
    var displayName: String
    var isRunning: Bool

    var id: String { trace.id }
}

/// Filmly Agent 会话与流式运行控制器，逐条移植自 Flutter `AgentSessionNotifier`
///（`lib/services/intelligence/agent_session_controller.dart`）。
///
/// 应用级单例（挂在 `AppState` 上）：离开再回到 Agent 页时保留当前会话与流式状态。
@MainActor
@Observable
final class AgentSessionController {
    // MARK: 状态快照（对应 Flutter `AgentSessionState`）

    private(set) var conversationId: String?
    private(set) var conversations: [AgentConversation] = []
    private(set) var messages: [AgentConversationMessage] = []
    private(set) var isRunning = false
    private(set) var liveToolTraces: [AgentLiveToolTrace] = []
    private(set) var liveText = ""
    private(set) var liveReasoningText = ""
    private(set) var livePlan: AgentPlan?
    private(set) var liveResultItems: [AgentResultItem] = []
    private(set) var errorMessage: String?
    private(set) var errorKind: AgentErrorKind?
    private(set) var isErrorMissingKey = false
    private(set) var liveThinkingText: String?
    /// 运行中追加的待发消息队列（借鉴 OpenMinis PromptQueue，当前轮次完成后自动接续发送）。
    private(set) var queuedPrompts: [String] = []
    /// 对应已落库助手消息的思考过程文本（按 messageId 索引，轻量内存缓存）。
    private(set) var reasoningByMessageId: [String: String] = [:]
    /// 当前会话关联的审批计划最新执行态（按 `planId` 索引）。
    private(set) var planRuns: [String: AgentPlanRun] = [:]
    /// 正在审批/取消中的计划 ID 集合，用于按钮防连点。
    private(set) var busyPlanIds: Set<String> = []

    @ObservationIgnored private unowned let appState: AppState
    @ObservationIgnored private var cancelToken: AgentCancellationToken?
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    @ObservationIgnored private var lastUserPrompt: String?
    @ObservationIgnored private var lastInitialPrompt: String?
    @ObservationIgnored private var planRunRepository: AgentPlanRunRepository?
    @ObservationIgnored private var didLoadConversations = false
    @ObservationIgnored private var isStartingTurn = false
    @ObservationIgnored private var idCounter = 0
    @ObservationIgnored private var titledConversationIds: Set<String> = []
    @ObservationIgnored private var pendingTextDelta = ""
    @ObservationIgnored private var pendingReasoningDelta = ""
    @ObservationIgnored private var deltaFlushTask: Task<Void, Never>?
    @ObservationIgnored private var lastDeltaFlushAt: TimeInterval = 0
    private static let streamFlushIntervalSeconds: TimeInterval = 0.05

    init(appState: AppState) {
        self.appState = appState
    }

    // MARK: 模型接入态（对应 Flutter `aiAccessProvider` / `_agentSessionDependenciesProvider`）

    /// 已解锁 AI Pro 且当前激活服务商配置完整时的在线客户端；否则为 nil（本地模式）。
    private var activeLlmClient: LlmClient? {
        appState.contentAccess.client
    }

    var hasApiKey: Bool { activeLlmClient != nil }

    var modeLabel: String {
        guard let client = activeLlmClient else { return "本地模式" }
        if let preset = LlmProviderPresets.findById(client.providerId), !preset.displayName.isEmpty {
            return "\(preset.displayName) · \(client.modelName)"
        }
        return client.modelName
    }

    var activeConversation: AgentConversation? {
        guard let conversationId else { return nil }
        return conversations.first { $0.id == conversationId }
    }

    var hasLiveTurn: Bool {
        isRunning
            || !liveToolTraces.isEmpty
            || !liveText.isEmpty
            || !liveReasoningText.isEmpty
            || !liveResultItems.isEmpty
            || livePlan != nil
    }

    // MARK: 运行环境

    private struct Environment {
        let conversations: AgentConversationStore
        let runs: AgentPlanRunRepository
        let appDatabase: AppDatabase
        let intelligenceStore: IntelligenceStore
        let progressRepository: PlaybackProgressRepository
    }

    private func environment() -> Environment? {
        guard let appDatabase = appState.appDatabase,
              let intelligenceStore = appState.intelligenceStore,
              let progressRepository = appState.progressRepo else {
            return nil
        }
        let runs: AgentPlanRunRepository
        if let existing = planRunRepository {
            runs = existing
        } else {
            runs = AgentPlanRunRepository(database: intelligenceStore.database)
            planRunRepository = runs
            // 应用上次异常退出时卡在 running 的计划恢复为可重新执行
            Task { try? await runs.recoverInterrupted() }
        }
        return Environment(
            conversations: AgentConversationStore(store: intelligenceStore),
            runs: runs,
            appDatabase: appDatabase,
            intelligenceStore: intelligenceStore,
            progressRepository: progressRepository
        )
    }

    /// 按当前配置构建计划服务（TMDB Key 变化后下一次调用即生效）。
    private func makePlanService(_ env: Environment) -> AgentPlanService {
        let config = appState.config
        let endpoint = appState.effectiveTmdbEndpoint
        let tmdbKey = endpoint.apiKey
        let tmdb = TmdbMetadataService(
            baseUri: endpoint.baseUri,
            imageBaseUrl: config.tmdbImageBaseUrl
        )
        let appDatabase = env.appDatabase
        var finder: AgentMetadataCandidateFinder?
        var matcher: AgentMetadataMatcher?
        if !tmdbKey.isEmpty {
            finder = { media, query in
                let results = await tmdb.searchAll(query: query, apiKey: tmdbKey)
                return AgentMetadataMatchCandidate.select(for: media, query: query, from: results)
            }
            matcher = { mediaId, tmdbId, type in
                try await MediaDetailMetadataSync(appDatabase: appDatabase, tmdbService: tmdb)
                    .manualMatch(mediaId: mediaId, tmdbId: tmdbId, type: type, apiKey: tmdbKey)
            }
        }
        return AgentPlanService(
            mediaRepository: MediaRepository(appDatabase: appDatabase),
            progressRepository: env.progressRepository,
            runs: env.runs,
            intelligenceStore: env.intelligenceStore,
            metadataCandidateFinder: finder,
            metadataMatcher: matcher,
            subtitleTargetLanguage: config.aiTargetLanguage
        )
    }

    private func makeLoop(_ env: Environment) -> AgentLoop {
        let client = activeLlmClient
        let capturedConfig = appState.config
        let toolbox = AgentToolbox(
            appDatabase: env.appDatabase,
            progressRepository: env.progressRepository,
            intelligenceStore: env.intelligenceStore,
            planService: makePlanService(env),
            episodeRepository: appState.episodeRepo,
            configProvider: { capturedConfig }
        )
        return AgentLoop(
            toolbox: toolbox,
            llmClient: client,
            modeLabel: modeLabel,
            apiKeyForSanitize: capturedConfig.effectiveLlmSettings.activeCredential?.apiKey ?? "",
            isEntitled: appState.entitlementStore.isEntitled
        )
    }

    // MARK: 会话列表

    /// 首次进入页面时加载历史会话（失败不影响空态渲染）。
    func loadConversationsIfNeeded() async {
        guard !didLoadConversations, let env = environment() else { return }
        didLoadConversations = true
        if let list = try? await env.conversations.list() {
            conversations = list
        }
    }

    /// 处理来自入口（如「媒体库体检」→ `/audit`）的初始提示词：开启新会话并立即发送。
    func loadInitialPrompt(_ prompt: String) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        // 与 Flutter 一致：同一条入口指令连续进入时不重复开新会话，直接回到上次的结果。
        guard !trimmed.isEmpty, trimmed != lastInitialPrompt else { return }
        lastInitialPrompt = trimmed
        await newSession()
        await sendMessage(trimmed)
    }

    private func leaveConversation() {
        queuedPrompts.removeAll()
        lastUserPrompt = nil
        reasoningByMessageId.removeAll()
        stopGeneration()
    }

    /// 开启一段新对话（不删除历史会话）。
    func newSession() async {
        leaveConversation()
        let list = (try? await environment()?.conversations.list()) ?? conversations
        conversationId = nil
        conversations = list
        messages = []
        reasoningByMessageId = [:]
        resetLiveTurn()
        clearError()
        planRuns = [:]
    }

    /// 切换到指定历史会话并加载消息与关联的审批计划状态。
    func selectSession(_ id: String) async {
        leaveConversation()
        guard let env = environment() else { return }
        do {
            let loaded = try await env.conversations.listMessages(id)
            var runsMap: [String: AgentPlanRun] = [:]
            for message in loaded {
                guard let planId = message.runId, !planId.isEmpty else { continue }
                if let run = try await env.runs.getById(planId) {
                    runsMap[planId] = run
                }
            }
            let list = try await env.conversations.list()
            conversationId = id
            conversations = list
            messages = loaded
            reasoningByMessageId = [:]
            resetLiveTurn()
            clearError()
            planRuns = runsMap
        } catch {
            errorMessage = "加载对话失败：\(Self.describe(error))"
            errorKind = nil
        }
    }

    /// 重命名指定会话。
    func renameSession(_ id: String, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let env = environment() else { return }
        try? await env.conversations.rename(id, title: trimmed)
        if let list = try? await env.conversations.list() {
            conversations = list
        }
    }

    /// 删除指定会话；若删除的是当前会话则回到空态。
    func deleteSession(_ id: String) async {
        let isCurrent = conversationId == id
        if isCurrent { leaveConversation() }
        guard let env = environment() else { return }
        try? await env.conversations.deleteById(id)
        let list = (try? await env.conversations.list()) ?? conversations.filter { $0.id != id }
        conversations = list
        if isCurrent {
            conversationId = nil
            messages = []
            planRuns = [:]
            clearError()
        }
    }

    /// 一键重试最近一条用户消息（供错误卡片快速恢复）。
    func retryLastMessage() async {
        guard !isRunning else { return }
        let fromHistory = messages.last {
            $0.role == .user && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }?.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prompt = fromHistory ?? lastUserPrompt, !prompt.isEmpty else { return }
        await sendMessage(prompt)
    }

    // MARK: 发送与流式消费

    /// 发送消息：空闲时立即发送，运行中则加入待发队列（借鉴 OpenMinis PromptQueue）。
    func enqueueOrSend(_ text: String) async {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        if isRunning || isStartingTurn {
            if AgentSlashCommands.parse(prompt)?.type == .clear {
                await newSession()
                return
            }
            queuedPrompts.append(prompt)
            return
        }
        await sendMessage(prompt)
    }

    func removeQueuedPrompt(at index: Int) {
        guard queuedPrompts.indices.contains(index) else { return }
        queuedPrompts.remove(at: index)
    }

    func clearQueuedPrompts() {
        queuedPrompts.removeAll()
    }

    /// 一键重新生成最近一条助手回复（截断该助手回复并按最近用户问题重跑）。
    func regenerateLastReply() async {
        guard !isRunning, !isStartingTurn, let cid = conversationId, let env = environment() else { return }
        guard let lastUserIndex = messages.lastIndex(where: {
            $0.role == .user && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else {
            return
        }
        let targetUser = messages[lastUserIndex]
        do {
            try await env.conversations.truncateFrom(conversationId: cid, messageId: targetUser.id)
            messages = try await env.conversations.listMessages(cid)
            await sendMessage(targetUser.content)
        } catch {
            errorMessage = "重新生成失败：\(Self.describe(error))"
            errorKind = nil
        }
    }

    /// 从指定用户消息处截断并用修改后的文本重跑。
    func editAndResend(messageId: String, newPrompt: String) async {
        let trimmed = newPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRunning, !isStartingTurn,
              let cid = conversationId, let env = environment() else {
            return
        }
        do {
            try await env.conversations.truncateFrom(conversationId: cid, messageId: messageId)
            messages = try await env.conversations.listMessages(cid)
            await sendMessage(trimmed)
        } catch {
            errorMessage = "编辑重发失败：\(Self.describe(error))"
            errorKind = nil
        }
    }

    /// 发送一条自然语言或 `/` 斜杠命令消息并流式消费 `AgentEvent`。
    func sendMessage(_ text: String) async {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isRunning, !isStartingTurn else { return }

        // `/clear` 直接开启新会话
        if AgentSlashCommands.parse(prompt)?.type == .clear {
            await newSession()
            return
        }
        guard let env = environment() else {
            errorMessage = "Agent 尚未就绪，请稍后重试。"
            errorKind = nil
            return
        }

        await startTurn(prompt, env: env)
    }

    private func startTurn(_ prompt: String, env: Environment) async {
        let token = AgentCancellationToken()
        cancelToken = token
        isStartingTurn = true
        lastUserPrompt = prompt

        let activeConversationId: String
        let boundedHistory: [AgentModelContextMessage]
        let previousResults: [AgentResultItem]
        do {
            if let existing = conversationId {
                activeConversationId = existing
            } else {
                let created = try await env.conversations.create(
                    id: newId("conversation"),
                    title: Self.title(from: prompt)
                )
                activeConversationId = created.id
            }
            guard !token.isCancelled else { return }
            let userMessage = try await env.conversations.appendMessage(
                conversationId: activeConversationId,
                id: newId("message"),
                role: .user,
                content: prompt
            )
            let history = try await env.conversations.listMessages(activeConversationId)
            let prior = history.filter { $0.id != userMessage.id }
            boundedHistory = Self.boundedContext(prior)
            previousResults = Self.previousResults(prior.last)
            let list = try await env.conversations.list()

            guard !token.isCancelled else { return }
            conversationId = activeConversationId
            conversations = list
            messages = history
        } catch {
            guard !token.isCancelled else { return }
            cancelToken = nil
            isStartingTurn = false
            errorMessage = "保存对话失败：\(Self.describe(error))"
            errorKind = nil
            return
        }

        await streamReply(prompt, in: activeConversationId, history: boundedHistory,
                          previousResults: previousResults, env: env, token: token)
    }

    private func streamReply(
        _ prompt: String, in activeConversationId: String, history boundedHistory: [AgentModelContextMessage],
        previousResults: [AgentResultItem], env: Environment, token: AgentCancellationToken
    ) async {
        isRunning = true
        isStartingTurn = false
        resetLiveTurn()
        liveThinkingText = "正在准备…"
        clearError()

        let loop = makeLoop(env)
        let stream = loop.runTurn(prompt: prompt, history: boundedHistory, previousResults: previousResults, cancelToken: token)
        let task = Task { [weak self] in
            for await event in stream {
                guard let self, !token.isCancelled else { break }
                await self.handle(event, conversationId: activeConversationId, env: env, token: token)
            }
        }
        turnTask = task
        await task.value
        guard cancelToken === token, !token.isCancelled else { return }
        cancelToken = nil
        turnTask = nil
        isRunning = false
        liveThinkingText = nil
        await sendNextIfReady()
    }

    private func sendNextIfReady() async {
        guard errorMessage == nil, !queuedPrompts.isEmpty else { return }
        await sendMessage(queuedPrompts.removeFirst())
    }

    /// 中途停止当前正在生成的 Turn，并把已产生的部分内容落库为「已停止生成」。
    func stopGeneration() {
        isStartingTurn = false
        guard let token = cancelToken, !token.isCancelled else {
            if isRunning {
                isRunning = false
                liveThinkingText = nil
            }
            return
        }
        token.cancel()
        cancelToken = nil
        turnTask?.cancel()
        turnTask = nil

        flushPendingStreamingDeltas()
        let targetConversation = conversationId
        let partialText = liveText.trimmingCharacters(in: .whitespacesAndNewlines)
        let traces = liveToolTraces.map { live -> AgentToolTrace in
            var trace = live.trace
            if live.isRunning {
                trace.succeeded = false
                trace.outputSummary = "已中止"
            }
            return trace
        }
        let items = liveResultItems
        let planId = livePlan?.id

        isRunning = false
        resetLiveTurn()

        guard let targetConversation, !partialText.isEmpty || !traces.isEmpty,
              let env = environment() else {
            return
        }
        let messageId = newId("message")
        Task { [weak self] in
            // 若底层数据库已随容器销毁而关闭，则静默忽略部分落盘失败
            guard (try? await env.conversations.appendMessage(
                conversationId: targetConversation,
                id: messageId,
                role: .assistant,
                content: partialText.isEmpty ? "已停止生成。" : partialText,
                toolTraces: traces,
                resultItems: items,
                planId: planId,
                status: .cancelled
            )) != nil else { return }
            let loaded = try? await env.conversations.listMessages(targetConversation)
            let list = try? await env.conversations.list()
            guard let self else { return }
            if let list { self.conversations = list }
            if self.conversationId == targetConversation, let loaded {
                self.messages = loaded
            }
        }
    }

    private func handle(
        _ event: AgentEvent,
        conversationId: String,
        env: Environment,
        token: AgentCancellationToken
    ) async {
        switch event {
        case .thinking(let text):
            liveThinkingText = text ?? "思考中…"

        case .reasoningDelta(let delta):
            pendingReasoningDelta += delta
            if liveText.isEmpty && pendingTextDelta.isEmpty {
                liveThinkingText = "深度思考中…"
            }
            scheduleStreamingDeltaFlush()

        case .toolCallStart(let callId, let toolName, let displayName, let argumentsJson):
            flushPendingStreamingDeltas()
            liveToolTraces.append(
                AgentLiveToolTrace(
                    trace: AgentToolTrace(id: callId, toolName: toolName, argumentsJson: argumentsJson),
                    displayName: displayName,
                    isRunning: true
                )
            )
            liveThinkingText = "正在执行 \(displayName)…"

        case .toolCallResult(let callId, let toolName, let displayName, let success, let summary, let durationMs, let resultItems):
            flushPendingStreamingDeltas()
            if let index = liveToolTraces.firstIndex(where: { $0.id == callId }) {
                liveToolTraces[index].isRunning = false
                liveToolTraces[index].trace.succeeded = success
                liveToolTraces[index].trace.outputSummary = summary
                liveToolTraces[index].trace.durationMs = durationMs
            } else {
                liveToolTraces.append(
                    AgentLiveToolTrace(
                        trace: AgentToolTrace(
                            id: callId,
                            toolName: toolName,
                            outputSummary: summary,
                            durationMs: durationMs,
                            succeeded: success
                        ),
                        displayName: displayName,
                        isRunning: false
                    )
                )
            }
            liveResultItems = Self.mergeResultItems(liveResultItems, resultItems)
            if success {
                if toolName == "play_media", let item = resultItems.first, item.metadata["autoPlay"] == "true" {
                    await openPlayback(from: item, env: env)
                } else if toolName == "toggle_favorite" {
                    try? await appState.reloadAllData()
                }
            }

        case .planProposal(let plan):
            flushPendingStreamingDeltas()
            try? await env.runs.assignConversation(plan.id, conversationId: conversationId)
            let run = try? await env.runs.getById(plan.id)
            guard !token.isCancelled else { return }
            livePlan = plan
            if let run { planRuns[plan.id] = run }

        case .textDelta(let delta):
            pendingTextDelta += delta
            if liveThinkingText != nil {
                liveThinkingText = nil
            }
            scheduleStreamingDeltaFlush()

        case .turnComplete(let finalText, let toolTraces, let resultItems, let plan):
            flushPendingStreamingDeltas()
            let planId = plan?.id
            let capturedReasoning = liveReasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
            let assistantMessageId = newId("message")
            do {
                if let planId, !planId.isEmpty {
                    try await env.runs.assignConversation(planId, conversationId: conversationId)
                }
                try await env.conversations.appendMessage(
                    conversationId: conversationId,
                    id: assistantMessageId,
                    role: .assistant,
                    content: finalText,
                    toolTraces: toolTraces,
                    resultItems: resultItems,
                    planId: planId
                )
                let loaded = try await env.conversations.listMessages(conversationId)
                let list = try await env.conversations.list()
                var latestRun: AgentPlanRun?
                if let planId, !planId.isEmpty {
                    latestRun = try await env.runs.getById(planId)
                }
                guard !token.isCancelled else { return }
                if !capturedReasoning.isEmpty {
                    reasoningByMessageId[assistantMessageId] = capturedReasoning
                }
                conversations = list
                messages = loaded
                isRunning = false
                resetLiveTurn()
                clearError()
                if let planId, let latestRun { planRuns[planId] = latestRun }
                scheduleAutoTitleIfNeeded(conversationId: conversationId, messages: loaded, env: env)
            } catch {
                guard !token.isCancelled else { return }
                await finishWithError(
                    conversationId: conversationId,
                    message: "保存回复失败：\(Self.describe(error))",
                    isMissingKey: false,
                    kind: .unknown,
                    env: env, token: token
                )
            }

        case .error(let message, let isMissingKey, let kind):
            // 兼容仅设置了 isMissingKey 的调用方
            let effectiveKind: AgentErrorKind = (kind == .unknown && isMissingKey) ? .notConfigured : kind
            await finishWithError(
                conversationId: conversationId,
                message: message,
                isMissingKey: isMissingKey || effectiveKind == .notConfigured,
                kind: effectiveKind,
                env: env, token: token
            )
        }
    }

    private func finishWithError(
        conversationId: String,
        message: String,
        isMissingKey: Bool,
        kind: AgentErrorKind,
        env: Environment, token: AgentCancellationToken
    ) async {
        let traces = liveToolTraces.map(\.trace)
        _ = try? await env.conversations.appendMessage(
            conversationId: conversationId,
            id: newId("message"),
            role: .system,
            content: message,
            toolTraces: traces,
            status: .error
        )
        let loaded = try? await env.conversations.listMessages(conversationId)
        let list = try? await env.conversations.list()
        guard self.conversationId == conversationId, cancelToken === token else { return }
        if let loaded { messages = loaded }
        if let list { conversations = list }
        isRunning = false
        resetLiveTurn()
        errorMessage = message
        errorKind = kind
        isErrorMissingKey = isMissingKey
    }

    // MARK: 审批计划

    /// 批准并执行一个写操作审批计划，实时刷新计划状态。
    func approvePlan(_ plan: AgentPlan) async {
        guard !busyPlanIds.contains(plan.id), let env = environment() else { return }
        busyPlanIds.insert(plan.id)
        defer { busyPlanIds.remove(plan.id) }

        let service = makePlanService(env)
        do {
            guard var run = try await env.runs.getById(plan.id) else {
                errorMessage = "找不到对应的审批计划"
                errorKind = nil
                return
            }
            if run.status == .planned {
                run = try await service.confirm(plan.id)
                planRuns[plan.id] = run
            }
            if run.status == .confirmed {
                // 先把「执行中」反映到卡片上，长任务期间按钮区显示进度
                var running = run
                running.status = .running
                planRuns[plan.id] = running
                run = try await service.execute(plan.id)
            }
            planRuns[plan.id] = run
            errorMessage = nil
            if !run.operation.isReadOnly {
                // 写操作（合集 / 元数据 / 索引）落库后刷新全局媒体库快照
                try? await appState.reloadAllData()
            }
        } catch {
            if let refreshed = try? await env.runs.getById(plan.id) {
                planRuns[plan.id] = refreshed
            }
            errorMessage = "执行计划失败：\(Self.describe(error))"
            errorKind = nil
        }
    }

    /// 取消一个待审批的写操作计划，实时刷新计划状态。
    func cancelPlan(_ plan: AgentPlan) async {
        guard !busyPlanIds.contains(plan.id), let env = environment() else { return }
        busyPlanIds.insert(plan.id)
        defer { busyPlanIds.remove(plan.id) }
        do {
            planRuns[plan.id] = try await makePlanService(env).cancel(plan.id)
            errorMessage = nil
        } catch {
            errorMessage = "取消计划失败：\(Self.describe(error))"
            errorKind = nil
        }
    }

    /// 撤销一个已成功执行且可撤销的计划（目前仅智能合集）。
    func undoPlan(_ run: AgentPlanRun) async {
        guard !busyPlanIds.contains(run.id), let env = environment() else { return }
        busyPlanIds.insert(run.id)
        defer { busyPlanIds.remove(run.id) }
        do {
            planRuns[run.id] = try await makePlanService(env).undo(run.id)
            errorMessage = nil
            try? await appState.reloadAllData()
        } catch {
            errorMessage = "撤销失败：\(Self.describe(error))"
            errorKind = nil
        }
    }

    /// 确认前把某一预览行从计划中排除。
    func excludePlanItem(_ run: AgentPlanRun, mediaId: String) async {
        guard let env = environment() else { return }
        do {
            let updated = try await makePlanService(env).excludeFromPlan(run.id, mediaId: mediaId)
            planRuns[run.id] = updated
            if livePlan?.id == run.id { livePlan = updated.plan }
        } catch {
            errorMessage = "排除条目失败：\(Self.describe(error))"
            errorKind = nil
        }
    }

    // MARK: 直接播放执行

    /// 根据 `AgentResultItem` 直接拉起播放器（支持指定分集或续播断点）。
    func openPlayback(from item: AgentResultItem) async {
        guard let env = environment() else { return }
        await openPlayback(from: item, env: env)
    }

    private func openPlayback(from item: AgentResultItem, env: Environment) async {
        guard let mediaId = item.mediaId, !mediaId.isEmpty else { return }
        let repo = MediaRepository(appDatabase: env.appDatabase)
        var resolvedMedia = appState.media(byId: mediaId)
        if resolvedMedia == nil {
            resolvedMedia = try? await repo.findById(mediaId)
        }
        guard let media = resolvedMedia else { return }
        var targetEpisode: Episode?
        if let episodeId = item.metadata["episodeId"], !episodeId.isEmpty {
            guard let episodeRepo = appState.episodeRepo,
                  let episodes = try? await episodeRepo.fetchEpisodes(showId: media.id),
                  let episode = episodes.first(where: { $0.id == episodeId }) else {
                appState.statusBanner = "该分集已不在媒体库中，请重新搜索"
                return
            }
            targetEpisode = episode
        }
        appState.openPlayer(media: media, episode: targetEpisode, offsetMs: item.startMs)
    }

    // MARK: 自动会话标题生成（借鉴 OpenMinis TitleGeneration）

    private func scheduleAutoTitleIfNeeded(
        conversationId: String,
        messages: [AgentConversationMessage],
        env: Environment
    ) {
        guard !titledConversationIds.contains(conversationId),
              let client = activeLlmClient else {
            return
        }
        let userMsgs = messages.filter { $0.role == .user }
        let assistantMsgs = messages.filter { $0.role == .assistant && $0.status == .completed }
        guard userMsgs.count == 1, let firstUser = userMsgs.first, let firstReply = assistantMsgs.first else {
            return
        }
        titledConversationIds.insert(conversationId)

        let promptSummary = """
        用户：\(String(firstUser.content.prefix(160)))
        助手：\(String(firstReply.content.prefix(200)))
        """
        Task { [weak self] in
            let req = LlmRequest(
                messages: [
                    LlmMessage(
                        role: .system,
                        text: "请用不超过 12 个字的简体中文概括这段对话的主题，作为会话标题。只输出标题本身，不要加引号、句号或前缀。"
                    ),
                    LlmMessage(role: .user, text: promptSummary),
                ],
                temperature: 0.1,
                maxOutputTokens: 32,
                tools: []
            )
            guard let response = try? await client.complete(req) else { return }
            let cleaned = response.text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'‘’《》「」。.：:"))
            guard !cleaned.isEmpty, cleaned.count <= 24 else { return }
            try? await env.conversations.rename(conversationId, title: cleaned)
            if let list = try? await env.conversations.list() {
                self?.conversations = list
            }
        }
    }

    // MARK: 辅助

    private func scheduleStreamingDeltaFlush() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastDeltaFlushAt >= Self.streamFlushIntervalSeconds {
            flushPendingStreamingDeltas()
            return
        }
        guard deltaFlushTask == nil else { return }
        let remainingNs = UInt64(max(0.01, Self.streamFlushIntervalSeconds - (now - lastDeltaFlushAt)) * 1_000_000_000)
        deltaFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: remainingNs)
            guard let self, !Task.isCancelled else { return }
            self.flushPendingStreamingDeltas()
        }
    }

    private func flushPendingStreamingDeltas() {
        deltaFlushTask?.cancel()
        deltaFlushTask = nil
        lastDeltaFlushAt = ProcessInfo.processInfo.systemUptime
        if !pendingReasoningDelta.isEmpty {
            liveReasoningText += pendingReasoningDelta
            pendingReasoningDelta = ""
        }
        if !pendingTextDelta.isEmpty {
            liveText += pendingTextDelta
            pendingTextDelta = ""
        }
    }

    private func resetLiveTurn() {
        deltaFlushTask?.cancel()
        deltaFlushTask = nil
        pendingTextDelta = ""
        pendingReasoningDelta = ""
        lastDeltaFlushAt = 0
        liveToolTraces = []
        liveText = ""
        liveReasoningText = ""
        livePlan = nil
        liveResultItems = []
        liveThinkingText = nil
    }

    private func clearError() {
        errorMessage = nil
        errorKind = nil
        isErrorMissingKey = false
    }

    private func newId(_ prefix: String) -> String {
        idCounter += 1
        return "\(prefix)-\(Int64(Date().timeIntervalSince1970 * 1_000_000))-\(idCounter)"
    }

    private static func describe(_ error: Error) -> String {
        if let planError = error as? AgentPlanError { return planError.message }
        return LlmHttpSupport.sanitizeErrorText(error.localizedDescription)
    }

    /// 传给 AgentLoop 的可见历史文本（由 `AgentContextPolicy.compactHistory` 按 token 预算智能压缩）。
    private static func previousResults(_ message: AgentConversationMessage?) -> [AgentResultItem] {
        guard let message, message.role == .assistant, message.status == .completed else { return [] }
        return message.items
    }

    private static func boundedContext(_ messages: [AgentConversationMessage]) -> [AgentModelContextMessage] {
        let visible = messages.filter {
            $0.status == .completed
                && ($0.role == .user || $0.role == .assistant)
                && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return visible.suffix(32).map {
            AgentModelContextMessage(isModel: $0.role == .assistant, content: $0.content)
        }
    }

    private static func mergeResultItems(
        _ existing: [AgentResultItem],
        _ incoming: [AgentResultItem]
    ) -> [AgentResultItem] {
        guard !incoming.isEmpty else { return existing }
        var seen = Set(existing.map(\.dedupeKey))
        var merged = existing
        for item in incoming where seen.insert(item.dedupeKey).inserted {
            merged.append(item)
        }
        return merged
    }

    private static func title(from prompt: String) -> String {
        let normalized = prompt
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        if normalized.isEmpty { return "新对话" }
        return normalized.count <= 36 ? normalized : String(normalized.prefix(36))
    }
}

extension AppState {
    /// Filmly Agent 会话控制器（应用级单例，惰性创建）。
    var agentSession: AgentSessionController {
        if let existing = agentSessionStorage { return existing }
        let created = AgentSessionController(appState: self)
        agentSessionStorage = created
        return created
    }
}
