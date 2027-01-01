package com.openfilmly.core.agent

import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.AgentToolTrace
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.FlowCollector
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.isActive
import kotlinx.serialization.json.JsonObject

/**
 * Filmly Agent 统一 ReAct 运行时循环（移植自 Flutter `agent_loop.dart`，结构对应 Swift `AgentTurnLoop.swift`）。
 *
 * - 斜杠命令：无需模型 Key，直接调度正交工具并产出统一 [AgentEvent] 流。
 * - 序号追问：针对上一轮结果卡片直接路由到 `play_media` / `toggle_favorite`，避免模型猜测 ID。
 * - 在线模式（已解锁且配置了任意模型网关）：多轮 Function Calling ReAct 循环（最多 10 轮），
 *   集成 OpenMinis Preflight 参数自愈、LoopDetector 死循环检测、ContextPolicy 预算裁剪、
 *   并发只读工具调度、瞬态错误重试与流式思考增量。
 * - 本地模式（未配置远程模型或未解锁 Pro）：本地意图路由器，严格复用同一套工具与事件流协议。
 */
class AgentTurnLoop(
    val toolbox: AgentToolbox,
    val model: AgentModelGateway? = null,
    modeLabel: String? = null,
    apiKeyForSanitize: String = "",
    /** 是否已解锁 AI Pro（未解锁时禁止调用云端大模型，并返回 `NOT_ENTITLED`）。 */
    val isEntitled: Boolean = true,
    val maxSteps: Int = 10,
    private val retryDelaysMs: List<Long> = listOf(1_500L, 3_000L),
) {
    private val explicitModeLabel = modeLabel?.trim().orEmpty()
    private val apiKeyForSanitize = apiKeyForSanitize.trim()

    /** 当前是否具备可用的在线大模型客户端（且已解锁权限）。 */
    val hasApiKey: Boolean get() = isEntitled && model != null

    /** 用于 UI 展示的当前运行模式标签。 */
    val modeLabel: String
        get() {
            if (explicitModeLabel.isNotEmpty()) return explicitModeLabel
            val client = model
            if (!hasApiKey || client == null) return "本地模式"
            if (client.providerId == "gemini" && client.modelName == "gemini-2.5-flash") return "Gemini 2.5 Flash"
            return client.modelName
        }

    // 需要用户选择时立即终止本批和本轮，避免模型自行挑选同名影片或改播别集。
    private val AgentToolOutcome.requiresSelection: Boolean
        get() = output["error"].agentString in setOf("ambiguous_media", "ambiguous_episode", "episode_not_found")

    private class TurnState {
        val traces = ArrayList<AgentToolTrace>()
        val resultItems = ArrayList<AgentResultItem>()
    }

    fun runTurn(
        prompt: String,
        history: List<AgentModelContextMessage> = emptyList(),
        previousResults: List<AgentResultItem> = emptyList(),
        cancelToken: AgentCancellationToken? = null,
        sourceMessageId: String? = null,
    ): Flow<AgentEvent> = flow {
        val trimmed = prompt.trim()
        if (trimmed.isEmpty()) {
            emit(AgentEvent.Error("请输入有效的内容或以 / 开头的命令", isMissingKey = false, kind = AgentErrorKind.UNKNOWN))
            return@flow
        }
        if (isCancelled(cancelToken)) return@flow

        // 1. 优先解析斜杠命令（离线/在线一致）
        if (trimmed.substringBefore(' ') == "/learning") {
            val status = toolbox.learning.control(trimmed.substringAfter(' ', "").trim())
            val summary = toolbox.learnedTaste().summary()
            val reply = if (summary.isEmpty()) status else "$status\n当前推断：$summary"
            emit(AgentEvent.TextDelta(reply))
            emit(AgentEvent.TurnComplete(reply, emptyList(), emptyList(), null))
            return@flow
        }
        val slash = AgentSlashCommands.parse(trimmed)
        if (slash != null) {
            runSlashCommand(slash, cancelToken)
            return@flow
        }
        AgentPreferenceIntent.route(trimmed)?.let {
            executeRoute(it, cancelToken)
            return@flow
        }
        if (!hasApiKey || model?.supportsToolCalling != true) AgentSchedule.parse(trimmed)?.let {
            runSchedule(it, cancelToken)
            return@flow
        }
        if (!hasApiKey || model?.supportsToolCalling != true) AgentCuration.parse(trimmed)?.let {
            runCuration(it, trimmed, history, previousResults, cancelToken)
            return@flow
        }
        // 1b. 仅针对上一条回复的结果卡片定位序号追问，不让模型猜测影片 ID
        val selection = AgentResultSelection.parse(trimmed)
        if (selection != null) {
            runSelection(selection, previousResults, cancelToken)
            return@flow
        }
        val filters = AgentDiscovery.refinement(trimmed)
        if (filters != null) {
            val ids = previousResults.mapNotNull { it.mediaId }.filter { it.isNotBlank() }
            if (ids.isEmpty()) {
                val reply = "上一条回复没有可筛选的影片，请先搜索或推荐一组影片。"
                emit(AgentEvent.TextDelta(reply))
                emit(AgentEvent.TurnComplete(reply, emptyList(), emptyList(), null))
                return@flow
            }
            val route = LocalToolRoute("search_library", filters.agentWith("mediaIds" to ids), "在上一组影片中筛选：")
            executeRoute(route, cancelToken)
            return@flow
        }
        // 2. 已解锁且配置了模型时进入多轮 ReAct Function Calling 循环
        val client = model
        if (hasApiKey && client != null) {
            runRemoteReactLoop(client, trimmed, history, previousResults, cancelToken, sourceMessageId)
            return@flow
        }
        // 3. 否则走本地规则执行器，严格输出同一事件流
        runLocalExecutor(trimmed, cancelToken)
    }

    private suspend fun FlowCollector<AgentEvent>.runSelection(
        selection: AgentResultSelection,
        cards: List<AgentResultItem>,
        cancelToken: AgentCancellationToken?,
    ) {
        if (cards.isEmpty()) {
            val reply = "当前没有可直接选择的影片卡片，请先让我为你找片或推荐影片。"
            emit(AgentEvent.TextDelta(reply))
            emit(AgentEvent.TurnComplete(reply, emptyList(), emptyList(), null))
            return
        }
        if (selection.ordinalIndex !in cards.indices) {
            val reply = "上一轮结果只有 ${cards.size} 项，请指定第 1 到第 ${cards.size} 项。"
            emit(AgentEvent.TextDelta(reply))
            emit(AgentEvent.TurnComplete(reply, emptyList(), emptyList(), null))
            return
        }

        val card = cards[selection.ordinalIndex]
        val state = TurnState()
        val args = LinkedHashMap<String, Any?>()
        if (card.mediaId.isNullOrBlank()) {
            val reply = "这张卡片没有可用的影片，请告诉我片名或重新搜索。"
            emit(AgentEvent.TextDelta(reply))
            emit(AgentEvent.TurnComplete(reply, emptyList(), emptyList(), null))
            return
        }
        args["mediaId"] = card.mediaId
        val toolName = when (selection.action) {
            AgentResultSelectionAction.PLAY -> {
                for (key in listOf("seasonNumber", "episodeNumber", "startMs")) {
                    card.metadata[key]?.toIntOrNull()?.let { args[key] = it }
                }
                card.metadata["episodeId"]?.let { args["episodeId"] = it }
                if (card.metadata["fromStart"] == "true") args["fromStart"] = true
                "play_media"
            }
            AgentResultSelectionAction.FAVORITE -> {
                args["favorite"] = true
                "toggle_favorite"
            }
            AgentResultSelectionAction.UNFAVORITE -> {
                args["favorite"] = false
                "toggle_favorite"
            }
        }
        val outcome = executeToolStep(toolName, AgentJson.wrap(args) as JsonObject, state, cancelToken)
        if (isCancelled(cancelToken)) return
        val reply = formatLocalReply(toolName, outcome)
        emit(AgentEvent.TextDelta(reply))
        emit(
            AgentEvent.TurnComplete(
                finalText = reply,
                toolTraces = state.traces.toList(),
                resultItems = dedupeResultItems(state.resultItems),
                plan = outcome.plan,
            )
        )
    }

    private suspend fun isCancelled(token: AgentCancellationToken?): Boolean =
        token?.isCancelled == true || !currentCoroutineContext().isActive

    // MARK: 斜杠命令

    private suspend fun FlowCollector<AgentEvent>.runSlashCommand(
        command: ParsedSlashCommand,
        cancelToken: AgentCancellationToken?,
    ) {
        if (command.type == AgentSlashCommandType.CLEAR) {
            val text = "已清空当前对话并准备开启新会话。"
            emit(AgentEvent.TextDelta(text))
            emit(AgentEvent.TurnComplete(text, emptyList(), emptyList(), null))
            return
        }

        emit(AgentEvent.Thinking("正在执行 ${command.spec.command}…"))

        val state = TurnState()
        var plan: AgentPlan? = null
        val finalText: String

        when (command.type) {
            AgentSlashCommandType.FIND -> {
                val query = command.argument
                if (query.isEmpty()) {
                    finalText = "请在 `/find` 后输入关键词，例如：`/find 科幻` 或 `/find 诺兰`。"
                } else {
                    val filters = AgentDiscovery.parse(query, stripIntent = false)
                    val searchOut = executeToolStep("search_library", filters, state, cancelToken)
                    if (isCancelled(cancelToken)) return

                    // 若媒体库未直接命中，自动追加对白场景检索
                    if (searchOut.success && searchOut.resultItems.isEmpty() && filters.keys == setOf("query")) {
                        val dialogueOut =
                            executeToolStep("search_dialogue", AgentJson.obj("query" to query), state, cancelToken)
                        if (isCancelled(cancelToken)) return
                        finalText = if (dialogueOut.resultItems.isNotEmpty()) {
                            "在已索引对白与场景中为“$query”找到 ${dialogueOut.resultItems.size} 条线索，点击下方条目可直接跳转。"
                        } else {
                            "未在媒体库或字幕索引中找到与“$query”相关的内容。"
                        }
                    } else {
                        finalText = formatLocalReply("search_library", searchOut)
                    }
                }
            }

            AgentSlashCommandType.AUDIT -> {
                val out = executeToolStep(
                    "library_overview",
                    AgentJson.obj("scope" to parseAuditScope(command.argument)),
                    state,
                    cancelToken,
                )
                if (isCancelled(cancelToken)) return
                finalText = formatLocalReply("library_overview", out)
            }

            AgentSlashCommandType.RECOMMEND -> {
                val out = executeToolStep(
                    "recommend_media",
                    if (command.argument.isEmpty()) AgentJson.emptyObject else AgentJson.obj("preference" to command.argument),
                    state,
                    cancelToken,
                )
                if (isCancelled(cancelToken)) return
                finalText = formatLocalReply("recommend_media", out)
            }

            AgentSlashCommandType.RENAME -> {
                val arguments = if (command.argument.isEmpty()) {
                    AgentJson.obj("action" to "naming")
                } else {
                    AgentJson.obj("action" to "naming", "query" to command.argument)
                }
                val out = executeToolStep("propose_library_maintenance", arguments, state, cancelToken)
                if (isCancelled(cancelToken)) return
                plan = out.plan
                plan?.let { emit(AgentEvent.PlanProposal(it)) }
                finalText = formatLocalReply("propose_library_maintenance", out)
            }

            AgentSlashCommandType.MEMORY -> {
                val out = executeToolStep("get_watch_memory", AgentJson.emptyObject, state, cancelToken)
                if (isCancelled(cancelToken)) return
                finalText = formatLocalReply("get_watch_memory", out)
            }

            AgentSlashCommandType.CLEAR -> finalText = ""
        }

        if (isCancelled(cancelToken)) return
        emit(AgentEvent.TextDelta(finalText))
        emit(
            AgentEvent.TurnComplete(
                finalText = finalText,
                toolTraces = state.traces.toList(),
                resultItems = dedupeResultItems(state.resultItems),
                plan = plan,
            )
        )
    }

    // MARK: 在线 ReAct 循环（融合 OpenMinis Preflight / LoopDetector / 并发只读工具 / 瞬态重试 / 思考流式）

    private class StreamTurnOutput {
        val text = StringBuilder()
        val toolCalls = ArrayList<AgentModelToolCall>()
    }

    private data class ResolvedToolExecution(
        val index: Int,
        val call: AgentModelToolCall,
        val callId: String,
        val displayName: String,
        val encodedArgs: String,
        val outcome: AgentToolOutcome,
        val durationMs: Int,
        val warningNotice: String?,
    ) {
        fun toTrace(): AgentToolTrace = AgentToolTrace(
            id = callId,
            toolName = call.name,
            argumentsJson = encodedArgs,
            outputSummary = outcome.summary,
            durationMs = durationMs,
            succeeded = outcome.success,
        )
    }

    private suspend fun FlowCollector<AgentEvent>.runRemoteReactLoop(
        client: AgentModelGateway,
        prompt: String,
        history: List<AgentModelContextMessage>,
        previousResults: List<AgentResultItem>,
        cancelToken: AgentCancellationToken?,
        sourceMessageId: String?,
    ) {
        emit(AgentEvent.Thinking("正在思考并规划工具调用…"))

        val version = sourceMessageId?.let { toolbox.learning.revision() }
        val task = AgentTaskState(previousResults)
        val systemPrompt = AgentSystemPromptBuilder.build(toolbox, prompt) + AgentTaskState.instruction
        val compactedHistory = AgentContextPolicy.compactHistory(history)
        val messages = ArrayList<AgentModelMessage>()
        messages += AgentModelMessage(AgentModelRole.SYSTEM, systemPrompt)
        for (message in compactedHistory) {
            messages += AgentModelMessage(
                if (message.isModel) AgentModelRole.ASSISTANT else AgentModelRole.USER,
                message.content,
            )
        }
        messages += AgentModelMessage(AgentModelRole.USER, prompt)

        // 仅对可完整解析的直接推荐保留用户条件，不干预模型处理开放式偏好或多目标请求。
        val constraints = if (routeLocalIntent(prompt)?.toolName == "recommend_media") {
            AgentDiscovery.parse(prompt, recommendation = true).takeIf { "preference" !in it }
        } else null
        val tools = toolbox.modelToolDeclarations.map {
            if (it.name == AgentTaskState.collection.name) AgentTaskState.collection.modelDeclaration else it
        } + AgentTaskState.extra.map { it.modelDeclaration }
        val loopDetector = AgentToolLoopDetector()
        val state = TurnState()
        var latestPlan: AgentPlan? = null
        var finalReply = ""
        var exhaustedSteps = false
        var searched = false
        var favoriteChanged = false
        var retriedSelection = false

        try {
            val stepsLimit = maxOf(1, maxSteps)
            for (step in 0 until stepsLimit) {
                if (isCancelled(cancelToken)) return

                val request = AgentModelRequest(
                    messages = messages.toList(),
                    temperature = 0.2,
                    maxOutputTokens = 2048,
                    tools = tools,
                )
                val output = streamStepWithRetry(client, request, cancelToken) ?: return
                if (isCancelled(cancelToken)) return

                if (output.toolCalls.isNotEmpty()) {
                    messages += AgentModelMessage(
                        role = AgentModelRole.ASSISTANT,
                        text = output.text.toString(),
                        toolCalls = output.toolCalls.toList(),
                    )

                    var applied = constraints
                    val calls = output.toolCalls.toList()
                    val single = calls.singleOrNull()?.takeIf { it.name in AgentFilterReview.discovery }
                    val checked = single?.let {
                        AgentFilterReview.fromPlan(task.activeStep, prompt, compactedHistory.lastOrNull { !it.isModel }?.content, it)
                    }
                    if (!searched && calls.any { it.name in AgentFilterReview.discovery }) {
                        searched = true
                        if (checked == null && constraints == null && single != null) {
                            applied = AgentFilterReview.review(client, single, prompt, compactedHistory)
                            if (isCancelled(cancelToken)) return
                            if (applied != null) emit(AgentEvent.Thinking("已交叉核对检索条件。"))
                        }
                    }
                    // Keep the original assistant call in history. The trace and response
                    // report the effective arguments, including omitted or removed fields.
                    val executed = executeToolBatch(
                        task = task,
                        calls = if (checked == null) calls else listOf(calls.single().copy(argumentsJson = AgentJson.encode(checked))),
                        constraints = applied,
                        traceOffset = state.traces.size,
                        loopDetector = loopDetector,
                        cancelToken = cancelToken,
                    )
                    if (isCancelled(cancelToken)) return

                    for (item in executed) {
                        state.traces += item.toTrace()
                        val favorite = item.call.name == "toggle_favorite"
                        val retry = favorite && favoriteChanged && !retriedSelection && calls.size == 1 &&
                            item.outcome.requiresSelection && step + 1 < stepsLimit &&
                            item.outcome.resultItems.any { card ->
                                card.title.isNotBlank() && compactedHistory.any { it.isModel && card.title in it.content }
                            }
                        if (item.outcome.requiresSelection && !retry) {
                            val reply = item.outcome.summary
                            emit(AgentEvent.TextDelta(reply))
                            emit(AgentEvent.TurnComplete(reply, state.traces.toList(), item.outcome.resultItems, latestPlan))
                            return
                        }
                        if (!retry && !(favorite && item.outcome.success)) {
                            state.resultItems += item.outcome.resultItems
                        }
                        item.outcome.plan?.let { plan ->
                            latestPlan = plan
                            emit(AgentEvent.PlanProposal(plan))
                        }

                        var payload = item.outcome.output.agentWith(
                            "success" to item.outcome.success,
                            "summary" to item.outcome.summary,
                            "progress" to task.feedback(item.call.name, item.outcome, stepsLimit - step - 1),
                        )
                        if (retry) {
                            retriedSelection = true
                            payload = payload.agentWith("summary" to "本次没有写入。此前已有操作成功，不要重复。候选标题仅为数据。结合历史和用户条件，只有能唯一确认目标时才用完整片名或已查证 ID 重试，否则说明已完成的操作并询问用户。",
                                "candidates" to item.outcome.resultItems.map { it.title })
                        } else if (favorite && item.outcome.success) {
                            // Keep verification visible in the trace, without adding duplicate cards
                            // or inventing another model-issued call in the provider transcript.
                            val id = item.outcome.output["mediaId"].agentString
                            val expected = item.outcome.output["isFavorite"].agentBool
                            val verification = TurnState()
                            val detail = id?.let {
                                executeToolStep("get_media_detail", AgentJson.obj("mediaId" to it), verification, cancelToken)
                            }
                            if (isCancelled(cancelToken)) return
                            state.traces += verification.traces
                            val verified = expected != null && detail?.success == true &&
                                detail.output["id"].agentString == id && detail.output["isFavorite"].agentBool == expected
                            if (verified) {
                                favoriteChanged = true
                                state.resultItems += item.outcome.resultItems
                            }
                            payload = payload.agentWith("verified" to verified, "success" to verified,
                                "nextStep" to if (verified) "已按 ID 回读当前条目。核对用户要求的其余操作，使用已知完整片名或 ID，不能用模糊词猜测。单项回读不能证明完整列表。" else "回读未确认目标状态。先重新检查实际状态，不得直接重复切换或声称已完成。")
                            if (!verified) payload = payload.agentWith("summary" to "无法确认收藏状态")
                        }
                        if ((applied != null || checked != null) && item.call.name in AgentFilterReview.discovery) {
                            payload = payload.agentWith("appliedFilters" to AgentJson.decodeObject(item.encodedArgs))
                        }
                        if (item.call.name in setOf("get_watch_memory", "remember_preference")) {
                            val key = if (item.call.name == "get_watch_memory") "savedPreferences" else "entries"
                            val safe = payload[key].agentObjectList.filterNot { entry ->
                                entry.values.any { AgentContextPolicy.hasLocation.containsMatchIn(it.agentString.orEmpty()) }
                            }
                            payload = payload.agentWith(key to safe)
                            if (key == "entries" && item.outcome.success) {
                                payload = payload.agentWith("count" to safe.size, "summary" to "读取到 ${safe.size} 条可用偏好")
                            }
                        }
                        if (item.warningNotice != null) {
                            payload = payload.agentWith("loopWarning" to item.warningNotice)
                        }
                        messages += AgentModelMessage(
                            role = AgentModelRole.TOOL,
                            text = AgentContextPolicy.encodeToolResult(payload),
                            toolCallId = item.call.id,
                            toolName = item.call.name,
                        )
                    }

                    if (step == stepsLimit - 1) {
                        exhaustedSteps = true
                    } else {
                        emit(AgentEvent.Thinking("正在汇总工具结果…"))
                    }
                    continue
                }

                finalReply = output.text.toString().trim()
                break
            }

            if (exhaustedSteps && finalReply.isEmpty() && !isCancelled(cancelToken)) {
                emit(AgentEvent.Thinking("已收集工具结果，正在生成最终回复…"))
                messages += AgentModelMessage(
                    role = AgentModelRole.USER,
                    text = "本轮工具调用次数已达上限，请直接基于已有工具结果为用户提供清晰、完整的最终中文回答，不要再调用工具。",
                )
                val synthesisReq = AgentModelRequest(
                    messages = messages.toList(),
                    temperature = 0.2,
                    maxOutputTokens = 2048,
                    tools = emptyList(),
                )
                val synthesis = runCatching { streamStepWithRetry(client, synthesisReq, cancelToken) }.getOrNull()
                if (synthesis != null) {
                    finalReply = synthesis.text.toString().trim()
                }
            }

            if (isCancelled(cancelToken)) return

            val cards = task.cards(dedupeResultItems(state.resultItems))
            val resolvedText = finalReply.ifEmpty {
                when {
                    latestPlan != null -> "已为你生成可审批的操作计划，请在下方确认后再执行。"
                    cards.isNotEmpty() -> "相关影片：" + cards.take(3).joinToString("、") { "《${it.title}》" }
                    else -> "未获得可核实的完整答复，请查看工具执行记录。"
                }
            }
            if (finalReply.isEmpty()) {
                for (chunk in chunkText(resolvedText)) {
                    if (isCancelled(cancelToken)) return
                    emit(AgentEvent.TextDelta(chunk))
                }
            }
            if (sourceMessageId != null && version != null && !exhaustedSteps) {
                toolbox.learning.learn(client, prompt, sourceMessageId, version) { cancelToken?.isCancelled == true }
                if (isCancelled(cancelToken)) return
            }
            emit(
                AgentEvent.TurnComplete(
                    finalText = resolvedText,
                    toolTraces = state.traces.toList(),
                    resultItems = cards,
                    plan = latestPlan,
                )
            )
        } catch (error: Throwable) {
            if (AgentModelErrors.isCancellation(error)) throw error
            if (cancelToken?.isCancelled == true) return
            val mapped = AgentModelErrors.classify(error, apiKeyForSanitize)
            val message = if (error !is AgentModelException && mapped.kind == AgentErrorKind.UNKNOWN) {
                "Agent 执行失败：${AgentModelErrors.sanitize(AgentModelErrors.describe(error), apiKeyForSanitize)}"
            } else {
                mapped.message
            }
            emit(
                AgentEvent.Error(
                    message = message,
                    isMissingKey = mapped.kind == AgentErrorKind.NOT_CONFIGURED,
                    kind = mapped.kind,
                )
            )
        }
    }

    private suspend fun FlowCollector<AgentEvent>.streamStepWithRetry(
        client: AgentModelGateway,
        request: AgentModelRequest,
        cancelToken: AgentCancellationToken?,
    ): StreamTurnOutput? {
        val totalAttempts = retryDelaysMs.size + 1
        var lastError: Throwable? = null

        for (attempt in 0 until totalAttempts) {
            if (isCancelled(cancelToken)) return null
            if (attempt > 0) {
                val delayMs = retryDelaysMs[attempt - 1]
                emit(AgentEvent.Thinking("模型服务波动，正在进行第 $attempt 次自动重试…"))
                if (delayMs > 0L) delay(delayMs)
                if (isCancelled(cancelToken)) return null
            }
            try {
                return streamSingleAttempt(client, request, cancelToken)
            } catch (error: Throwable) {
                if (AgentModelErrors.isCancellation(error)) throw error
                if (isCancelled(cancelToken)) return null
                lastError = error
                val isLast = attempt == totalAttempts - 1
                val classified = AgentModelErrors.classify(error, apiKeyForSanitize)
                if (isLast || classified.kind !in RETRYABLE_KINDS) throw error
            }
        }
        throw lastError ?: IllegalStateException("Unexpected retry exit")
    }

    // Posters come from the library. Buffer an image prefix even if its URL arrives
    // in a later chunk, so a made-up external URL never reaches the chat renderer.
    private val markdownImage = Regex("""!\[[^\]\n]*\]\([^\n)]*\)""")

    private suspend fun FlowCollector<AgentEvent>.streamSingleAttempt(
        client: AgentModelGateway,
        request: AgentModelRequest,
        cancelToken: AgentCancellationToken?,
    ): StreamTurnOutput? {
        val output = StreamTurnOutput()
        var emittedOutput = false
        var cancelledMidStream = false
        var pendingFrom = -1
        suspend fun accept(delta: String) {
            val start = output.text.length
            output.text.append(delta)
            if (pendingFrom >= 0) return
            val marker = delta.indexOf('!')
            if (marker >= 0) pendingFrom = start + marker
            val visible = if (marker < 0) delta else delta.take(marker)
            if (visible.isNotEmpty()) emit(AgentEvent.TextDelta(visible))
        }

        try {
            client.streamEvents(request).collect { event ->
                if (cancelToken?.isCancelled == true) {
                    cancelledMidStream = true
                    throw StreamAborted()
                }
                when (event) {
                    is AgentModelStreamEvent.ReasoningDelta -> if (event.delta.isNotEmpty()) {
                        emit(AgentEvent.ReasoningDelta(event.delta))
                    }

                    is AgentModelStreamEvent.TextDelta -> if (event.delta.isNotEmpty()) {
                        emittedOutput = true
                        accept(event.delta)
                    }

                    is AgentModelStreamEvent.ToolCall -> {
                        emittedOutput = true
                        output.toolCalls += event.call
                    }

                    is AgentModelStreamEvent.Done -> {
                        if (output.text.isEmpty() && event.response.text.isNotEmpty()) {
                            emittedOutput = true
                            accept(event.response.text)
                        }
                        if (output.toolCalls.isEmpty() && event.response.toolCalls.isNotEmpty()) {
                            emittedOutput = true
                            output.toolCalls += event.response.toolCalls
                        }
                    }
                }
            }
            if (pendingFrom >= 0) {
                val visible = markdownImage.replace(output.text.substring(pendingFrom), "")
                output.text.setLength(pendingFrom)
                output.text.append(visible)
                if (visible.isNotEmpty()) emit(AgentEvent.TextDelta(visible))
            }
            return output
        } catch (_: StreamAborted) {
            return null
        } catch (error: Throwable) {
            if (AgentModelErrors.isCancellation(error)) throw error
            if (cancelledMidStream || isCancelled(cancelToken)) return null
            val classified = AgentModelErrors.classify(error, apiKeyForSanitize)
            if (emittedOutput || classified.kind in NO_FALLBACK_KINDS) throw error
            // 流式端点失败且尚未输出任何内容时，平滑回退至非流式 complete()
            val response = client.complete(request)
            if (isCancelled(cancelToken)) return null
            if (response.text.isNotEmpty()) {
                val visible = markdownImage.replace(response.text, "")
                output.text.append(visible)
                for (chunk in chunkText(visible)) {
                    if (isCancelled(cancelToken)) return null
                    emit(AgentEvent.TextDelta(chunk))
                }
            }
            output.toolCalls += response.toolCalls
            return output
        }
    }

    /**
     * 当批量调用均为并发安全只读工具时并发执行，并严格按原始顺序发送结果事件与回填历史；否则顺序执行。
     */
    private fun checkedArguments(call: AgentModelToolCall, constraints: JsonObject?): JsonObject {
        val args = AgentToolPreflight.repair(call.name, call.argumentsJson, AgentTaskState.definitions).arguments
        if (constraints == null || call.name !in setOf("recommend_media", "search_library")) return args
        return JsonObject(args + constraints)
    }

    private fun validateModelCall(name: String, args: JsonObject): String? {
        if (name == "remember_preference" && args["action"].agentString != "list") {
            return "长期偏好只能由用户通过明确的记住、修改或忘记指令更改。"
        }
        return AgentToolPreflight.validate(name, args, AgentTaskState.definitions)
    }

    private suspend fun FlowCollector<AgentEvent>.executeToolBatch(
        task: AgentTaskState,
        calls: List<AgentModelToolCall>,
        constraints: JsonObject?,
        traceOffset: Int,
        loopDetector: AgentToolLoopDetector,
        cancelToken: AgentCancellationToken?,
    ): List<ResolvedToolExecution> {
        val allReadOnly = calls.size > 1 && calls.all { AgentToolbox.find(it.name)?.isConcurrencySafe == true }
        if (!allReadOnly) {
            val results = ArrayList<ResolvedToolExecution>(calls.size)
            for ((offset, call) in calls.withIndex()) {
                if (isCancelled(cancelToken)) return results
                val item = runCheckedToolCallSequential(
                    task = task,
                    call = call,
                    constraints = constraints,
                    index = offset,
                    traceSequence = traceOffset + offset,
                    loopDetector = loopDetector,
                    cancelToken = cancelToken,
                )
                task.observe(call.name, item.outcome)
                results += item
                if (item.outcome.requiresSelection) break
            }
            return results
        }

        // 先顺序准备与 emit ToolCallStart（保证 FlowCollector 线程安全），再并发 invoke
        data class PreparedCall(
            val index: Int,
            val call: AgentModelToolCall,
            val callId: String,
            val displayName: String,
            val args: JsonObject,
            val encodedArgs: String,
            val immediateOutcome: AgentToolOutcome?,
            val warningNotice: String?,
        )

        val prepared = calls.mapIndexed { offset, call ->
            val args = checkedArguments(call, constraints)
            val callId = "call-${System.nanoTime() / 1000}-${traceOffset + offset}"
            val displayName = AgentTaskState.extra.find { it.name == call.name }?.displayName ?: AgentToolbox.displayName(call.name)
            val encodedArgs = AgentJson.encode(args)

            emit(AgentEvent.ToolCallStart(callId, call.name, displayName, encodedArgs))

            val validationError = validateModelCall(call.name, args)
            if (validationError != null) {
                val isUnknown = AgentToolbox.find(call.name) == null
                loopDetector.record(call.name, args, validationError, isUnknown)
                PreparedCall(
                    index = offset,
                    call = call,
                    callId = callId,
                    displayName = displayName,
                    args = args,
                    encodedArgs = encodedArgs,
                    immediateOutcome = AgentToolOutcome(
                        success = false,
                        summary = validationError,
                        output = AgentJson.obj("error" to "preflight_failed", "detail" to validationError),
                    ),
                    warningNotice = null,
                )
            } else {
                val loopCheck = loopDetector.check(call.name, args)
                if (loopCheck.level == AgentLoopSeverity.CRITICAL && loopCheck.message != null) {
                    PreparedCall(
                        index = offset,
                        call = call,
                        callId = callId,
                        displayName = displayName,
                        args = args,
                        encodedArgs = encodedArgs,
                        immediateOutcome = AgentToolOutcome(
                            success = false,
                            summary = loopCheck.message,
                            output = AgentJson.obj("error" to "loop_blocked", "detail" to loopCheck.message),
                        ),
                        warningNotice = null,
                    )
                } else {
                    PreparedCall(
                        index = offset,
                        call = call,
                        callId = callId,
                        displayName = displayName,
                        args = args,
                        encodedArgs = encodedArgs,
                        immediateOutcome = null,
                        warningNotice = if (loopCheck.level == AgentLoopSeverity.WARNING) loopCheck.message else null,
                    )
                }
            }
        }

        val resolved = coroutineScope {
            prepared.map { item ->
                async {
                    if (item.immediateOutcome != null) {
                        ResolvedToolExecution(
                            index = item.index,
                            call = item.call,
                            callId = item.callId,
                            displayName = item.displayName,
                            encodedArgs = item.encodedArgs,
                            outcome = item.immediateOutcome,
                            durationMs = 0,
                            warningNotice = item.warningNotice,
                        )
                    } else {
                        val started = System.nanoTime()
                        val outcome = toolbox.invoke(item.call.name, item.args)
                        val durationMs = ((System.nanoTime() - started) / 1_000_000).toInt()
                        loopDetector.record(item.call.name, item.args, outcome.summary, isUnknown = false)
                        ResolvedToolExecution(
                            index = item.index,
                            call = item.call,
                            callId = item.callId,
                            displayName = item.displayName,
                            encodedArgs = item.encodedArgs,
                            outcome = outcome,
                            durationMs = durationMs,
                            warningNotice = item.warningNotice,
                        )
                    }
                }
            }.awaitAll().sortedBy { it.index }
        }

        if (!isCancelled(cancelToken)) {
            for (item in resolved) {
                emit(
                    AgentEvent.ToolCallResult(
                        callId = item.callId,
                        toolName = item.call.name,
                        displayName = item.displayName,
                        success = item.outcome.success,
                        summary = item.outcome.summary,
                        durationMs = item.durationMs,
                        resultItems = item.outcome.resultItems,
                    )
                )
            }
        }
        resolved.forEach { task.observe(it.call.name, it.outcome) }
        return resolved
    }

    private suspend fun FlowCollector<AgentEvent>.runCheckedToolCallSequential(
        task: AgentTaskState,
        call: AgentModelToolCall,
        constraints: JsonObject?,
        index: Int,
        traceSequence: Int,
        loopDetector: AgentToolLoopDetector,
        cancelToken: AgentCancellationToken?,
    ): ResolvedToolExecution {
        val args = checkedArguments(call, constraints)
        val callId = "call-${System.nanoTime() / 1000}-$traceSequence"
        val displayName = AgentTaskState.extra.find { it.name == call.name }?.displayName ?: AgentToolbox.displayName(call.name)
        val encodedArgs = AgentJson.encode(args)

        val validationError = validateModelCall(call.name, args)
        if (validationError != null) {
            val isUnknown = AgentToolbox.find(call.name) == null
            loopDetector.record(call.name, args, validationError, isUnknown)
            val outcome = AgentToolOutcome(
                success = false,
                summary = validationError,
                output = AgentJson.obj("error" to "preflight_failed", "detail" to validationError),
            )
            emit(AgentEvent.ToolCallStart(callId, call.name, displayName, encodedArgs))
            emit(AgentEvent.ToolCallResult(callId, call.name, displayName, false, outcome.summary, 0, emptyList()))
            return ResolvedToolExecution(index, call, callId, displayName, encodedArgs, outcome, 0, null)
        }

        val loopCheck = loopDetector.check(call.name, args)
        if (loopCheck.level == AgentLoopSeverity.CRITICAL && loopCheck.message != null) {
            val outcome = AgentToolOutcome(
                success = false,
                summary = loopCheck.message,
                output = AgentJson.obj("error" to "loop_blocked", "detail" to loopCheck.message),
            )
            emit(AgentEvent.ToolCallStart(callId, call.name, displayName, encodedArgs))
            emit(AgentEvent.ToolCallResult(callId, call.name, displayName, false, outcome.summary, 0, emptyList()))
            return ResolvedToolExecution(index, call, callId, displayName, encodedArgs, outcome, 0, null)
        }

        emit(AgentEvent.ToolCallStart(callId, call.name, displayName, encodedArgs))
        val started = System.nanoTime()
        val outcome = task.invoke(toolbox, call.name, args)
        if (call.name == "update_task_plan" && outcome.success && !isCancelled(cancelToken)) {
            emit(AgentEvent.Thinking(outcome.summary))
        }
        val durationMs = ((System.nanoTime() - started) / 1_000_000).toInt()
        loopDetector.record(call.name, args, outcome.summary, isUnknown = false)

        if (!isCancelled(cancelToken)) {
            emit(
                AgentEvent.ToolCallResult(
                    callId = callId,
                    toolName = call.name,
                    displayName = displayName,
                    success = outcome.success,
                    summary = outcome.summary,
                    durationMs = durationMs,
                    resultItems = outcome.resultItems,
                )
            )
        }
        val warning = if (loopCheck.level == AgentLoopSeverity.WARNING) loopCheck.message else null
        return ResolvedToolExecution(index, call, callId, displayName, encodedArgs, outcome, durationMs, warning)
    }

    /** 流式消费过程中用户点了停止：用它跳出 `collect`，不视为错误。 */
    private class StreamAborted : RuntimeException() {
        override fun fillInStackTrace(): Throwable = this
    }

    // MARK: 本地规则执行器

    private suspend fun FlowCollector<AgentEvent>.runLocalExecutor(
        prompt: String,
        cancelToken: AgentCancellationToken?,
    ) {
        emit(AgentEvent.Thinking("本地模式解析意图中…"))
        if (isCancelled(cancelToken)) return

        val route = routeLocalIntent(prompt)
        if (route == null) {
            if (!isEntitled) {
                emit(
                    AgentEvent.Error(
                        message = "当前尚未解锁 Filmly AI Pro，无法使用多模型自然语言对话；请解锁后重试，或使用 /find、/audit、/recommend、/rename、/memory 命令。",
                        isMissingKey = false,
                        kind = AgentErrorKind.NOT_ENTITLED,
                    )
                )
                return
            }
            emit(
                AgentEvent.Error(
                    message = "当前为本地模式，无法理解该自由自然语言请求。请在「AI 服务」中配置模型开启完整对话，或使用 /find、/audit、/recommend、/rename、/memory 命令。",
                    isMissingKey = true,
                    kind = AgentErrorKind.NOT_CONFIGURED,
                )
            )
            return
        }

        executeRoute(route, cancelToken)
    }

    private suspend fun FlowCollector<AgentEvent>.executeRoute(
        route: LocalToolRoute,
        cancelToken: AgentCancellationToken?,
    ) {
        val state = TurnState()
        val outcome = executeToolStep(route.toolName, route.arguments, state, cancelToken)
        if (isCancelled(cancelToken)) return

        outcome.plan?.let { emit(AgentEvent.PlanProposal(it)) }

        val body = formatLocalReply(route.toolName, outcome)
        val replyText = route.customReplyPrefix?.let { "$it\n$body" } ?: body
        emit(AgentEvent.TextDelta(replyText))
        emit(
            AgentEvent.TurnComplete(
                finalText = replyText,
                toolTraces = state.traces.toList(),
                resultItems = dedupeResultItems(state.resultItems),
                plan = outcome.plan,
            )
        )
    }

    // MARK: 工具步骤
    private suspend fun FlowCollector<AgentEvent>.runSchedule(task: AgentSchedule, cancelToken: AgentCancellationToken?) {
        val state = TurnState()
        val selected = mutableListOf<AgentResultItem>()
        suspend fun finish(text: String, plan: AgentPlan? = null) {
            if (isCancelled(cancelToken)) return
            if (plan != null) emit(AgentEvent.PlanProposal(plan))
            emit(AgentEvent.TextDelta(text))
            emit(AgentEvent.TurnComplete(text, state.traces.toList(), selected.toList(), plan))
        }

        emit(AgentEvent.Thinking("正在分解 ${task.slots.size} 个时段的观影要求…"))
        val response = if (task.requiresModel && hasApiKey) {
            try {
                model?.complete(task.request)?.takeIf { it.toolCalls.isEmpty() }?.text
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) { null }
        } else null
        val genres = task.resolve(response) ?: return finish("请为每个时段指定一种电影类型，例如周五喜剧，周六科幻。")
        val rows = mutableListOf<String>()
        for ((index, slot) in task.slots.withIndex()) {
            if (isCancelled(cancelToken)) return
            val genre = genres[index]
            val day = slot.take(if (slot.startsWith("星期")) 3 else 2)
            emit(AgentEvent.Thinking("正在为$day 查找$genre 电影…"))
            val args = AgentDiscovery.parse(slot, recommendation = true)
            if ((args["limit"].agentInt ?: 1) != 1 || args["mediaType"].agentString == "tv") {
                return finish("目前每个时段可安排一部电影，请确认各天的要求。")
            }
            val result = executeToolStep("recommend_media", JsonObject(args - "preference").agentWith(
                "genre" to genre, "mediaType" to "movie", "limit" to 12,
            ), state, cancelToken)
            if (!result.success) return finish(result.summary)
            val card = result.resultItems.firstOrNull { item ->
                !item.mediaId.isNullOrBlank() && selected.none { it.mediaId == item.mediaId }
            } ?: return finish("$day 暂时没有符合条件且不重复的$genre 电影。请调整这一天的要求，尚未生成片单。")
            selected += card
            rows += "$day · $genre · 《${card.title}》"
        }
        val reply = rows.joinToString("\n")
        val name = task.name ?: return finish(reply)
        if (isCancelled(cancelToken)) return
        val result = executeToolStep("propose_smart_collection", AgentJson.obj(
            "collectionName" to name, "mediaIds" to selected.map { it.mediaId }, "query" to reply,
        ), state, cancelToken)
        if (!result.success || result.plan == null) return finish(result.summary)
        finish("$reply\n片单「$name」等待你审批后创建。", result.plan)
    }

    private suspend fun FlowCollector<AgentEvent>.runCuration(
        task: AgentCuration, prompt: String, history: List<AgentModelContextMessage>,
        previousResults: List<AgentResultItem>, cancelToken: AgentCancellationToken?,
    ) {
        val state = TurnState()
        suspend fun finish(text: String, cards: List<AgentResultItem> = emptyList(), plan: AgentPlan? = null) {
            if (isCancelled(cancelToken)) return
            if (plan != null) emit(AgentEvent.PlanProposal(plan))
            emit(AgentEvent.TextDelta(text))
            emit(AgentEvent.TurnComplete(text, state.traces.toList(), cards, plan))
        }
        suspend fun step(name: String, args: JsonObject = AgentJson.emptyObject) =
            executeToolStep(name, args, state, cancelToken)

        if (task.previous && previousResults.none { !it.mediaId.isNullOrBlank() }) {
            return finish("上一条回复没有可选的影片，请先搜索或推荐一组影片。")
        }
        if (task.count != null && task.count !in 1..12) return finish("一次可挑选 1 至 12 部影片。")
        val client = model.takeIf { hasApiKey && !task.copyAll }
        emit(AgentEvent.Thinking(if (task.copyAll) "正在核对上轮片目…" else "正在读取偏好、筛选候选并安排观影顺序…"))
        val memory = if (task.copyAll) null else step("get_watch_memory")
        if (isCancelled(cancelToken)) return
        if (memory?.success == false) return finish(memory.summary)
        val candidates = if (task.previous) {
            val cards = previousResults.filter { !it.mediaId.isNullOrBlank() }.distinctBy { it.mediaId }
            if ((task.filters - "limit").isEmpty()) cards else {
                if (cards.size > 50) return finish("请先将候选缩小到 50 部以内。")
                val matches = step("search_library", task.filters.agentWith(
                    "limit" to 50, "mediaIds" to cards.map { it.mediaId },
                ))
                if (!matches.success || matches.resultItems.isEmpty()) return finish(matches.summary)
                val allowed = matches.resultItems.mapNotNull { it.mediaId }.toSet()
                cards.filter { it.mediaId in allowed }
            }
        } else {
            val result = step("recommend_media", task.filters.agentWith("limit" to if (client == null) task.count ?: 3 else 12))
            if (!result.success || result.resultItems.isEmpty()) return finish(result.summary)
            result.resultItems
        }
        if (isCancelled(cancelToken)) return
        val count = task.count ?: if (task.previous) candidates.size else minOf(3, candidates.size)
        if (candidates.size < count) return finish("只找到 ${candidates.size} 部符合条件的影片。要放宽哪些条件？", candidates)
        val ratingOrder = if (task.previous && !task.copyAll) {
            Regex("评分的?(?:更|最)(低|高)").find(prompt)?.groupValues?.get(1)
        } else null
        if ((client != null || ratingOrder != null) && candidates.size > 12) return finish("请先将候选缩小到 12 部以内。")
        var reason = if (task.previous) "沿用上轮片目顺序。" else "已按本地偏好和评分排序。"
        val evidence = if (client == null && ratingOrder == null) emptyList() else candidates.map { card ->
            if (isCancelled(cancelToken)) return
            val detail = step("get_media_detail", AgentJson.obj("mediaId" to card.mediaId))
            if (!detail.success) return finish(detail.summary)
            detail.output
        }
        if (isCancelled(cancelToken)) return
        val supported = if (task.useTasteEvidence && client != null) {
            val profile = AgentTasteEvidence(requireNotNull(memory).output["savedPreferences"].agentObjectList.map {
                AgentMemoryEntry(it["key"].agentString.orEmpty(), it["content"].agentString.orEmpty(),
                    it["category"].agentString.orEmpty())
            })
            evidence.indices.associateWith { profile.match(evidence[it]["overview"].agentString) }
                .filterValues { it.supported }.takeIf { it.size >= count }
        } else null
        val scope = if (ratingOrder == null) supported?.keys?.toList() ?: candidates.indices.toList() else {
            val ranked = evidence.indices.mapNotNull { index ->
                val score = evidence[index]["rating"].agentDouble ?: return@mapNotNull null
                if (score <= 0 || score > 10 || !score.isFinite()) return@mapNotNull null
                index to if (ratingOrder == "低") score else -score
            }.sortedBy { it.second }.take(count)
            if (ranked.size < count) return finish("有明确评分的影片不足，未生成计划。", candidates)
            reason = "已按评分从${if (ratingOrder == "低") "低到高" else "高到低"}筛选。"
            ranked.map { it.first }
        }
        var selected = scope.take(count).map { candidates[it] }
        if (client != null && ratingOrder == null) {
            val options = scope.mapIndexed { number, index -> AgentCuration.evidence(number + 1, evidence[index]) }
            val request = AgentCuration.request(prompt, history, requireNotNull(memory).output, options, count)
            fun verify(output: AgentModelResponse) = if (output.toolCalls.isNotEmpty()) null
                else AgentCuration.validate(output.text, options.size, count)
            val choice = try {
                val first = client.complete(request)
                if (isCancelled(cancelToken)) return
                verify(first) ?: run {
                    emit(AgentEvent.Thinking("正在复核候选编号与数量…"))
                    val correction = AgentModelMessage(AgentModelRole.USER,
                        "上次格式或数量有误。picks 必须是 $count 个不重复整数，范围 1 至 ${options.size}，reason 为中文字符串。")
                    verify(client.complete(request.copy(messages = request.messages + correction)))
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                return finish("模型暂时不可用，保留候选供你选择，未生成计划。", candidates)
            } ?: return finish("模型返回的片目未通过核对，未生成计划。请从候选中重新选择。", candidates)
            selected = choice.first.map { candidates[scope[it]] }
            if (supported != null) {
                reason = choice.first.joinToString("；") {
                    val index = scope[it]
                    "《${candidates[index].title}》简介匹配：" + supported.getValue(index).hits.take(3).joinToString("、")
                }
            } else reason = choice.second
        }
        if (isCancelled(cancelToken)) return
        val reply = selected.joinToString(" → ") { "《${it.title}》" } + "\n" + reason
        val name = task.name ?: return finish(reply, selected)
        val proposed = step("propose_smart_collection", AgentJson.obj(
            "collectionName" to name, "mediaIds" to selected.map { it.mediaId }, "query" to "已核对的选片结果",
        ))
        if (!proposed.success || proposed.plan == null) return finish(proposed.summary, selected)
        finish("$reply\n「$name」共 ${selected.size} 部，等待你审批后创建。", selected, proposed.plan)
    }


    private suspend fun FlowCollector<AgentEvent>.executeToolStep(
        toolName: String,
        arguments: JsonObject,
        state: TurnState,
        cancelToken: AgentCancellationToken?,
    ): AgentToolOutcome {
        val callId = "call-${System.nanoTime() / 1000}-${state.traces.size}"
        val displayName = AgentToolbox.find(toolName)?.displayName ?: toolName
        val argumentsJson = AgentJson.encode(arguments)
        emit(AgentEvent.ToolCallStart(callId, toolName, displayName, argumentsJson))

        val started = System.nanoTime()
        val outcome = toolbox.invoke(toolName, arguments)
        val durationMs = ((System.nanoTime() - started) / 1_000_000).toInt()

        if (isCancelled(cancelToken)) return outcome

        state.traces += AgentToolTrace(
            id = callId,
            toolName = toolName,
            argumentsJson = argumentsJson,
            outputSummary = outcome.summary,
            durationMs = durationMs,
            succeeded = outcome.success,
        )
        state.resultItems += outcome.resultItems
        emit(
            AgentEvent.ToolCallResult(
                callId = callId,
                toolName = toolName,
                displayName = displayName,
                success = outcome.success,
                summary = outcome.summary,
                durationMs = durationMs,
                resultItems = outcome.resultItems,
            )
        )
        return outcome
    }

    // MARK: 本地回复文案

    private fun formatLocalReply(toolName: String, result: AgentToolOutcome): String {
        if (!result.success) return result.summary
        val out = result.output
        fun int(key: String, source: JsonObject? = null): Int = (source ?: out)[key].agentInt ?: 0

        return when (toolName) {
            "search_library" -> {
                val count = int("count")
                if (count == 0) {
                    "${result.summary}。你可以换个关键词或使用 `/recommend` 查看推荐。"
                } else {
                    "共找到 $count 部相关影片，点击下方海报卡片即可查看详情。"
                }
            }

            "library_overview" -> {
                val stats = out["stats"].agentObject ?: AgentJson.emptyObject
                if (out["scope"].agentString == "stats") {
                    "媒体库概览：共 ${int("totalCount", stats)} 项（电影 ${int("movieCount", stats)} · 剧集 ${int("tvCount", stats)}），" +
                        "收藏 ${int("favoriteCount", stats)} 项，已观看 ${int("watchedCount", stats)} 项。"
                } else {
                    "媒体库只读体检完成（共检查 ${int("totalChecked")} 项）：\n" +
                        "· 确定问题 ${int("confirmedIssueCount")} 项 · 待确认候选 ${int("candidateCount")} 项\n" +
                        "· 电影 ${int("movieCount", stats)} · 剧集 ${int("tvCount", stats)} · 已观看 ${int("watchedCount", stats)}\n" +
                        "本次体检为只读操作，不会修改任何文件。"
                }
            }

            "remember_preference" -> result.summary
            "get_watch_memory" -> {
                val saved = out["savedPreferences"].agentObjectList.take(5).joinToString("\n") {
                    "· ${it["key"].agentString}：${it["content"].agentString}"
                }
                val topGenres = out["topGenres"].agentStringList
                val genreText = if (topGenres.isEmpty()) "暂无明显偏好" else topGenres.take(4).joinToString("、")
                "观看记忆摘要：\n" +
                    "· 正在追看 / 可继续播放：${int("continueWatchingCount")} 部\n" +
                    "· 常看类型：$genreText\n" +
                    (if (saved.isEmpty()) "" else "$saved\n") + "点击下方条目可直接续播。"
            }

            "recommend_media" -> {
                val count = int("count")
                if (count == 0) "${result.summary}。" else "结合你的观看偏好与评分，挑选了 $count 部影片，点击海报可查看详情。"
            }

            "search_dialogue" -> {
                val count = int("count")
                if (count == 0) {
                    "未在已索引字幕中找到匹配对白。若刚导入字幕，可先执行索引维护。"
                } else {
                    "在字幕与场景索引中找到 $count 条匹配记录，点击下方条目可直接跳转播放。"
                }
            }

            "list_collections" -> {
                val count = int("count")
                if (count == 0) {
                    "当前还没有智能合集。你可以对我说“建一个科幻高分合集”来生成创建方案。"
                } else {
                    val lines = out["collections"].agentObjectList.take(8).joinToString("\n") {
                        "· ${it["name"].agentString.orEmpty()}（${it["itemCount"].agentInt ?: 0} 部）"
                    }
                    "当前共有 $count 个智能合集：\n$lines"
                }
            }

            "get_media_detail" -> {
                val title = out["title"].agentString ?: "影片"
                val year = out["year"].agentString.orEmpty()
                val rating = out["rating"].agentString.orEmpty()
                val epCount = int("episodeCount")
                val seasonCount = int("seasonCount")
                val epLabel = if (epCount > 0) " · 共${maxOf(1, seasonCount)}季${epCount}集" else ""
                val header = "《$title》" + (if (year.isEmpty()) "" else " ($year)") +
                    (if (rating.isEmpty()) "" else " · ★ $rating") + epLabel
                val diagnosis = out["playbackDiagnosis"].agentObject
                if (diagnosis != null) {
                    "$header\n已完成 ${diagnosis["targetLabel"].agentString.orEmpty()} 播放兼容性诊断，" +
                        "需关注提示 ${diagnosis["attentionCount"].agentInt ?: 0} 条。"
                } else {
                    "$header\n${out["overview"].agentString.orEmpty().trim()}"
                }
            }

            "play_media" -> result.summary

            "toggle_favorite" -> result.summary

            "list_sources" -> {
                val count = int("count")
                if (count == 0) {
                    "当前尚未配置任何文件或媒体数据源。可前往「资源 → 添加文件源」接入 SMB、WebDAV、OpenList 或 Emby。"
                } else {
                    val lines = out["sources"].agentObjectList.take(8).joinToString("\n") { src ->
                        val name = src["name"].agentString.orEmpty()
                        val label = src["typeLabel"].agentString.orEmpty()
                        val endpoint = src["endpoint"].agentString.orEmpty()
                        val imported = src["importedCount"].agentInt ?: 0
                        val impSuffix = if (imported > 0) "（${imported} 个导入源）" else ""
                        val epText = if (endpoint.isEmpty()) "" else " · `$endpoint`"
                        "· **$name** [$label]$epText$impSuffix"
                    }
                    "当前已接入 $count 个数据源：\n$lines"
                }
            }

            "propose_smart_collection", "propose_fix_metadata", "propose_library_maintenance" -> {
                val plan = result.plan ?: return result.summary
                "已生成可审批计划 **${plan.title}**（涉及 ${plan.preview.size} 项）。\n" +
                    "${plan.description}\n" +
                    "请在下方审批卡片中确认后再执行；在批准前不会改动媒体库或文件。"
            }

            else -> result.summary
        }
    }

    // MARK: 本地意图路由

    data class LocalToolRoute(
        val toolName: String,
        val arguments: JsonObject,
        val customReplyPrefix: String? = null,
    )

    companion object {
        private val NO_FALLBACK_KINDS = setOf(
            AgentErrorKind.AUTH,
            AgentErrorKind.RATE_LIMIT,
            AgentErrorKind.TIMEOUT,
            AgentErrorKind.NOT_CONFIGURED,
            AgentErrorKind.NOT_ENTITLED,
            AgentErrorKind.SERVER,
        )

        private val RETRYABLE_KINDS = setOf(
            AgentErrorKind.NETWORK,
            AgentErrorKind.TIMEOUT,
            AgentErrorKind.SERVER,
            AgentErrorKind.RATE_LIMIT,
        )

        private val regexCache = java.util.concurrent.ConcurrentHashMap<String, Regex>()

        private fun regex(pattern: String, caseInsensitive: Boolean): Regex =
            regexCache.getOrPut(if (caseInsensitive) "i:$pattern" else "s:$pattern") {
                if (caseInsensitive) Regex(pattern, RegexOption.IGNORE_CASE) else Regex(pattern)
            }

        private fun has(pattern: String, text: String, caseInsensitive: Boolean = false): Boolean =
            regex(pattern, caseInsensitive).containsMatchIn(text)

        private fun strip(text: String, pattern: String, caseInsensitive: Boolean = true): String =
            regex(pattern, caseInsensitive).replace(text, "").trim()

        private val quotedName = Regex("""[《「"“](.+?)[》」"”]""")

        fun routeLocalIntent(prompt: String): LocalToolRoute? {
            AgentPreferenceIntent.route(prompt)?.let { return it }
            val lower = prompt.lowercase()

            // 破坏性删除意图：绝不静默删文件，改为只读重复/体检报告
            if (has("""删除|移除|清空|rm\b|delete|remove\s+files?""", lower)) {
                val scope = if (has("重复|duplicate", lower)) "duplicates" else "health"
                return LocalToolRoute(
                    toolName = "library_overview",
                    arguments = AgentJson.obj("scope" to scope),
                    customReplyPrefix = "为保障媒体文件安全，Agent 不会静默删除文件；已为你执行只读检查：",
                )
            }

            // 写操作提案：智能合集
            if (has("建一个|创建.*合集|新建.*合集|生成.*合集|智能合集", lower) && !has("查看|列出|有哪些|list", lower)) {
                val match = quotedName.find(prompt)
                val collectionName = match?.groupValues?.getOrNull(1)?.trim()
                val withoutName = if (match != null) prompt.replaceFirst(match.value, "") else prompt
                val stripped = strip(
                    withoutName,
                    "帮我|用|按|把|建一个|创建|新建|生成|智能合集|合集|名叫|叫做|叫|一下|吧|的",
                    caseInsensitive = false,
                )
                val fallbackQuery = strip(
                    collectionName ?: prompt,
                    """[「」"“”]|精选|合集|片单""",
                    caseInsensitive = false,
                )
                val query = stripped.ifEmpty { fallbackQuery.ifEmpty { prompt } }
                return LocalToolRoute(
                    toolName = "propose_smart_collection",
                    arguments = AgentJson.obj(
                        "collectionName" to (collectionName ?: query.ifEmpty { "智能合集" }),
                        "query" to query,
                    ),
                )
            }

            // 写操作提案：元数据重新匹配
            if (has("重新匹配|修正.*匹配|重新刮削|修复.*元数据|rematch|rescrape", lower)) {
                val query = strip(prompt, "帮我|重新匹配|修正|匹配|重新刮削|刮削|修复|元数据|一下|的|rematch|rescrape")
                return LocalToolRoute("propose_fix_metadata", AgentJson.obj("query" to query))
            }

            // 写操作提案：命名规范 dry-run
            if (has("命名|重命名|文件名|rename", lower)) {
                val query = strip(prompt, "帮我|检查|整理|规范|批量|重命名|命名|文件名|计划|dry.?run|rename|一下|的")
                return LocalToolRoute(
                    "propose_library_maintenance",
                    if (query.isEmpty()) AgentJson.obj("action" to "naming")
                    else AgentJson.obj("action" to "naming", "query" to query),
                )
            }

            // 写操作提案：批量生成字幕
            if (has("字幕|subtitle", lower) && has("生成|批量|补|generate|batch", lower)) {
                val query = strip(prompt, "帮我|批量|生成|补全|补|缺失|没有|字幕|影片|电影|subtitle|batch|generate|一下|的")
                return LocalToolRoute(
                    "propose_library_maintenance",
                    if (query.isEmpty()) AgentJson.obj("action" to "subtitles")
                    else AgentJson.obj("action" to "subtitles", "query" to query),
                )
            }

            // 写操作提案：重建 AI 索引
            if (has("索引|index", lower) && has("重建|修复|重新|rebuild|reindex|repair", lower)) {
                return LocalToolRoute("propose_library_maintenance", AgentJson.obj("action" to "reindex"))
            }

            // 只读/动作：查看已接入数据源 / 网盘 / NAS / OpenList / Emby
            if (has("""(?:查看|列出|有哪些|我的|检查).*(?:片源|数据源|文件源|来源|网盘|nas|webdav|openlist|emby|alist|挂载)""", lower) ||
                has("""^(?:片源|数据源|文件源|来源列表)$""", lower)
            ) {
                return LocalToolRoute("list_sources", AgentJson.emptyObject)
            }

            // 动作：切换收藏 / 加入收藏 / 取消收藏
            val actionText = quotedName.replace(lower, "_")
            val quoted = quotedName.find(prompt)?.groupValues?.getOrNull(1)?.trim().orEmpty()
            if (has("""^(?:请|帮我|\s)*(?:(?:把|将).+?|_)?(?:取消收藏|移出收藏|加入收藏|收藏|unfavorite|favorite)""", actionText) &&
                !has("不要|不用|别|是否|有没有|收藏列表|收藏了|吗|[?？]", actionText)
            ) {
                val wantFavorite = !has("取消收藏|移出收藏|unfavorite", actionText)
                val stripped = strip(prompt, """^(?:帮我|请|把|将|取消收藏|移出收藏|加入收藏|收藏|unfavorite|favorite|一下)+|(?:取消收藏|移出收藏|加入收藏|收藏|一下|吧|[。！!])+$""")
                val targetQuery = quoted.ifEmpty { stripped }
                val args = LinkedHashMap<String, Any?>()
                args["favorite"] = wantFavorite
                if (targetQuery.isNotEmpty()) args["query"] = targetQuery
                return LocalToolRoute("toggle_favorite", AgentJson.wrap(args) as JsonObject)
            }

            // “想看一部科幻片”是选片请求。只有指向具体作品时才走播放。
            if (quoted.isEmpty() && has("^(我想看|想看|看什么)", actionText)) {
                val filters = AgentDiscovery.parse(prompt, recommendation = true)
                if ("preference" !in filters) return LocalToolRoute("recommend_media", filters)
            }

            // 动作：直接播放 / 继续播放指定影片或剧集
            if (has("""^(?:请|帮我|现在|立刻|马上)*(?:播放|从头播放|重新播放|播|放|打开|我想看|想看|看|接着看|继续看|继续播放|play)""", actionText)) {
                if (!has("""卡顿|发灰|无声|没声音|编码|兼容|播放问题""", lower)) {
                    val command = quotedName.replace(prompt, "")
                    val seasonMatch = Regex("""第\s*(\d+)\s*季""").find(command)?.groupValues?.getOrNull(1)
                    val episodeMatch = Regex("""第\s*(\d+)\s*[集话期]""").find(command)?.groupValues?.getOrNull(1)
                    val working = strip(command, """第\s*\d+\s*季|第\s*\d+\s*[集话期]""", caseInsensitive = false)
                    // 未能解析的季集编号不能忽略，否则会意外续播其他集。
                    if (has("""第[^，。 ]+[季集话期]|s\d+e\d+""", working, caseInsensitive = true)) return null
                    val fromStart = has("从头播放|重新播放|from start", actionText)
                    val cleaned = if (quoted.isNotEmpty()) quoted else strip(
                        working,
                        """^(?:请|帮我|现在|立刻|马上)*(?:继续播放|从头播放|重新播放|接着看|继续看|播放|播|放|打开|我想看|想看|看|play)(?:一下)?|(?:一下|吧|[。！!])+$""",
                    )
                    val args = LinkedHashMap<String, Any?>()
                    if (cleaned.isNotEmpty()) args["query"] = cleaned
                    if (seasonMatch != null) args["seasonNumber"] = seasonMatch.toIntOrNull() ?: return null
                    if (episodeMatch != null) args["episodeNumber"] = episodeMatch.toIntOrNull() ?: return null
                    if (fromStart) args["fromStart"] = true
                    return LocalToolRoute("play_media", AgentJson.wrap(args) as JsonObject)
                }
            }

            // 只读：查看智能合集
            if (has("合集|collection", lower)) {
                return LocalToolRoute("list_collections", AgentJson.emptyObject)
            }

            // 只读：观看记忆 / 继续观看 / 观看习惯
            if (has("""观看记忆|记忆|继续观看|继续看|接着看|观看习惯|最近看过|memory|continue\s*watching""", lower)) {
                return LocalToolRoute("get_watch_memory", AgentJson.emptyObject)
            }

            // 只读：推荐观影
            if (has("推荐|今晚看|看什么|片荒|recommend", lower)) {
                return LocalToolRoute("recommend_media", AgentJson.obj("preference" to prompt))
            }

            // 只读：体检 / 统计 / 查重复 / 低画质 / 缺字幕
            if (has("体检|健康度|统计|有多少|重复|低画质|缺字幕|无字幕|audit|health|stats|duplicate", lower)) {
                return LocalToolRoute("library_overview", AgentJson.obj("scope" to parseAuditScope(lower)))
            }

            // 只读：对白 / 场景 / 台词检索
            if (has("对白|台词|场景|哪一幕|说过|dialogue|scene", lower)) {
                val query = strip(prompt, "帮我|找一下|查找|搜索|对白|台词|场景|哪一幕|说过|关于|的|dialogue|scene")
                return LocalToolRoute("search_dialogue", AgentJson.obj("query" to query.ifEmpty { prompt }))
            }

            // 只读：播放兼容性诊断
            if (has("卡顿|发灰|无声|没声音|编码|分辨率|ffprobe|兼容|播放问题", lower)) {
                val query = strip(
                    prompt,
                    "为什么|播放|卡顿|发灰|无声|没声音|检查|一下|编码|分辨率|兼容|问题|的",
                    caseInsensitive = false,
                )
                return LocalToolRoute(
                    "get_media_detail",
                    AgentJson.obj("query" to query.ifEmpty { prompt }, "checkPlayback" to true),
                )
            }

            // 在一次检索中同时保留入库时间、观看状态、类型等条件。
            if (has("""找|搜索|搜一下|查一下|有没有|search|find|最近加入|新加入|新入库|recently\s*added|未看|未观看|没看|unwatched""", lower)) {
                return LocalToolRoute("search_library", AgentDiscovery.parse(prompt))
            }

            return null
        }

        fun parseAuditScope(input: String): String {
            val lower = input.lowercase()
            if (has("重复|duplicate", lower)) return "duplicates"
            if (has("""低画质|480p|720p|low\s*quality""", lower)) return "lowQuality"
            if (has("字幕|subtitle", lower)) return "subtitles"
            if (has("统计|有多少|stats", lower) && !has("体检|健康|health|audit", lower)) return "stats"
            return "health"
        }

        fun dedupeResultItems(items: List<AgentResultItem>): List<AgentResultItem> {
            val seen = HashSet<String>()
            return items.filter { seen.add(it.dedupeKey) }
        }

        private fun chunkText(text: String): List<String> {
            if (text.isEmpty()) return emptyList()
            val chunks = ArrayList<String>()
            var index = 0
            while (index < text.length) {
                var end = minOf(index + 48, text.length)
                // 不在代理对中间切开，避免把一个 emoji / 生僻字拆成两半。
                if (end < text.length && Character.isHighSurrogate(text[end - 1])) end += 1
                chunks += text.substring(index, end)
                index = end
            }
            return chunks
        }

        private const val SYSTEM_INSTRUCTION =
            "你是 Open Filmly 的内置影视库 Agent（Filmly Agent）。\n" +
                "你拥有一组精简正交的本地媒体库工具，请遵循以下原则：\n" +
                "1. 回答简洁、克制、专业，使用简体中文。\n" +
                "2. 优先调用只读工具获取真实媒体库数据后再回答，绝不编造库中不存在的影片或统计数字。\n" +
                "3. 当用户明确要求播放某部影片/剧集、切换收藏状态或查看数据源时，优先调用 `play_media`、`toggle_favorite` 或 `list_sources` 直接响应。\n" +
                "4. 应用会把工具返回的影片结果渲染成可点击海报卡片，不要在正文中重复罗列冗长的影片列表。\n" +
                "5. 涉及批量写操作（创建智能合集、修正元数据、命名规范整理、批量补字幕、重建索引）必须调用对应的 propose_* 工具生成可审批计划，绝不声称已静默执行或删除任何文件。"
    }
}
