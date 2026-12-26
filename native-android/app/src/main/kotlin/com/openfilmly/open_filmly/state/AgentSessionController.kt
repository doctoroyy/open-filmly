package com.openfilmly.open_filmly.state

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.openfilmly.core.agent.AgentCancellationToken
import com.openfilmly.core.agent.AgentErrorKind
import com.openfilmly.core.agent.AgentEvent
import com.openfilmly.core.agent.AgentLlmClientGateway
import com.openfilmly.core.agent.AgentMetadataCandidateFinder
import com.openfilmly.core.agent.AgentMetadataMatchCandidate
import com.openfilmly.core.agent.AgentMetadataMatcher
import com.openfilmly.core.agent.AgentModelContextMessage
import com.openfilmly.core.agent.AgentPlan
import com.openfilmly.core.agent.AgentPlanError
import com.openfilmly.core.agent.AgentPlanRun
import com.openfilmly.core.agent.AgentPlanRunStatus
import com.openfilmly.core.agent.AgentPlanService
import com.openfilmly.core.agent.AgentSlashCommandType
import com.openfilmly.core.agent.AgentSlashCommands
import com.openfilmly.core.agent.AgentToolbox
import com.openfilmly.core.agent.AgentTurnLoop
import com.openfilmly.core.agent.dedupeKey
import com.openfilmly.core.agent.previousAgentResults
import com.openfilmly.core.agent.startMs
import com.openfilmly.core.database.AgentConversationStore
import com.openfilmly.core.database.AgentPlanRunRepository
import com.openfilmly.core.llm.LlmClient
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.llm.LlmHttpSupport
import com.openfilmly.core.media.MediaDetailMetadataSync
import com.openfilmly.core.media.TmdbMetadataService
import com.openfilmly.core.media.searchAll
import com.openfilmly.core.models.AgentConversation
import com.openfilmly.core.models.AgentConversationMessage
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.AgentToolTrace
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderPresets
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** 流式进行中的一次工具调用（落库前的临时态）。 */
data class AgentLiveToolTrace(
    val trace: AgentToolTrace,
    val displayName: String,
    val isRunning: Boolean
) {
    val id: String get() = trace.id
}

/**
 * Filmly Agent 会话与流式运行控制器（移植自 Flutter `AgentSessionNotifier` / Swift `AgentSessionController`）。
 *
 * 应用级单例（挂在 [AppState] 上）：离开再回到 Agent 页时保留当前会话与流式状态。
 */
@Stable
class AgentSessionController internal constructor(
    private val appState: AppState
) {
    var conversationId by mutableStateOf<String?>(null)
        private set
    var conversations by mutableStateOf<List<AgentConversation>>(emptyList())
        private set
    var messages by mutableStateOf<List<AgentConversationMessage>>(emptyList())
        private set
    var isRunning by mutableStateOf(false)
        private set
    var liveToolTraces by mutableStateOf<List<AgentLiveToolTrace>>(emptyList())
        private set
    var liveText by mutableStateOf("")
        private set
    var livePlan by mutableStateOf<AgentPlan?>(null)
        private set
    var liveResultItems by mutableStateOf<List<AgentResultItem>>(emptyList())
        private set
    var errorMessage by mutableStateOf<String?>(null)
        private set
    var errorKind by mutableStateOf<AgentErrorKind?>(null)
        private set
    var isErrorMissingKey by mutableStateOf(false)
        private set
    var liveThinkingText by mutableStateOf<String?>(null)
        private set
    var liveReasoningText by mutableStateOf("")
        private set
    var queuedPrompts by mutableStateOf<List<String>>(emptyList())
        private set

    /** 当前会话关联的审批计划最新执行态（按 planId 索引）。 */
    var planRuns by mutableStateOf<Map<String, AgentPlanRun>>(emptyMap())
        private set

    /** 正在审批/取消中的计划 ID 集合，用于按钮防连点。 */
    var busyPlanIds by mutableStateOf<Set<String>>(emptySet())
        private set

    private var cancelToken: AgentCancellationToken? = null
    private var turnJob: Job? = null
    private var lastUserPrompt: String? = null
    private var lastInitialPrompt: String? = null
    private var planRunRepository: AgentPlanRunRepository? = null
    private var didLoadConversations = false
    private var isStartingTurn = false
    private var idCounter = 0

    // ───────────────────────────── 模型接入态 ─────────────────────────────

    private fun activeLlmClient(ui: AppUiSnapshot = appState.ui.value): LlmClient? {
        if (!ui.proState.isUnlocked) return null
        val settings = ui.config.effectiveLlmSettings
        if (!settings.isProviderConfigured(settings.activeProviderId)) return null
        return runCatching { LlmClientFactory.createActive(settings, appState.appHttp) }.getOrNull()
    }

    fun hasApiKey(ui: AppUiSnapshot = appState.ui.value): Boolean = activeLlmClient(ui) != null

    fun modeLabel(ui: AppUiSnapshot = appState.ui.value): String {
        val client = activeLlmClient(ui) ?: return "本地模式"
        val preset = LlmProviderPresets.findById(client.providerId)
        return if (preset != null && preset.displayName.isNotEmpty()) {
            "${preset.displayName} · ${client.modelName}"
        } else {
            client.modelName
        }
    }

    val activeConversation: AgentConversation?
        get() = conversationId?.let { id -> conversations.firstOrNull { it.id == id } }

    val hasLiveTurn: Boolean
        get() = isRunning || liveToolTraces.isNotEmpty() || liveText.isNotEmpty() ||
            liveReasoningText.isNotEmpty() || liveResultItems.isNotEmpty() || livePlan != null

    // ───────────────────────────── 运行环境 ─────────────────────────────

    private fun conversationStore(): AgentConversationStore = AgentConversationStore(appState.intelDatabase)

    private fun runRepository(): AgentPlanRunRepository {
        planRunRepository?.let { return it }
        val repo = AgentPlanRunRepository(appState.intelDatabase)
        planRunRepository = repo
        appState.appScope.launch {
            runCatching { repo.recoverInterrupted() }
        }
        return repo
    }

    private fun makePlanService(): AgentPlanService {
        val config = appState.ui.value.config
        val tmdbKey = config.tmdbApiKey.trim()
        val tmdb = TmdbMetadataService.configured(
            http = appState.appHttp,
            apiBaseUrl = config.tmdbApiBaseUrl,
            imageBaseUrl = config.tmdbImageBaseUrl
        )
        var finder: AgentMetadataCandidateFinder? = null
        var matcher: AgentMetadataMatcher? = null
        if (tmdbKey.isNotEmpty()) {
            finder = { media, query ->
                val results = tmdb.searchAll(query = query, apiKey = tmdbKey)
                AgentMetadataMatchCandidate.select(media = media, query = query, results = results)
            }
            matcher = { mediaId, tmdbId, type ->
                MediaDetailMetadataSync(
                    appDatabase = appState.appDatabase,
                    tmdbService = tmdb,
                    mediaRepository = appState.mediaRepository,
                    episodeRepository = appState.episodeRepository
                ).manualMatch(mediaId = mediaId, tmdbId = tmdbId, type = type, apiKey = tmdbKey)
            }
        }
        return AgentPlanService(
            mediaRepository = appState.mediaRepository,
            progressRepository = appState.progressRepository,
            runs = runRepository(),
            intelligenceStore = appState.intelStore,
            intelligenceDatabase = appState.intelDatabase,
            metadataCandidateFinder = finder,
            metadataMatcher = matcher,
            subtitleTargetLanguage = config.aiTargetLanguage
        )
    }

    private fun makeLoop(): AgentTurnLoop {
        val ui = appState.ui.value
        val client = activeLlmClient(ui)
        val apiKey = ui.config.effectiveLlmSettings.activeCredential?.apiKey.orEmpty()
        val toolbox = AgentToolbox(
            appDatabase = appState.appDatabase,
            progressRepository = appState.progressRepository,
            intelligenceStore = appState.intelStore,
            planService = makePlanService(),
            episodeRepository = appState.episodeRepository,
            configProvider = { appState.ui.value.config }
        )
        return AgentTurnLoop(
            toolbox = toolbox,
            model = client?.let { AgentLlmClientGateway(it, apiKeyForSanitize = apiKey) },
            modeLabel = modeLabel(ui),
            apiKeyForSanitize = apiKey,
            isEntitled = ui.proState.isUnlocked
        )
    }

    // ───────────────────────────── 会话列表 ─────────────────────────────

    /** 首次进入页面时加载历史会话（失败不影响空态渲染）。 */
    suspend fun loadConversationsIfNeeded() {
        if (didLoadConversations) return
        didLoadConversations = true
        runCatching { conversationStore().list() }.getOrNull()?.let { list ->
            conversations = list
        }
    }

    /** 处理来自入口的初始提示词：开启新会话并立即发送。 */
    suspend fun loadInitialPrompt(prompt: String) {
        val trimmed = prompt.trim()
        if (trimmed.isEmpty() || trimmed == lastInitialPrompt) return
        lastInitialPrompt = trimmed
        newSession()
        sendMessage(trimmed)
    }

    /** 开启一段新对话（不删除历史会话）。 */
    suspend fun newSession() {
        stopGeneration()
        val list = runCatching { conversationStore().list() }.getOrDefault(conversations)
        conversationId = null
        conversations = list
        messages = emptyList()
        resetLiveTurn()
        clearError()
        planRuns = emptyMap()
    }

    /** 切换到指定历史会话并加载消息与关联的审批计划状态。 */
    suspend fun selectSession(id: String) {
        stopGeneration()
        val store = conversationStore()
        val runs = runRepository()
        try {
            val loaded = store.listMessages(id)
            val runsMap = LinkedHashMap<String, AgentPlanRun>()
            for (msg in loaded) {
                val planId = msg.runId?.takeIf { it.isNotEmpty() } ?: continue
                runs.getById(planId)?.let { runsMap[planId] = it }
            }
            val list = store.list()
            conversationId = id
            conversations = list
            messages = loaded
            resetLiveTurn()
            clearError()
            planRuns = runsMap
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Throwable) {
            errorMessage = "加载对话失败：${describe(error)}"
            errorKind = null
        }
    }

    /** 重命名指定会话。 */
    suspend fun renameSession(id: String, title: String) {
        val trimmed = title.trim()
        if (trimmed.isEmpty()) return
        val store = conversationStore()
        runCatching { store.rename(id, trimmed) }
        runCatching { store.list() }.getOrNull()?.let { conversations = it }
    }

    /** 删除指定会话；若删除的是当前会话则回到空态。 */
    suspend fun deleteSession(id: String) {
        val isCurrent = conversationId == id
        if (isCurrent) stopGeneration()
        val store = conversationStore()
        runCatching { store.deleteById(id) }
        conversations = runCatching { store.list() }.getOrDefault(conversations.filterNot { it.id == id })
        if (isCurrent) {
            conversationId = null
            messages = emptyList()
            planRuns = emptyMap()
            clearError()
        }
    }

    /** 一键重试最近一条用户消息。 */
    suspend fun retryLastMessage() {
        if (isRunning) return
        val fromHistory = messages.lastOrNull {
            it.role == AgentConversationRole.USER && it.content.trim().isNotEmpty()
        }?.content?.trim()
        val prompt = fromHistory ?: lastUserPrompt
        if (prompt.isNullOrEmpty()) return
        sendMessage(prompt)
    }

    /** 移除待发送队列中的指定项。 */
    fun removeQueuedPrompt(index: Int) {
        if (index !in queuedPrompts.indices) return
        queuedPrompts = queuedPrompts.filterIndexed { i, _ -> i != index }
    }

    /** 清空待发送队列。 */
    fun clearQueuedPrompts() {
        queuedPrompts = emptyList()
    }

    /** 重新生成指定助手回复：截断其及之后消息并重发紧邻的上文用户提问。 */
    suspend fun regenerateAssistantMessage(messageId: String) {
        if (isRunning || isStartingTurn) return
        val convId = conversationId ?: return
        val targetIndex = messages.indexOfFirst { it.id == messageId }
        if (targetIndex < 0) return
        val precedingUser = messages.subList(0, targetIndex)
            .lastOrNull { it.role == AgentConversationRole.USER && it.content.trim().isNotEmpty() }
            ?: return
        val prompt = precedingUser.content.trim()
        val store = conversationStore()
        runCatching {
            store.truncateFrom(conversationId = convId, messageId = precedingUser.id)
            messages = store.listMessages(convId)
            conversations = store.list()
        }.onFailure { error ->
            errorMessage = "重新生成失败：${describe(error)}"
            errorKind = null
            return
        }
        sendMessage(prompt)
    }

    // ───────────────────────────── 发送与流式消费 ─────────────────────────────

    /** 发送一条自然语言或 `/` 斜杠命令消息并流式消费 [AgentEvent]；运行中发送自动进入待发送队列。 */
    suspend fun sendMessage(text: String) {
        val prompt = text.trim()
        if (prompt.isEmpty()) return

        if (isRunning || isStartingTurn) {
            if (AgentSlashCommands.parse(prompt)?.type != AgentSlashCommandType.CLEAR) {
                queuedPrompts = queuedPrompts + prompt
            }
            return
        }

        if (AgentSlashCommands.parse(prompt)?.type == AgentSlashCommandType.CLEAR) {
            newSession()
            return
        }

        isStartingTurn = true
        lastUserPrompt = prompt

        val store = conversationStore()
        val activeConversationId: String
        val boundedHistory: List<AgentModelContextMessage>
        val previousResults: List<AgentResultItem>
        try {
            activeConversationId = conversationId ?: store.create(
                id = newId("conversation"),
                title = title(from = prompt)
            ).id
            val userMessage = store.appendMessage(
                conversationId = activeConversationId,
                id = newId("message"),
                role = AgentConversationRole.USER,
                content = prompt
            )
            val history = store.listMessages(activeConversationId)
            val priorMessages = history.filter { it.id != userMessage.id }
            boundedHistory = boundedContext(priorMessages)
            previousResults = priorMessages.previousAgentResults()
            val list = store.list()

            conversationId = activeConversationId
            conversations = list
            messages = history
        } catch (cancelled: CancellationException) {
            isStartingTurn = false
            throw cancelled
        } catch (error: Throwable) {
            isStartingTurn = false
            errorMessage = "保存对话失败：${describe(error)}"
            errorKind = null
            return
        }

        val token = AgentCancellationToken()
        cancelToken = token
        isRunning = true
        isStartingTurn = false
        liveToolTraces = emptyList()
        liveText = ""
        liveReasoningText = ""
        livePlan = null
        liveResultItems = emptyList()
        liveThinkingText = "正在准备…"
        clearError()

        val loop = makeLoop()
        val job = appState.appScope.launch {
            try {
                loop.runTurn(
                    prompt = prompt,
                    history = boundedHistory,
                    previousResults = previousResults,
                    cancelToken = token
                ).collect { event ->
                    if (!token.isCancelled) {
                        handle(event, conversationId = activeConversationId, token = token)
                    }
                }
            } catch (cancelled: CancellationException) {
                if (!token.isCancelled) {
                    isRunning = false
                    liveThinkingText = null
                }
                throw cancelled
            } catch (error: Throwable) {
                if (!token.isCancelled) {
                    finishWithError(
                        conversationId = activeConversationId,
                        message = "Agent 执行失败：${describe(error)}",
                        isMissingKey = false,
                        kind = AgentErrorKind.UNKNOWN
                    )
                }
            } finally {
                if (isRunning && !token.isCancelled) {
                    isRunning = false
                    liveThinkingText = null
                }
            }
        }
        turnJob = job
        job.join()
        if (turnJob === job) turnJob = null

        // 若本轮正常结束且待发送队列非空，自动消费下一条排队提示词
        if (!token.isCancelled && !isRunning && queuedPrompts.isNotEmpty() && errorMessage == null) {
            val next = queuedPrompts.first()
            queuedPrompts = queuedPrompts.drop(1)
            sendMessage(next)
        }
    }

    /** 中途停止当前正在生成的 Turn，并把已产生的部分内容落库为「已停止生成」。 */
    fun stopGeneration() {
        val token = cancelToken
        if (token == null || token.isCancelled) {
            if (isRunning) {
                isRunning = false
                liveThinkingText = null
            }
            return
        }
        token.cancel()
        cancelToken = null
        turnJob?.cancel()
        turnJob = null

        val targetConversation = conversationId
        val partialText = liveText.trim()
        val traces = liveToolTraces.map { live ->
            if (live.isRunning) {
                live.trace.copy(succeeded = false, outputSummary = "已中止")
            } else {
                live.trace
            }
        }
        val items = liveResultItems
        val planId = livePlan?.id

        isRunning = false
        resetLiveTurn()

        if (targetConversation == null || (partialText.isEmpty() && traces.isEmpty())) return
        val messageId = newId("message")
        val store = conversationStore()
        appState.appScope.launch {
            runCatching {
                store.appendMessage(
                    conversationId = targetConversation,
                    id = messageId,
                    role = AgentConversationRole.ASSISTANT,
                    content = partialText.ifEmpty { "已停止生成。" },
                    toolTraces = traces,
                    resultItems = items,
                    planId = planId,
                    status = AgentConversationMessageStatus.CANCELLED
                )
            }.onFailure { return@launch }
            val loaded = runCatching { store.listMessages(targetConversation) }.getOrNull()
            val list = runCatching { store.list() }.getOrNull()
            if (list != null) conversations = list
            if (conversationId == targetConversation && loaded != null) {
                messages = loaded
            }
        }
    }

    private suspend fun handle(
        event: AgentEvent,
        conversationId: String,
        token: AgentCancellationToken
    ) {
        val store = conversationStore()
        val runs = runRepository()
        when (event) {
            is AgentEvent.Thinking -> {
                liveThinkingText = event.text ?: "思考中…"
            }

            is AgentEvent.ReasoningDelta -> {
                liveReasoningText += event.delta
            }

            is AgentEvent.ToolCallStart -> {
                liveToolTraces = liveToolTraces + AgentLiveToolTrace(
                    trace = AgentToolTrace(
                        id = event.callId,
                        toolName = event.toolName,
                        argumentsJson = event.argumentsJson
                    ),
                    displayName = event.displayName,
                    isRunning = true
                )
                liveThinkingText = "正在执行 ${event.displayName}…"
            }

            is AgentEvent.ToolCallResult -> {
                val idx = liveToolTraces.indexOfFirst { it.id == event.callId }
                liveToolTraces = if (idx >= 0) {
                    liveToolTraces.toMutableList().apply {
                        val existing = this[idx]
                        this[idx] = existing.copy(
                            trace = existing.trace.copy(
                                succeeded = event.success,
                                outputSummary = event.summary,
                                durationMs = event.durationMs
                            ),
                            isRunning = false
                        )
                    }
                } else {
                    liveToolTraces + AgentLiveToolTrace(
                        trace = AgentToolTrace(
                            id = event.callId,
                            toolName = event.toolName,
                            outputSummary = event.summary,
                            durationMs = event.durationMs,
                            succeeded = event.success
                        ),
                        displayName = event.displayName,
                        isRunning = false
                    )
                }
                liveResultItems = mergeResultItems(liveResultItems, event.resultItems)
                if (event.success) {
                    if (event.toolName == "play_media") {
                        val item = event.resultItems.firstOrNull()
                        if (item != null && item.metadata["autoPlay"] == "true") {
                            openPlayback(item)
                        }
                    } else if (event.toolName == "toggle_favorite") {
                        runCatching { appState.refreshState() }
                    }
                }
            }

            is AgentEvent.PlanProposal -> {
                runCatching { runs.assignConversation(event.plan.id, conversationId) }
                val run = runCatching { runs.getById(event.plan.id) }.getOrNull()
                if (token.isCancelled) return
                livePlan = event.plan
                if (run != null) {
                    planRuns = planRuns + (event.plan.id to run)
                }
            }

            is AgentEvent.TextDelta -> {
                liveText += event.delta
                liveThinkingText = null
            }

            is AgentEvent.TurnComplete -> {
                val planId = event.plan?.id
                try {
                    if (!planId.isNullOrEmpty()) {
                        runs.assignConversation(planId, conversationId)
                    }
                    store.appendMessage(
                        conversationId = conversationId,
                        id = newId("message"),
                        role = AgentConversationRole.ASSISTANT,
                        content = event.finalText,
                        toolTraces = event.toolTraces,
                        resultItems = event.resultItems,
                        planId = planId
                    )
                    val loaded = store.listMessages(conversationId)
                    val list = store.list()
                    val latestRun = if (!planId.isNullOrEmpty()) runs.getById(planId) else null
                    if (token.isCancelled) return
                    conversations = list
                    messages = loaded
                    isRunning = false
                    resetLiveTurn()
                    clearError()
                    if (!planId.isNullOrEmpty() && latestRun != null) {
                        planRuns = planRuns + (planId to latestRun)
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Throwable) {
                    if (token.isCancelled) return
                    finishWithError(
                        conversationId = conversationId,
                        message = "保存回复失败：${describe(error)}",
                        isMissingKey = false,
                        kind = AgentErrorKind.UNKNOWN
                    )
                }
            }

            is AgentEvent.Error -> {
                val effectiveKind = if (event.kind == AgentErrorKind.UNKNOWN && event.isMissingKey) {
                    AgentErrorKind.NOT_CONFIGURED
                } else {
                    event.kind
                }
                finishWithError(
                    conversationId = conversationId,
                    message = event.message,
                    isMissingKey = event.isMissingKey || effectiveKind == AgentErrorKind.NOT_CONFIGURED,
                    kind = effectiveKind
                )
            }
        }
    }

    private suspend fun finishWithError(
        conversationId: String,
        message: String,
        isMissingKey: Boolean,
        kind: AgentErrorKind
    ) {
        val store = conversationStore()
        val traces = liveToolTraces.map { it.trace }
        runCatching {
            store.appendMessage(
                conversationId = conversationId,
                id = newId("message"),
                role = AgentConversationRole.SYSTEM,
                content = message,
                toolTraces = traces,
                status = AgentConversationMessageStatus.ERROR
            )
        }
        runCatching { store.listMessages(conversationId) }.getOrNull()?.let { messages = it }
        runCatching { store.list() }.getOrNull()?.let { conversations = it }
        isRunning = false
        resetLiveTurn()
        errorMessage = message
        errorKind = kind
        isErrorMissingKey = isMissingKey
    }

    // ───────────────────────────── 审批计划 ─────────────────────────────

    /** 批准并执行一个写操作审批计划，实时刷新计划状态。 */
    suspend fun approvePlan(plan: AgentPlan) {
        if (plan.id in busyPlanIds) return
        busyPlanIds = busyPlanIds + plan.id
        val runs = runRepository()
        val service = makePlanService()
        try {
            var run = runs.getById(plan.id)
            if (run == null) {
                errorMessage = "找不到对应的审批计划"
                errorKind = null
                return
            }
            if (run.status == AgentPlanRunStatus.PLANNED) {
                run = service.confirm(plan.id)
                planRuns = planRuns + (plan.id to run)
            }
            if (run.status == AgentPlanRunStatus.CONFIRMED) {
                planRuns = planRuns + (plan.id to run.copy(status = AgentPlanRunStatus.RUNNING))
                run = service.execute(plan.id)
            }
            planRuns = planRuns + (plan.id to run)
            errorMessage = null
            if (!run.operation.isReadOnly) {
                runCatching { appState.refreshState() }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Throwable) {
            runCatching { runs.getById(plan.id) }.getOrNull()?.let { refreshed ->
                planRuns = planRuns + (plan.id to refreshed)
            }
            errorMessage = "执行计划失败：${describe(error)}"
            errorKind = null
        } finally {
            busyPlanIds = busyPlanIds - plan.id
        }
    }

    /** 取消一个待审批的写操作计划，实时刷新计划状态。 */
    suspend fun cancelPlan(plan: AgentPlan) {
        if (plan.id in busyPlanIds) return
        busyPlanIds = busyPlanIds + plan.id
        try {
            val updated = makePlanService().cancel(plan.id)
            planRuns = planRuns + (plan.id to updated)
            errorMessage = null
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Throwable) {
            errorMessage = "取消计划失败：${describe(error)}"
            errorKind = null
        } finally {
            busyPlanIds = busyPlanIds - plan.id
        }
    }

    /** 撤销一个已成功执行且可撤销的计划（目前仅智能合集）。 */
    suspend fun undoPlan(run: AgentPlanRun) {
        if (run.id in busyPlanIds) return
        busyPlanIds = busyPlanIds + run.id
        try {
            val updated = makePlanService().undo(run.id)
            planRuns = planRuns + (run.id to updated)
            errorMessage = null
            runCatching { appState.refreshState() }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Throwable) {
            errorMessage = "撤销失败：${describe(error)}"
            errorKind = null
        } finally {
            busyPlanIds = busyPlanIds - run.id
        }
    }

    /** 确认前把某一预览行从计划中排除。 */
    suspend fun excludePlanItem(run: AgentPlanRun, mediaId: String) {
        try {
            val updated = makePlanService().excludeFromPlan(run.id, mediaId)
            planRuns = planRuns + (run.id to updated)
            if (livePlan?.id == run.id) {
                livePlan = updated.plan
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Throwable) {
            errorMessage = "排除条目失败：${describe(error)}"
            errorKind = null
        }
    }

    // ───────────────────────────── 辅助 ─────────────────────────────

    private fun resetLiveTurn() {
        liveToolTraces = emptyList()
        liveText = ""
        liveReasoningText = ""
        livePlan = null
        liveResultItems = emptyList()
        liveThinkingText = null
    }

    /** 根据结果卡片直接拉起播放器（支持指定分集与续播断点）。 */
    suspend fun openPlayback(item: AgentResultItem) {
        val mediaId = item.mediaId?.takeIf { it.isNotBlank() } ?: return
        val episodeId = item.metadata["episodeId"]?.takeIf { it.isNotBlank() }
        if (episodeId != null && appState.playerEpisodes(mediaId, keeping = null).none { it.id == episodeId }) {
            appState.showToast("该分集已不在媒体库中，请重新搜索")
            return
        }
        appState.openPlayer(
            mediaId = mediaId,
            episodeId = episodeId,
            offsetMs = item.startMs?.toLong()
        )
    }

    private fun clearError() {
        errorMessage = null
        errorKind = null
        isErrorMissingKey = false
    }

    private fun newId(prefix: String): String {
        idCounter += 1
        return "$prefix-${System.nanoTime() / 1000}-$idCounter"
    }

    companion object {
        private fun describe(error: Throwable): String {
            if (error is AgentPlanError) return error.message
            return LlmHttpSupport.sanitizeErrorText(LlmHttpSupport.describe(error))
        }

        /** 只把最近 12 条已完成的用户 / 助手可见文本回传给模型。 */
        private fun boundedContext(messages: List<AgentConversationMessage>): List<AgentModelContextMessage> {
            val visible = messages.filter {
                it.status == AgentConversationMessageStatus.COMPLETED &&
                    (it.role == AgentConversationRole.USER || it.role == AgentConversationRole.ASSISTANT) &&
                    it.content.trim().isNotEmpty()
            }
            return visible.takeLast(12).map {
                AgentModelContextMessage(
                    isModel = it.role == AgentConversationRole.ASSISTANT,
                    content = it.content
                )
            }
        }

        private fun mergeResultItems(
            existing: List<AgentResultItem>,
            incoming: List<AgentResultItem>
        ): List<AgentResultItem> {
            if (incoming.isEmpty()) return existing
            val seen = existing.mapTo(HashSet()) { it.dedupeKey }
            val merged = existing.toMutableList()
            for (item in incoming) {
                if (seen.add(item.dedupeKey)) merged += item
            }
            return merged
        }

        private fun title(from: String): String {
            val normalized = from.trim().split(Regex("""\s+""")).filter { it.isNotEmpty() }.joinToString(" ")
            if (normalized.isEmpty()) return "新对话"
            return if (normalized.length <= 36) normalized else normalized.take(36)
        }
    }
}

/** Filmly Agent 会话控制器（应用级单例，惰性创建）。 */
val AppState.agentSession: AgentSessionController
    get() = agentSessionStorage ?: AgentSessionController(this).also { agentSessionStorage = it }

/** 仅切换当前激活的模型服务商（需已完成配置）。对应 Flutter `LlmSettingsNotifier.setActiveProvider`。 */
suspend fun AppState.agentSetActiveLlmProvider(providerId: String) {
    val current = ui.value.config
    val updatedLlm = current.effectiveLlmSettings.copy(activeProviderId = providerId)
    configSave(current.copy(llm = updatedLlm))
}

/** 保存指定服务商凭证并激活。对应 Flutter `LlmSettingsNotifier.saveCredential(..., activate: true)`。 */
suspend fun AppState.agentSaveLlmCredentialAndActivate(providerId: String, credential: LlmProviderConfig) {
    val current = ui.value.config
    val updatedLlm = current.effectiveLlmSettings.withProviderCredential(
        providerId = providerId,
        credential = credential,
        activate = true
    )
    configSave(current.copy(llm = updatedLlm))
}
