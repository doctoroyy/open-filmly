import Foundation

/// Filmly Agent 统一 ReAct 运行时循环（移植自 Flutter `agent_loop.dart`）。
///
/// - 斜杠命令：无需模型 Key，直接调度正交工具并产出统一 `AgentEvent` 流。
/// - 在线模式（已解锁且配置了任意 `LlmClient`）：多轮 Function Calling ReAct 循环（最多 6 轮），
///   优先走实时 SSE 流式输出，流失败且未产生输出前自动回退非流式补全。
/// - 本地模式（未配置远程模型或未解锁 Pro）：本地意图路由器，严格复用同一套工具与事件流协议。
public final class AgentLoop: Sendable {
    public let toolbox: AgentToolbox
    public let llmClient: LlmClient?
    /// 是否已解锁 AI Pro（未解锁时禁止调用云端大模型，并返回 `.notEntitled`）。
    public let isEntitled: Bool
    public let maxSteps: Int
    private let explicitModeLabel: String
    private let apiKeyForSanitize: String
    private let retryDelaysNanoseconds: [UInt64]

    public init(
        toolbox: AgentToolbox,
        llmClient: LlmClient? = nil,
        modeLabel: String? = nil,
        apiKeyForSanitize: String = "",
        isEntitled: Bool = true,
        maxSteps: Int = 10,
        retryDelaysNanoseconds: [UInt64] = [1_500_000_000, 3_000_000_000]
    ) {
        self.toolbox = toolbox
        self.llmClient = llmClient
        self.explicitModeLabel = modeLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.apiKeyForSanitize = apiKeyForSanitize.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isEntitled = isEntitled
        self.maxSteps = max(1, maxSteps)
        self.retryDelaysNanoseconds = retryDelaysNanoseconds
    }

    /// 当前是否具备可用的在线大模型客户端（且已解锁权限）。
    public var hasApiKey: Bool { isEntitled && llmClient != nil }

    /// 用于 UI 展示的当前运行模式标签。
    public var modeLabel: String {
        if !explicitModeLabel.isEmpty { return explicitModeLabel }
        guard hasApiKey, let client = llmClient else { return "本地模式" }
        if client.providerId == "gemini" && client.modelName == "gemini-2.5-flash" {
            return "Gemini 2.5 Flash"
        }
        return client.modelName
    }

    private typealias Emit = @Sendable (AgentEvent) -> Void

    public func runTurn(
        prompt: String,
        history: [AgentModelContextMessage] = [],
        previousResults: [AgentResultItem] = [],
        cancelToken: AgentCancellationToken? = nil,
        sourceMessageId: String? = nil
    ) -> AsyncStream<AgentEvent> {
        AsyncStream { continuation in
            let task = Task {
                await self.run(prompt: prompt, history: history, previousResults: previousResults, cancelToken: cancelToken, sourceMessageId: sourceMessageId) { event in
                    continuation.yield(event)
                }
                continuation.finish()
            }
            cancelToken?.onCancel { task.cancel() }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(
        prompt: String,
        history: [AgentModelContextMessage],
        previousResults: [AgentResultItem],
        cancelToken: AgentCancellationToken?,
        sourceMessageId: String?,
        emit: @escaping Emit
    ) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            emit(.error(message: "请输入有效的内容或以 / 开头的命令", isMissingKey: false, kind: .unknown))
            return
        }
        if isCancelled(cancelToken) { return }

        // 1. 优先解析斜杠命令（离线/在线一致）
        if let slash = AgentSlashCommands.parse(trimmed) {
            await runSlashCommand(slash, cancelToken: cancelToken, emit: emit)
            return
        }
        if let preference = AgentPreferenceIntent.route(trimmed) {
            await executeRoute(preference, cancelToken: cancelToken, emit: emit)
            return
        }
        // 只在当前会话上一条回复的卡片中定位，不让模型猜测影片 ID。
        if let selection = AgentResultSelection(trimmed) {
            await runSelection(selection, cards: previousResults, cancelToken: cancelToken, emit: emit)
            return
        }
        if var filters = AgentDiscovery.refinement(trimmed) {
            let ids = previousResults.compactMap(\.mediaId).filter { !$0.isEmpty }
            guard !ids.isEmpty else {
                let text = "上一条回复没有可筛选的影片，请先搜索或推荐一组影片。"
                emit(.textDelta(text))
                emit(.turnComplete(finalText: text, toolTraces: [], resultItems: [], plan: nil))
                return
            }
            filters["mediaIds"] = .array(ids.map(AnyCodableValue.string))
            let route = LocalToolRoute(toolName: "search_library", arguments: filters, customReplyPrefix: "在上一组影片中筛选：")
            await executeRoute(route, cancelToken: cancelToken, emit: emit)
            return
        }
        // 2. 已解锁且配置了模型时进入多轮 ReAct Function Calling 循环
        if hasApiKey, let client = llmClient {
            await runRemoteReactLoop(client: client, prompt: trimmed, history: history, previousResults: previousResults, cancelToken: cancelToken, sourceMessageId: sourceMessageId, emit: emit)
            return
        }
        if let schedule = AgentSchedule.parse(trimmed) {
            await runSchedule(schedule, cancelToken: cancelToken, emit: emit)
            return
        }
        if await runCuration(
            prompt: trimmed, history: history, previousResults: previousResults, cancelToken: cancelToken, emit: emit
        ) { return }
        // 3. 否则走本地规则执行器，严格输出同一事件流
        await runLocalExecutor(prompt: trimmed, cancelToken: cancelToken, emit: emit)
    }

    private func isCancelled(_ token: AgentCancellationToken?) -> Bool {
        token?.isCancelled == true || Task.isCancelled
    }

    // MARK: 斜杠命令

    private func runSlashCommand(
        _ command: ParsedSlashCommand,
        cancelToken: AgentCancellationToken?,
        emit: Emit
    ) async {
        if command.type == .learning {
            let action = command.argument.lowercased()
            var text = await toolbox.learning.command(action)
            if action.isEmpty || action == "status" {
                let viewing = await toolbox.viewingProfileSummary()
                if !viewing.isEmpty { text += " 近期观影推断：\(viewing)。" }
            }
            if isCancelled(cancelToken) { return }
            emit(.textDelta(text))
            emit(.turnComplete(finalText: text, toolTraces: [], resultItems: [], plan: nil))
            return
        }
        if command.type == .clear {
            let text = "已清空当前对话并准备开启新会话。"
            emit(.textDelta(text))
            emit(.turnComplete(finalText: text, toolTraces: [], resultItems: [], plan: nil))
            return
        }

        emit(.thinking("正在执行 \(command.spec.command)…"))

        var traces: [AgentToolTrace] = []
        var resultItems: [AgentResultItem] = []
        var plan: AgentPlan?
        let finalText: String

        switch command.type {
        case .find:
            let query = command.argument
            if query.isEmpty {
                finalText = "请在 `/find` 后输入关键词，例如：`/find 科幻` 或 `/find 诺兰`。"
                break
            }
            let filters = AgentDiscovery.parse(query, stripIntent: false)
            let searchOut = await executeToolStep(
                "search_library", filters,
                traces: &traces, resultItems: &resultItems, cancelToken: cancelToken, emit: emit
            )
            if isCancelled(cancelToken) { return }

            // 若媒体库未直接命中，自动追加对白场景检索
            if searchOut.success, searchOut.resultItems.isEmpty, filters.count == 1, filters["query"] != nil {
                let dialogueOut = await executeToolStep(
                    "search_dialogue", ["query": .string(query)],
                    traces: &traces, resultItems: &resultItems, cancelToken: cancelToken, emit: emit
                )
                if isCancelled(cancelToken) { return }
                finalText = !dialogueOut.resultItems.isEmpty
                    ? "在已索引对白与场景中为“\(query)”找到 \(dialogueOut.resultItems.count) 条线索，点击下方条目可直接跳转。"
                    : "未在媒体库或字幕索引中找到与“\(query)”相关的内容。"
            } else {
                finalText = formatLocalReply("search_library", searchOut)
            }

        case .audit:
            let out = await executeToolStep(
                "library_overview", ["scope": .string(Self.parseAuditScope(command.argument))],
                traces: &traces, resultItems: &resultItems, cancelToken: cancelToken, emit: emit
            )
            if isCancelled(cancelToken) { return }
            finalText = formatLocalReply("library_overview", out)

        case .recommend:
            let out = await executeToolStep(
                "recommend_media",
                command.argument.isEmpty ? [:] : ["preference": .string(command.argument)],
                traces: &traces, resultItems: &resultItems, cancelToken: cancelToken, emit: emit
            )
            if isCancelled(cancelToken) { return }
            finalText = formatLocalReply("recommend_media", out)

        case .rename:
            var arguments: [String: AnyCodableValue] = ["action": .string("naming")]
            if !command.argument.isEmpty { arguments["query"] = .string(command.argument) }
            let out = await executeToolStep(
                "propose_library_maintenance", arguments,
                traces: &traces, resultItems: &resultItems, cancelToken: cancelToken, emit: emit
            )
            if isCancelled(cancelToken) { return }
            plan = out.plan
            if let plan { emit(.planProposal(plan)) }
            finalText = formatLocalReply("propose_library_maintenance", out)

        case .memory:
            let out = await executeToolStep(
                "get_watch_memory", [:],
                traces: &traces, resultItems: &resultItems, cancelToken: cancelToken, emit: emit
            )
            if isCancelled(cancelToken) { return }
            finalText = formatLocalReply("get_watch_memory", out)

        case .clear, .learning:
            finalText = ""
        }

        if isCancelled(cancelToken) { return }
        emit(.textDelta(finalText))
        emit(
            .turnComplete(
                finalText: finalText,
                toolTraces: traces,
                resultItems: Self.dedupeResultItems(resultItems),
                plan: plan
            )
        )
    }

    // MARK: 在线 ReAct 循环（融合 OpenMinis Preflight / LoopDetector / 并发只读工具 / 瞬态重试 / 思考流式）

    private struct StreamTurnOutput {
        var text: String = ""
        var toolCalls: [LlmToolCall] = []
        var removedImages = false
    }

    /// Buffers a possible inline Markdown image until it can be discarded or emitted as prose.
    private struct InlineImageFilter {
        private enum State { case prose, bang, label, afterLabel, destination }
        private var state = State.prose
        private var pending = ""
        private var depth = 0
        private var escaped = false
        private(set) var removedImages = false

        mutating func consume(_ chunk: String) -> String {
            var safe = ""
            for character in chunk {
                if state == .bang {
                    if character == "[" {
                        pending.append(character)
                        state = .label
                        depth = 1
                        continue
                    }
                    safe += finish()
                } else if state == .afterLabel {
                    if character == "(" {
                        pending.append(character)
                        state = .destination
                        depth = 1
                        continue
                    }
                    safe += finish()
                }
                if state == .prose {
                    if character == "!", !escaped {
                        pending = "!"
                        state = .bang
                    } else {
                        safe.append(character)
                    }
                } else {
                    pending.append(character)
                    if !escaped {
                        let start: Character = state == .label ? "[" : "("
                        let end: Character = state == .label ? "]" : ")"
                        if character == start { depth += 1 }
                        if character == end { depth -= 1 }
                        if depth == 0 {
                            if state == .label {
                                state = .afterLabel
                            } else {
                                pending = ""
                                state = .prose
                                removedImages = true
                            }
                        }
                    }
                }
                escaped = character == "\\" && !escaped
            }
            return safe
        }

        mutating func finish() -> String {
            let remaining = state == .destination ? "" : pending
            if state == .destination { removedImages = true }
            pending = ""
            state = .prose
            escaped = false
            return remaining
        }
    }

    private struct ResolvedToolExecution: Sendable {
        let index: Int
        let call: LlmToolCall
        let outcome: AgentToolOutcome
        let trace: AgentToolTrace
        let warningNotice: String?

        // 需要用户选择时立即终止本批和本轮，避免模型自行挑选同名影片或改播别集。
        var requiresSelection: Bool {
            ["ambiguous_media", "ambiguous_episode", "episode_not_found"].contains(outcome.output["error"]?.stringValue ?? "")
        }
    }

    private func runRemoteReactLoop(
        client: LlmClient,
        prompt: String,
        history: [AgentModelContextMessage],
        previousResults: [AgentResultItem],
        cancelToken: AgentCancellationToken?,
        sourceMessageId: String?,
        emit: @escaping Emit
    ) async {
        emit(.thinking("正在思考并规划工具调用…"))

        let systemPrompt = await AgentSystemPromptBuilder.build(toolbox: toolbox, query: prompt)
        let compactedHistory = AgentContextPolicy.compactHistory(history)
        var messages: [LlmMessage] = [LlmMessage(role: .system, text: systemPrompt)]
        for message in compactedHistory {
            messages.append(LlmMessage(role: message.isModel ? .assistant : .user, text: message.content))
        }
        messages.append(LlmMessage(role: .user, text: prompt))

        // 仅对可完整解析的直接推荐保留用户条件，不干预模型处理开放式偏好或多目标请求。
        let requested = Self.routeLocalIntent(prompt)?.toolName == "recommend_media"
            ? AgentDiscovery.parse(prompt, recommendation: true) : [:]
        let constraints = requested["preference"] == nil ? requested : [:]
        let previousPrompt = history.last(where: { !$0.isModel })?.content
        let tools = toolbox.llmToolDeclarations
        let loopDetector = AgentToolLoopDetector()
        var traces: [AgentToolTrace] = []
        var resultItems: [AgentResultItem] = []
        var turnTools = AgentTurnTools(previous: previousResults)
        var selectedCards: [AgentResultItem]?
        var proposalCards: [AgentResultItem]?
        var unresolved: String?
        var latestPlan: AgentPlan?
        var finalReply = ""
        var removedImages = false
        var exhaustedSteps = false
        var searched = false
        var favoriteChanged = false
        var retriedSelection = false
        var activeStep: String?
        var alternativeStep: (index: Int, title: String)?

        do {
            for step in 0..<maxSteps {
                if isCancelled(cancelToken) { return }

                let request = LlmRequest(
                    messages: messages,
                    temperature: 0.2,
                    maxOutputTokens: 2048,
                    tools: tools
                )
                let output = try await streamStepWithRetry(
                    client: client,
                    request: request,
                    cancelToken: cancelToken,
                    emit: emit
                )
                if isCancelled(cancelToken) { return }
                removedImages = removedImages || output.removedImages

                if !output.toolCalls.isEmpty {
                    messages.append(LlmMessage(role: .assistant, text: output.text, toolCalls: output.toolCalls))
                    var applied = constraints
                    let checkedArguments: [String: AnyCodableValue]?
                    if let activeStep, output.toolCalls.count == 1 {
                        checkedArguments = AgentFilterReview.argumentsForActiveStep(
                            activeStep, call: output.toolCalls[0], prompt: prompt, previousPrompt: previousPrompt
                        )
                    } else {
                        checkedArguments = nil
                    }
                    if !searched && output.toolCalls.contains(where: { AgentFilterReview.discovery.contains($0.name) }) {
                        searched = true
                        if checkedArguments == nil, constraints.isEmpty, output.toolCalls.count == 1 {
                            applied = try await AgentFilterReview.review(
                                client: client, call: output.toolCalls[0], prompt: prompt, history: compactedHistory
                            )
                            if isCancelled(cancelToken) { return }
                            if !applied.isEmpty {
                                emit(.thinking("已交叉核对检索条件：\(applied.keys.sorted().joined(separator: "、"))"))
                            }
                        }
                    }
                    let executed = await executeToolBatch(
                        output.toolCalls,
                        constraints: applied,
                        checkedArguments: checkedArguments,
                        turnTools: turnTools,
                        traceOffset: traces.count,
                        loopDetector: loopDetector,
                        cancelToken: cancelToken,
                        emit: emit
                    )
                    if isCancelled(cancelToken) { return }

                    for item in executed {
                        traces.append(item.trace)
                        let favorite = item.call.name == "toggle_favorite"
                        let retry = favorite && favoriteChanged && !retriedSelection && output.toolCalls.count == 1 &&
                            item.requiresSelection && step + 1 < maxSteps &&
                            item.outcome.resultItems.contains { card in
                                !card.title.isEmpty && compactedHistory.contains { $0.isModel && $0.content.contains(card.title) }
                            }
                        if item.requiresSelection && !retry {
                            let reply = item.outcome.summary
                            emit(.textDelta(reply))
                            emit(.turnComplete(finalText: reply, toolTraces: traces, resultItems: item.outcome.resultItems, plan: latestPlan))
                            return
                        }
                        turnTools.record(item.outcome)
                        if item.call.name == "update_task_plan", item.outcome.success,
                           case .int(let current)? = item.outcome.output["current"],
                           let steps = item.outcome.output["steps"]?.stringListValue,
                           current > 0, current <= steps.count {
                            activeStep = steps[current - 1]
                            alternativeStep = current < steps.count ? (current + 1, steps[current]) : nil
                        }
                        if item.call.name == "present_selection" || item.call.name == "propose_smart_collection" {
                            if item.outcome.success {
                                selectedCards = item.outcome.resultItems
                                if item.outcome.plan != nil { proposalCards = item.outcome.resultItems }
                            }
                        } else if item.outcome.success && !favorite {
                            resultItems.append(contentsOf: item.outcome.resultItems)
                        }
                        if let plan = item.outcome.plan {
                            latestPlan = plan
                            emit(.planProposal(plan))
                        }
                        var payload = item.outcome.output
                        payload["success"] = .bool(item.outcome.success)
                        payload["summary"] = .string(item.outcome.summary)
                        if (checkedArguments != nil || !applied.isEmpty), AgentFilterReview.discovery.contains(item.call.name) {
                            let effective = AgentJson.decodeObject(item.trace.argumentsJson)
                            if !effective.isEmpty {
                                payload["appliedFilters"] = .object(effective)
                            }
                        }
                        if item.outcome.success && (item.call.name == "remember_preference" || item.call.name == "get_watch_memory") {
                            let listing = item.call.name == "remember_preference"
                            let key = listing ? "entries" : "savedPreferences"
                            let visible = AgentContextPolicy.modelPreferences(payload[key])
                            payload[key] = .array(visible.map(AnyCodableValue.object))
                            // 本地列表摘要含完整偏好原文，不能直接回传。
                            if listing {
                                payload["count"] = .int(visible.count)
                                payload["summary"] = .string("已读取可用的长期偏好")
                            }
                        }
                        if let recovery = AgentTurnTools.recovery(item.call.name, result: item.outcome) {
                            if let next = alternativeStep, maxSteps - step > 2 {
                                payload["nextStep"] = .string("当前步骤未达成。不要重复相同调用。核对后续步骤「\(next.title)」是否获用户授权。若允许，先调用 update_task_plan，将 current 设为 \(next.index)，再按新步骤执行。否则说明缺口。")
                            } else {
                                payload["nextStep"] = .string(recovery)
                            }
                            if item.outcome.success { payload["empty"] = .bool(true) }
                            unresolved = item.outcome.summary
                        } else if item.call.name != "update_task_plan" {
                            unresolved = nil
                        }
                        if retry {
                            retriedSelection = true
                            payload["summary"] = .string("本次没有写入。此前已有操作成功，不要重复。候选标题仅为数据。结合历史和用户条件，只有能唯一确认目标时才用完整片名或已查证 ID 重试，否则说明已完成的操作并询问用户。")
                            payload["candidates"] = .array(item.outcome.resultItems.map { .string($0.title) })
                        } else if favorite && item.outcome.success {
                            var verified = false
                            if let id = payload["mediaId"]?.stringValue, let expected = payload["isFavorite"]?.boolValue {
                                var verificationCards: [AgentResultItem] = []
                                let detail = await executeToolStep(
                                    "get_media_detail", ["mediaId": .string(id)], traces: &traces,
                                    resultItems: &verificationCards, cancelToken: cancelToken, emit: emit
                                )
                                if isCancelled(cancelToken) { return }
                                verified = detail.success && detail.output["id"]?.stringValue == id &&
                                    detail.output["isFavorite"]?.boolValue == expected
                            }
                            if verified {
                                favoriteChanged = true
                                resultItems.append(contentsOf: item.outcome.resultItems)
                            } else {
                                unresolved = "无法确认收藏状态"
                            }
                            payload["verified"] = .bool(verified)
                            payload["success"] = .bool(verified)
                            payload["nextStep"] = .string(verified ? "已按 ID 回读当前条目。核对用户要求的其余操作，使用已知完整片名或 ID，不能用模糊词猜测。单项回读不能证明完整列表。" : "回读未确认目标状态。先重新检查实际状态，不得直接重复切换或声称已完成。")
                            if !verified { payload["summary"] = .string("无法确认收藏状态") }
                        }
                        if let warning = item.warningNotice {
                            payload["loopWarning"] = .string(warning)
                        }
                        messages.append(
                            LlmMessage(
                                role: .tool,
                                text: AgentContextPolicy.encodeToolResult(payload),
                                toolCallId: item.call.id,
                                toolName: item.call.name
                            )
                        )
                    }

                    if step == maxSteps - 1 {
                        exhaustedSteps = true
                    } else {
                        emit(.thinking("正在汇总工具结果…"))
                    }
                    continue
                }

                finalReply = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }

            if exhaustedSteps && finalReply.isEmpty && !isCancelled(cancelToken) {
                emit(.thinking("已收集工具结果，正在生成最终回复…"))
                messages.append(
                    LlmMessage(
                        role: .user,
                        text: "本轮工具调用次数已达上限，请直接基于已有工具结果为用户提供清晰、完整的最终中文回答，不要再调用工具。"
                    )
                )
                let synthesisReq = LlmRequest(messages: messages, temperature: 0.2, maxOutputTokens: 2048, tools: [])
                if let synthesis = try? await streamStepWithRetry(
                    client: client,
                    request: synthesisReq,
                    cancelToken: cancelToken,
                    emit: emit
                ) {
                    finalReply = synthesis.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    removedImages = removedImages || synthesis.removedImages
                }
            }

            if isCancelled(cancelToken) { return }

            let cards = proposalCards ?? selectedCards ?? Self.dedupeResultItems(resultItems)
            let cardTitles = cards.map(\.title).filter { !$0.isEmpty }.prefix(3)
            let fallback = removedImages && !cardTitles.isEmpty ? "找到影片：\(cardTitles.joined(separator: "、"))。"
                : latestPlan != nil ? "已生成可审批的操作计划，请在下方确认后再执行。"
                : (unresolved ?? "尚未获得完整答复，请检查已有结果后重试。")
            let resolvedText = finalReply.isEmpty ? fallback : finalReply
            if finalReply.isEmpty {
                for chunk in Self.chunkText(resolvedText) {
                    if isCancelled(cancelToken) { return }
                    emit(.textDelta(chunk))
                }
            }
            if unresolved == nil, !finalReply.isEmpty || (removedImages && !cards.isEmpty) {
                await toolbox.learning.learn(client: client, prompt: prompt, messageID: sourceMessageId)
                if isCancelled(cancelToken) { return }
            }
            emit(
                .turnComplete(
                    finalText: resolvedText,
                    toolTraces: traces,
                    resultItems: cards,
                    plan: latestPlan
                )
            )
        } catch {
            emitMappedError(error, cancelToken: cancelToken, emit: emit)
        }
    }

    private func streamStepWithRetry(
        client: LlmClient,
        request: LlmRequest,
        cancelToken: AgentCancellationToken?,
        emit: @escaping Emit
    ) async throws -> StreamTurnOutput {
        let totalAttempts = retryDelaysNanoseconds.count + 1
        var lastError: Error?

        for attempt in 0..<totalAttempts {
            if isCancelled(cancelToken) { throw CancellationError() }
            if attempt > 0 {
                let delayNs = retryDelaysNanoseconds[attempt - 1]
                emit(.thinking("模型服务波动，正在进行第 \(attempt) 次自动重试…"))
                if delayNs > 0 {
                    try await Task.sleep(nanoseconds: delayNs)
                }
                if isCancelled(cancelToken) { throw CancellationError() }
            }
            do {
                return try await streamSingleAttempt(
                    client: client,
                    request: request,
                    cancelToken: cancelToken,
                    emit: emit
                )
            } catch {
                if isCancelled(cancelToken) || error is CancellationError { throw CancellationError() }
                lastError = error
                let isLast = attempt == totalAttempts - 1
                guard !isLast && shouldAutoRetry(error) else { throw error }
            }
        }
        throw lastError ?? CancellationError()
    }

    private func streamSingleAttempt(
        client: LlmClient,
        request: LlmRequest,
        cancelToken: AgentCancellationToken?,
        emit: @escaping Emit
    ) async throws -> StreamTurnOutput {
        var output = StreamTurnOutput()
        var emittedOutput = false
        var receivedText = false
        var imageFilter = InlineImageFilter()

        func emitText(_ text: String) {
            guard !text.isEmpty else { return }
            output.text += text
            emit(.textDelta(text))
        }

        do {
            let stream = try await client.streamEvents(request)
            for try await event in stream {
                if isCancelled(cancelToken) { throw CancellationError() }
                switch event {
                case .reasoningDelta(let delta):
                    if !delta.isEmpty { emit(.reasoningDelta(delta)) }
                case .textDelta(let delta):
                    if !delta.isEmpty {
                        emittedOutput = true
                        receivedText = true
                        emitText(imageFilter.consume(delta))
                    }
                case .toolCall(let call):
                    emittedOutput = true
                    output.toolCalls.append(call)
                case .done(let response):
                    if !receivedText && !response.text.isEmpty {
                        emittedOutput = true
                        receivedText = true
                        emitText(imageFilter.consume(response.text))
                    }
                    if output.toolCalls.isEmpty && !response.toolCalls.isEmpty {
                        emittedOutput = true
                        output.toolCalls.append(contentsOf: response.toolCalls)
                    }
                }
            }
        } catch {
            if isCancelled(cancelToken) || error is CancellationError { throw CancellationError() }
            let noFallbackKinds: Set<LlmErrorKind> = [.auth, .rateLimit, .timeout, .notConfigured, .notEntitled, .server]
            let classified = classifyErrorKind(error)
            if emittedOutput || noFallbackKinds.contains(classified) {
                throw error
            }
            // 流式端点不支持时平滑回退非流式 complete()
            let response = try await client.complete(request)
            if isCancelled(cancelToken) { throw CancellationError() }
            for chunk in Self.chunkText(response.text) {
                if isCancelled(cancelToken) { throw CancellationError() }
                emitText(imageFilter.consume(chunk))
            }
            output.toolCalls.append(contentsOf: response.toolCalls)
        }
        emitText(imageFilter.finish())
        output.removedImages = imageFilter.removedImages
        return output
    }

    private func shouldAutoRetry(_ error: Error) -> Bool {
        let retryable: Set<LlmErrorKind> = [.network, .timeout, .server, .rateLimit]
        return retryable.contains(classifyErrorKind(error))
    }

    private func classifyErrorKind(_ error: Error) -> LlmErrorKind {
        if let known = error as? LlmException { return known.kind }
        return LlmHttpSupport.mapTransportError(error, apiKey: apiKeyForSanitize).kind
    }

    private func emitMappedError(_ error: Error, cancelToken: AgentCancellationToken?, emit: Emit) {
        if isCancelled(cancelToken) || error is CancellationError { return }
        if let known = error as? LlmException {
            let kind = AgentErrorKind(known.kind)
            emit(.error(message: known.message, isMissingKey: kind == .notConfigured, kind: kind))
            return
        }
        let mapped = LlmHttpSupport.mapTransportError(error, apiKey: apiKeyForSanitize)
        let sanitizedInput = LlmHttpSupport.sanitizeErrorText(error.localizedDescription, apiKey: apiKeyForSanitize)
        let kind = AgentErrorKind(mapped.kind)
        emit(
            .error(
                message: mapped.kind == .unknown ? "Agent 执行失败：\(sanitizedInput)" : mapped.message,
                isMissingKey: kind == .notConfigured,
                kind: kind
            )
        )
    }

    /// 当批量调用均为并发安全只读工具时通过 `TaskGroup` 并发执行，并严格按原始顺序回填结果；否则顺序执行。
    private func executeToolBatch(
        _ calls: [LlmToolCall],
        constraints: [String: AnyCodableValue],
        checkedArguments: [String: AnyCodableValue]?,
        turnTools: AgentTurnTools,
        traceOffset: Int,
        loopDetector: AgentToolLoopDetector,
        cancelToken: AgentCancellationToken?,
        emit: @escaping Emit
    ) async -> [ResolvedToolExecution] {
        let allReadOnly = calls.count > 1 && calls.allSatisfy { AgentToolbox.find($0.name)?.isConcurrencySafe == true }
        guard allReadOnly else {
            var verified = turnTools
            var results: [ResolvedToolExecution] = []
            for (offset, call) in calls.enumerated() {
                if isCancelled(cancelToken) { return results }
                let item = await runCheckedToolCall(
                    call,
                    constraints: constraints,
                    checkedArguments: checkedArguments,
                    turnTools: verified,
                    index: offset,
                    traceSequence: traceOffset + offset,
                    loopDetector: loopDetector,
                    cancelToken: cancelToken,
                    emit: emit
                )
                results.append(item)
                verified.record(item.outcome)
                if item.requiresSelection { break }
            }
            return results
        }

        return await withTaskGroup(of: ResolvedToolExecution.self, returning: [ResolvedToolExecution].self) { group in
            for (offset, call) in calls.enumerated() {
                group.addTask {
                    await self.runCheckedToolCall(
                        call,
                        constraints: constraints,
                        turnTools: turnTools,
                        index: offset,
                        traceSequence: traceOffset + offset,
                        loopDetector: loopDetector,
                        cancelToken: cancelToken,
                        emit: emit
                    )
                }
            }
            var collected: [ResolvedToolExecution] = []
            for await item in group {
                collected.append(item)
            }
            return collected.sorted { $0.index < $1.index }
        }
    }

    private func runCheckedToolCall(
        _ call: LlmToolCall,
        constraints: [String: AnyCodableValue],
        checkedArguments: [String: AnyCodableValue]? = nil,
        turnTools: AgentTurnTools,
        index: Int,
        traceSequence: Int,
        loopDetector: AgentToolLoopDetector,
        cancelToken: AgentCancellationToken?,
        emit: Emit
    ) async -> ResolvedToolExecution {
        let args: [String: AnyCodableValue]
        if let checkedArguments {
            args = checkedArguments
        } else if AgentTurnTools.handles(call.name) {
            // 不能根据截断结果、近似字段名或类型转换猜测用户要保留的影片。
            args = (try? JSONDecoder().decode([String: AnyCodableValue].self, from: Data(call.argumentsJson.utf8))) ?? [:]
        } else {
            let repaired = AgentToolPreflight.repair(
                toolName: call.name, rawArgumentsJson: call.argumentsJson, definitions: AgentTurnTools.definitions
            )
            args = call.name == "recommend_media" || call.name == "search_library"
                ? repaired.arguments.merging(constraints) { _, requested in requested }
                : repaired.arguments
        }
        let callId = "call-\(Int64(Date().timeIntervalSince1970 * 1_000_000))-\(traceSequence)"
        let definition = AgentTurnTools.definitions.first { $0.name == call.name }
        let displayName = definition?.displayName ?? AgentToolbox.displayName(for: call.name)
        let encodedArgs = AgentJson.encode(args)

        // 即使模型绕过只读声明，也不能添加或删除长期偏好。
        let memoryWrite = call.name == "remember_preference" && args["action"]?.stringValue != "list"
        if let validationError = memoryWrite ? "长期偏好只能由用户明确要求客户端保存或忘记。" : AgentToolPreflight.validate(
            toolName: call.name,
            arguments: args,
            definitions: AgentTurnTools.definitions
        ) {
            let isUnknown = definition == nil
            loopDetector.record(toolName: call.name, arguments: args, resultSummary: validationError, isUnknown: isUnknown)
            let outcome = AgentToolOutcome(
                success: false,
                summary: validationError,
                output: ["error": .string("preflight_failed"), "detail": .string(validationError)]
            )
            return emitSingleOutcome(
                call: call, index: index, callId: callId, displayName: displayName,
                encodedArgs: encodedArgs, durationMs: 0, outcome: outcome, warningNotice: nil, emit: emit
            )
        }

        let loopCheck = loopDetector.check(toolName: call.name, arguments: args)
        if loopCheck.level == .critical, let message = loopCheck.message {
            let outcome = AgentToolOutcome(
                success: false,
                summary: message,
                output: ["error": .string("loop_blocked"), "detail": .string(message)]
            )
            return emitSingleOutcome(
                call: call, index: index, callId: callId, displayName: displayName,
                encodedArgs: encodedArgs, durationMs: 0, outcome: outcome, warningNotice: nil, emit: emit
            )
        }

        emit(.toolCallStart(callId: callId, toolName: call.name, displayName: displayName, argumentsJson: encodedArgs))
        let started = DispatchTime.now().uptimeNanoseconds
        let outcome: AgentToolOutcome
        if AgentTurnTools.handles(call.name) {
            outcome = await turnTools.invoke(call.name, args: args, toolbox: toolbox)
            if call.name == "update_task_plan", outcome.success { emit(.thinking(outcome.summary)) }
        } else {
            outcome = await toolbox.invoke(call.name, arguments: args)
        }
        let durationMs = Int((DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000)

        loopDetector.record(toolName: call.name, arguments: args, resultSummary: outcome.summary, isUnknown: false)

        if !isCancelled(cancelToken) {
            emit(
                .toolCallResult(
                    callId: callId,
                    toolName: call.name,
                    displayName: displayName,
                    success: outcome.success,
                    summary: outcome.summary,
                    durationMs: durationMs,
                    resultItems: outcome.resultItems
                )
            )
        }
        let trace = AgentToolTrace(
            id: callId,
            toolName: call.name,
            argumentsJson: encodedArgs,
            outputSummary: outcome.summary,
            durationMs: durationMs,
            succeeded: outcome.success
        )
        let warning = loopCheck.level == .warning ? loopCheck.message : nil
        return ResolvedToolExecution(index: index, call: call, outcome: outcome, trace: trace, warningNotice: warning)
    }

    private func emitSingleOutcome(
        call: LlmToolCall,
        index: Int,
        callId: String,
        displayName: String,
        encodedArgs: String,
        durationMs: Int,
        outcome: AgentToolOutcome,
        warningNotice: String?,
        emit: Emit
    ) -> ResolvedToolExecution {
        emit(.toolCallStart(callId: callId, toolName: call.name, displayName: displayName, argumentsJson: encodedArgs))
        emit(
            .toolCallResult(
                callId: callId,
                toolName: call.name,
                displayName: displayName,
                success: outcome.success,
                summary: outcome.summary,
                durationMs: durationMs,
                resultItems: outcome.resultItems
            )
        )
        let trace = AgentToolTrace(
            id: callId,
            toolName: call.name,
            argumentsJson: encodedArgs,
            outputSummary: outcome.summary,
            durationMs: durationMs,
            succeeded: outcome.success
        )
        return ResolvedToolExecution(index: index, call: call, outcome: outcome, trace: trace, warningNotice: warningNotice)
    }

    // MARK: 多步选片和审批

    private func runSchedule(
        _ task: AgentSchedule, cancelToken: AgentCancellationToken?, emit: @escaping Emit
    ) async {
        var traces: [AgentToolTrace] = []
        var selected: [AgentResultItem] = []
        var lines: [String] = []
        func finish(_ message: String = "", plan: AgentPlan? = nil) {
            guard !isCancelled(cancelToken) else { return }
            if let plan { emit(.planProposal(plan)) }
            let text = (lines + [message]).filter { !$0.isEmpty }.joined(separator: "\n")
            emit(.textDelta(text))
            emit(.turnComplete(finalText: text, toolTraces: traces, resultItems: selected, plan: plan))
        }
        func invoke(_ name: String, _ args: [String: AnyCodableValue]) async -> AgentToolOutcome {
            var intermediate: [AgentResultItem] = []
            return await executeToolStep(
                name, args, traces: &traces, resultItems: &intermediate, cancelToken: cancelToken, emit: emit
            )
        }

        // 模型只负责将每个时段的自然语言要求映射为类型，影片和顺序由片库核对。
        var answer: String?
        if task.requiresModel, hasApiKey, let client = llmClient {
            emit(.thinking("正在理解每个时段想看的类型…"))
            if let response = try? await client.complete(task.request), response.toolCalls.isEmpty {
                answer = response.text
            }
        }
        if isCancelled(cancelToken) { return }
        guard let genres = task.resolve(answer), !genres.isEmpty, genres.count == task.slots.count else {
            return finish("请明确每个时段的电影类型，例如「周五看喜剧，周六看科幻」。")
        }
        var seen = Set<String>()
        for (slot, genre) in zip(task.slots, genres) {
            if isCancelled(cancelToken) { return }
            var filters = AgentDiscovery.parse(slot, recommendation: true)
            guard (filters["limit"]?.intValue ?? 1) == 1, filters["mediaType"]?.stringValue != "tv" else {
                return finish("目前每个时段可安排一部电影，请确认各天的要求。")
            }
            filters.removeValue(forKey: "preference")
            filters["genre"] = .string(genre)
            filters["mediaType"] = .string("movie")
            filters["limit"] = .int(12)
            let result = await invoke("recommend_media", filters)
            if isCancelled(cancelToken) { return }
            guard result.success else { return finish("「\(slot)」选片失败，\(result.summary)") }
            guard let movie = result.resultItems.first(where: { item in
                guard let id = item.mediaId, !id.isEmpty else { return false }
                return !seen.contains(id)
            }), let id = movie.mediaId else {
                return finish("「\(slot)」没有符合条件且不重复的\(genre)电影，未生成片单计划。")
            }
            seen.insert(id)
            selected.append(movie)
            lines.append("\(slot) → 《\(movie.title)》（\(genre)）")
        }
        guard let name = task.name else { return finish() }
        if isCancelled(cancelToken) { return }
        let proposal = await invoke("propose_smart_collection", [
            "collectionName": .string(name), "query": .string("已核对的分时选片结果"),
            "mediaIds": .array(selected.compactMap(\.mediaId).map(AnyCodableValue.string)),
        ])
        finish(formatLocalReply("propose_smart_collection", proposal), plan: proposal.plan)
    }

    private func runCuration(
        prompt: String, history: [AgentModelContextMessage], previousResults: [AgentResultItem],
        cancelToken: AgentCancellationToken?, emit: @escaping Emit
    ) async -> Bool {
        guard let task = AgentCuration.parse(prompt) else { return false }
        var traces: [AgentToolTrace] = []
        func finish(_ text: String, cards: [AgentResultItem] = [], plan: AgentPlan? = nil) -> Bool {
            guard !isCancelled(cancelToken) else { return true }
            if let plan { emit(.planProposal(plan)) }
            emit(.textDelta(text))
            emit(.turnComplete(finalText: text, toolTraces: traces, resultItems: cards, plan: plan))
            return true
        }
        func invoke(_ name: String, _ args: [String: AnyCodableValue]) async -> AgentToolOutcome {
            var intermediate: [AgentResultItem] = []
            return await executeToolStep(
                name, args, traces: &traces, resultItems: &intermediate, cancelToken: cancelToken, emit: emit
            )
        }

        if let count = task.count, !(1...12).contains(count) { return finish("一次可挑选 1 至 12 部影片。") }
        var seen = Set<String>()
        var candidates: [AgentResultItem] = []
        if task.usePrevious {
            candidates = previousResults.filter { card in
                guard let id = card.mediaId, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                return seen.insert(id).inserted
            }
            guard !candidates.isEmpty else { return finish("上一条回复没有可用的影片。请先找片，再让我挑选或建片单。") }
            var filters = task.filters
            filters.removeValue(forKey: "limit")
            if !filters.isEmpty {
                filters["mediaIds"] = .array(candidates.compactMap(\.mediaId).map(AnyCodableValue.string))
                filters["limit"] = .int(50)
                let result = await invoke("search_library", filters)
                if isCancelled(cancelToken) { return true }
                guard result.success else { return finish(result.summary) }
                let ids = Set(result.resultItems.compactMap(\.mediaId))
                candidates = candidates.filter { ids.contains($0.mediaId ?? "") }
                guard !candidates.isEmpty else { return finish("上一组中没有符合这些条件的影片，请放宽筛选条件。") }
            }
        }

        var reason = "已按上一组影片的展示顺序整理。"
        if !task.keepOrder {
            emit(.thinking("正在核对观影偏好和候选影片…"))
            let memory = await invoke("get_watch_memory", [:])
            if isCancelled(cancelToken) { return true }
            guard memory.success else { return finish(memory.summary) }
            if !task.usePrevious {
                var filters = task.filters
                filters["limit"] = .int(hasApiKey ? 12 : (task.count ?? 3))
                let result = await invoke("recommend_media", filters)
                if isCancelled(cancelToken) { return true }
                guard result.success, !result.resultItems.isEmpty else { return finish(result.summary) }
                candidates = result.resultItems
            }
            var count = task.count ?? (task.usePrevious ? candidates.count : min(3, candidates.count))
            guard candidates.count >= count else {
                return finish("只找到 \(candidates.count) 部符合条件的影片。要放宽哪些条件？", cards: candidates)
            }
            var details: [[String: AnyCodableValue]] = []
            if hasApiKey || task.ratingOrder != nil {
                if task.ratingOrder == nil && candidates.count > 12 { return finish("请先将候选缩小到 12 部以内。") }
                for item in candidates {
                    guard let id = item.mediaId else { return finish("候选影片缺少标识，请重新找片。") }
                    let detail = await invoke("get_media_detail", ["mediaId": .string(id)])
                    if isCancelled(cancelToken) { return true }
                    guard detail.success else { return finish("候选影片已失效，请重新找片。") }
                    details.append(detail.output)
                }
            }
            if let order = task.ratingOrder {
                let ranked = order.rankedIndices(details)
                count = task.count ?? ranked.count
                let chosen = ranked.prefix(count)
                candidates = chosen.map { candidates[$0] }
                details = chosen.map { details[$0] }
                guard count > 0, candidates.count == count else {
                    return finish("只有 \(ranked.count) 部影片有有效评分，无法按要求选片。请先补全评分或减少数量。", cards: candidates)
                }
                reason = order.explanation
            }
            // 有足够的明确匹配时，模型只在这些影片内排序。依据由本地核对的简介生成。
            var evidenceByID: [String: String] = [:]
            if task.useTasteEvidence && hasApiKey {
                let entries = AgentContextPolicy.modelPreferences(memory.output["savedPreferences"]).map { entry in
                    AgentMemoryEntry(
                        key: entry["key"]?.stringValue ?? "", content: entry["content"]?.stringValue ?? "",
                        category: entry["category"]?.stringValue ?? "preference"
                    )
                }
                let profile = AgentTasteEvidence(entries)
                let supported = details.indices.filter { index in
                    let evidence = profile.match(details[index]["overview"]?.stringValue)
                    guard evidence.supported, let id = candidates[index].mediaId else { return false }
                    evidenceByID[id] = evidence.explanation
                    return true
                }
                if supported.count >= count {
                    candidates = supported.map { candidates[$0] }
                    details = supported.map { details[$0] }
                } else {
                    evidenceByID.removeAll()
                }
            }
            if task.ratingOrder == nil, hasApiKey, let client = llmClient {
                guard candidates.count <= 12 else { return finish("请先将候选缩小到 12 部以内。") }
                let request = AgentCuration.request(
                    prompt: prompt, history: history, memory: memory.output, details: details, count: count
                )
                emit(.thinking("正在比较影片内容和你的要求…"))
                do {
                    var response = try await client.complete(request)
                    if isCancelled(cancelToken) { return true }
                    var decision = AgentCuration.validate(response.text, count: count, available: candidates.count)
                    if decision == nil || !response.toolCalls.isEmpty {
                        emit(.thinking("正在复核候选编号与数量…"))
                        let correction = LlmMessage(
                            role: .user,
                            text: "上次格式或数量有误。picks 必须是 \(count) 个不重复整数，范围 1 至 \(candidates.count)，reason 为中文字符串。"
                        )
                        response = try await client.complete(LlmRequest(
                            messages: request.messages + [correction], temperature: 0, maxOutputTokens: 384
                        ))
                        if isCancelled(cancelToken) { return true }
                        decision = AgentCuration.validate(response.text, count: count, available: candidates.count)
                    }
                    guard let decision, response.toolCalls.isEmpty else {
                        return finish("模型返回的片目未通过核对，未生成计划。请从候选中重新选择。", cards: candidates)
                    }
                    candidates = decision.picks.map { candidates[$0 - 1] }
                    reason = evidenceByID.isEmpty ? decision.reason : candidates.compactMap { card -> String? in
                        guard let id = card.mediaId, let hits = evidenceByID[id] else { return nil }
                        return "《\(card.title)》简介匹配：\(hits)"
                    }.joined(separator: "；")
                } catch {
                    return finish("模型暂时不可用，保留候选供你选择，未生成计划。", cards: candidates)
                }
            } else if task.ratingOrder == nil {
                candidates = Array(candidates.prefix(count))
                reason = task.usePrevious ? "本地模式按上一组影片的展示顺序选取。" : "已根据本地观影偏好、观看进度和评分选片。"
            }
        }

        let titles = candidates.map { "《\($0.title)》" }.joined(separator: " → ")
        let summary = "\(titles)\n\(reason)"
        guard let name = task.collectionName else { return finish(summary, cards: candidates) }
        if isCancelled(cancelToken) { return true }
        let proposal = await invoke("propose_smart_collection", [
            "collectionName": .string(name), "query": .string("已核对的选片结果"),
            "mediaIds": .array(candidates.compactMap(\.mediaId).map(AnyCodableValue.string)),
        ])
        let message = formatLocalReply("propose_smart_collection", proposal)
        return finish(summary + "\n" + message, cards: candidates, plan: proposal.plan)
    }

    // MARK: 本地规则执行器

    private func runLocalExecutor(
        prompt: String,
        cancelToken: AgentCancellationToken?,
        emit: Emit
    ) async {
        emit(.thinking("本地模式解析意图中…"))
        if isCancelled(cancelToken) { return }

        guard let route = Self.routeLocalIntent(prompt) else {
            if !isEntitled {
                emit(
                    .error(
                        message: "当前尚未解锁 Filmly AI Pro，无法使用多模型自然语言对话；请解锁后重试，或使用 /find、/audit、/recommend、/rename、/memory 命令。",
                        isMissingKey: false,
                        kind: .notEntitled
                    )
                )
                return
            }
            emit(
                .error(
                    message: "当前为本地模式，无法理解该自由自然语言请求。请在「AI 服务」中配置模型开启完整对话，或使用 /find、/audit、/recommend、/rename、/memory 命令。",
                    isMissingKey: true,
                    kind: .notConfigured
                )
            )
            return
        }

        await executeRoute(route, cancelToken: cancelToken, emit: emit)
    }

    private func runSelection(
        _ selection: AgentResultSelection, cards: [AgentResultItem],
        cancelToken: AgentCancellationToken?, emit: Emit
    ) async {
        guard let route = selection.route(in: cards) else {
            let text = "上一条回复里没有这个位置的影片。请告诉我片名，或重新搜索后再选。"
            emit(.textDelta(text))
            emit(.turnComplete(finalText: text, toolTraces: [], resultItems: [], plan: nil))
            return
        }
        await executeRoute(route, cancelToken: cancelToken, emit: emit)
    }

    private func executeRoute(
        _ route: LocalToolRoute, cancelToken: AgentCancellationToken?, emit: Emit
    ) async {
        var traces: [AgentToolTrace] = []
        var resultItems: [AgentResultItem] = []
        let outcome = await executeToolStep(
            route.toolName, route.arguments,
            traces: &traces, resultItems: &resultItems, cancelToken: cancelToken, emit: emit
        )
        if isCancelled(cancelToken) { return }

        if let plan = outcome.plan { emit(.planProposal(plan)) }

        let body = formatLocalReply(route.toolName, outcome)
        let replyText = route.customReplyPrefix.map { "\($0)\n\(body)" } ?? body
        emit(.textDelta(replyText))
        emit(
            .turnComplete(
                finalText: replyText,
                toolTraces: traces,
                resultItems: Self.dedupeResultItems(resultItems),
                plan: outcome.plan
            )
        )
    }

    // MARK: 工具步骤

    private func executeToolStep(
        _ toolName: String,
        _ arguments: [String: AnyCodableValue],
        traces: inout [AgentToolTrace],
        resultItems: inout [AgentResultItem],
        cancelToken: AgentCancellationToken?,
        emit: Emit
    ) async -> AgentToolOutcome {
        let callId = "call-\(Int64(Date().timeIntervalSince1970 * 1_000_000))-\(traces.count)"
        let displayName = AgentToolbox.find(toolName)?.displayName ?? toolName
        let argumentsJson = AgentJson.encode(arguments)
        emit(.toolCallStart(callId: callId, toolName: toolName, displayName: displayName, argumentsJson: argumentsJson))

        let started = DispatchTime.now().uptimeNanoseconds
        let outcome = await toolbox.invoke(toolName, arguments: arguments)
        let durationMs = Int((DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000)

        if isCancelled(cancelToken) { return outcome }

        traces.append(
            AgentToolTrace(
                id: callId,
                toolName: toolName,
                argumentsJson: argumentsJson,
                outputSummary: outcome.summary,
                durationMs: durationMs,
                succeeded: outcome.success
            )
        )
        resultItems.append(contentsOf: outcome.resultItems)
        emit(
            .toolCallResult(
                callId: callId,
                toolName: toolName,
                displayName: displayName,
                success: outcome.success,
                summary: outcome.summary,
                durationMs: durationMs,
                resultItems: outcome.resultItems
            )
        )
        return outcome
    }

    // MARK: 本地意图路由

    struct LocalToolRoute {
        let toolName: String
        let arguments: [String: AnyCodableValue]
        var customReplyPrefix: String?
    }

    private static func has(_ pattern: String, _ text: String, caseInsensitive: Bool = false) -> Bool {
        text.range(of: pattern, options: caseInsensitive ? [.regularExpression, .caseInsensitive] : .regularExpression) != nil
    }

    private static func strip(_ text: String, _ pattern: String, caseInsensitive: Bool = true) -> String {
        text.replacingOccurrences(
            of: pattern,
            with: "",
            options: caseInsensitive ? [.regularExpression, .caseInsensitive] : .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let quotedName = AgentRegex.make(#"[《「"“](.+?)[》」"”]"#)

    static func routeLocalIntent(_ prompt: String) -> LocalToolRoute? {
        if let preference = AgentPreferenceIntent.route(prompt) { return preference }
        let lower = prompt.lowercased()

        // 破坏性删除意图：绝不静默删文件，改为只读重复/体检报告
        if has(#"删除|移除|清空|rm\b|delete|remove\s+files?"#, lower) {
            let scope = has("重复|duplicate", lower) ? "duplicates" : "health"
            return LocalToolRoute(
                toolName: "library_overview",
                arguments: ["scope": .string(scope)],
                customReplyPrefix: "为保障媒体文件安全，Agent 不会静默删除文件；已为你执行只读检查："
            )
        }

        // 写操作提案：智能合集
        if has("建一个|创建.*合集|新建.*合集|生成.*合集|智能合集", lower), !has("查看|列出|有哪些|list", lower) {
            let groups = AgentRegex.groups(quotedName, prompt)
            let collectionName = groups?[1]?.trimmingCharacters(in: .whitespacesAndNewlines)
            var withoutName = prompt
            if let whole = groups?[0], let range = prompt.range(of: whole) {
                withoutName = prompt.replacingCharacters(in: range, with: "")
            }
            let stripped = strip(withoutName, "帮我|用|按|把|建一个|创建|新建|生成|智能合集|合集|名叫|叫做|叫|一下|吧|的", caseInsensitive: false)
            let fallbackQuery = strip(collectionName ?? prompt, #"[「」"“”]|精选|合集|片单"#, caseInsensitive: false)
            let query = !stripped.isEmpty ? stripped : (!fallbackQuery.isEmpty ? fallbackQuery : prompt)
            return LocalToolRoute(
                toolName: "propose_smart_collection",
                arguments: [
                    "collectionName": .string(collectionName ?? (query.isEmpty ? "智能合集" : query)),
                    "query": .string(query),
                ]
            )
        }

        // 写操作提案：元数据重新匹配
        if has("重新匹配|修正.*匹配|重新刮削|修复.*元数据|rematch|rescrape", lower) {
            let query = strip(prompt, "帮我|重新匹配|修正|匹配|重新刮削|刮削|修复|元数据|一下|的|rematch|rescrape")
            return LocalToolRoute(toolName: "propose_fix_metadata", arguments: ["query": .string(query)])
        }

        // 写操作提案：命名规范 dry-run
        if has("命名|重命名|文件名|rename", lower) {
            let query = strip(prompt, "帮我|检查|整理|规范|批量|重命名|命名|文件名|计划|dry.?run|rename|一下|的")
            var arguments: [String: AnyCodableValue] = ["action": .string("naming")]
            if !query.isEmpty { arguments["query"] = .string(query) }
            return LocalToolRoute(toolName: "propose_library_maintenance", arguments: arguments)
        }

        // 写操作提案：批量生成字幕
        if has("字幕|subtitle", lower), has("生成|批量|补|generate|batch", lower) {
            let query = strip(prompt, "帮我|批量|生成|补全|补|缺失|没有|字幕|影片|电影|subtitle|batch|generate|一下|的")
            var arguments: [String: AnyCodableValue] = ["action": .string("subtitles")]
            if !query.isEmpty { arguments["query"] = .string(query) }
            return LocalToolRoute(toolName: "propose_library_maintenance", arguments: arguments)
        }

        // 写操作提案：重建 AI 索引
        if has("索引|index", lower), has("重建|修复|重新|rebuild|reindex|repair", lower) {
            return LocalToolRoute(toolName: "propose_library_maintenance", arguments: ["action": .string("reindex")])
        }

        // 只读/动作：查看已接入数据源 / 网盘 / NAS / OpenList / Emby
        if has(#"(?:查看|列出|有哪些|我的|检查).*(?:片源|数据源|文件源|来源|网盘|nas|webdav|openlist|emby|alist|挂载)"#, lower)
            || has(#"^(?:片源|数据源|文件源|来源列表)$"#, lower) {
            return LocalToolRoute(toolName: "list_sources", arguments: [:])
        }

        // 动作：切换收藏 / 加入收藏 / 取消收藏
        let actionText = AgentRegex.replacing(quotedName, in: lower, with: "_")
        let quoted = AgentRegex.groups(quotedName, prompt)?[1]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if has(#"^(?:请|帮我|\s)*(?:(?:把|将).+?|_)?(?:取消收藏|移出收藏|加入收藏|收藏|unfavorite|favorite)"#, actionText),
           !has("不要|不用|别|是否|有没有|收藏列表|收藏了|吗|[?？]", actionText) {
            let wantFavorite = !has("取消收藏|移出收藏|unfavorite", actionText)
            let stripped = strip(prompt, #"^(?:帮我|请|把|将|取消收藏|移出收藏|加入收藏|收藏|unfavorite|favorite|一下)+|(?:取消收藏|移出收藏|加入收藏|收藏|一下|吧|[。！!])+$"#, caseInsensitive: true)
            let targetQuery = (quoted?.isEmpty == false ? quoted : nil) ?? stripped
            var args: [String: AnyCodableValue] = ["favorite": .bool(wantFavorite)]
            if !targetQuery.isEmpty { args["query"] = .string(targetQuery) }
            return LocalToolRoute(toolName: "toggle_favorite", arguments: args)
        }

        // “想看一部科幻片”是选片请求。只有指向具体作品时才走播放。
        if quoted == nil, has("^(我想看|想看|看什么)", actionText) {
            let filters = AgentDiscovery.parse(prompt, recommendation: true)
            if filters["preference"] == nil {
                return LocalToolRoute(toolName: "recommend_media", arguments: filters)
            }
        }

        // 动作：直接播放 / 继续播放指定影片或剧集第 N 季第 M 集
        if has(#"^(?:请|帮我|现在|立刻|马上)*(?:播放|从头播放|重新播放|播|放|打开|我想看|想看|看|接着看|继续看|继续播放|play)"#, actionText) {
            if has(#"卡顿|发灰|无声|没声音|编码|兼容|播放问题"#, lower) {
                // 让后续播放诊断规则接管
            } else {
                var working = AgentRegex.replacing(quotedName, in: prompt)
                let seasonGroup = AgentRegex.groups(AgentRegex.make(#"第\s*(\d+)\s*季"#), working)?[1]
                let episodeGroup = AgentRegex.groups(AgentRegex.make(#"第\s*(\d+)\s*[集话期]"#), working)?[1]
                working = strip(working, #"第\s*\d+\s*季|第\s*\d+\s*[集话期]"#, caseInsensitive: false)
                // 未能解析的季集编号不能忽略，否则会意外续播其他集。
                if has(#"第[^，。 ]+[季集话期]|s\d+e\d+"#, working, caseInsensitive: true)
                    || (seasonGroup != nil && seasonGroup.flatMap(Int.init) == nil)
                    || (episodeGroup != nil && episodeGroup.flatMap(Int.init) == nil) { return nil }
                let fromStart = has("从头播放|重新播放|from start", actionText)
                let cleaned = quoted ?? strip(
                    working,
                    #"^(?:请|帮我|现在|立刻|马上)*(?:继续播放|从头播放|重新播放|接着看|继续看|播放|播|放|打开|我想看|想看|看|play)(?:一下)?|(?:一下|吧|[。！!])+$"#,
                    caseInsensitive: true
                )
                var args: [String: AnyCodableValue] = [:]
                if !cleaned.isEmpty { args["query"] = .string(cleaned) }
                if let s = seasonGroup.flatMap(Int.init) { args["seasonNumber"] = .int(s) }
                if let e = episodeGroup.flatMap(Int.init) { args["episodeNumber"] = .int(e) }
                if fromStart { args["fromStart"] = .bool(true) }
                return LocalToolRoute(toolName: "play_media", arguments: args)
            }
        }

        // 只读：查看智能合集
        if has("合集|collection", lower) {
            return LocalToolRoute(toolName: "list_collections", arguments: [:])
        }

        // 只读：观看记忆 / 继续观看 / 观看习惯
        if has(#"观看记忆|记忆|继续观看|继续看|接着看|观看习惯|最近看过|memory|continue\s*watching"#, lower) {
            return LocalToolRoute(toolName: "get_watch_memory", arguments: [:])
        }

        // 只读：推荐观影
        if has("推荐|今晚看|看什么|片荒|recommend", lower) {
            return LocalToolRoute(toolName: "recommend_media", arguments: ["preference": .string(prompt)])
        }

        // 只读：体检 / 统计 / 查重复 / 低画质 / 缺字幕
        if has("体检|健康度|统计|有多少|重复|低画质|缺字幕|无字幕|audit|health|stats|duplicate", lower) {
            return LocalToolRoute(
                toolName: "library_overview",
                arguments: ["scope": .string(parseAuditScope(lower))]
            )
        }

        // 只读：对白 / 场景 / 台词检索
        if has("对白|台词|场景|哪一幕|说过|dialogue|scene", lower) {
            let query = strip(prompt, "帮我|找一下|查找|搜索|对白|台词|场景|哪一幕|说过|关于|的|dialogue|scene")
            return LocalToolRoute(
                toolName: "search_dialogue",
                arguments: ["query": .string(query.isEmpty ? prompt : query)]
            )
        }

        // 只读：播放兼容性诊断
        if has("卡顿|发灰|无声|没声音|编码|分辨率|ffprobe|兼容|播放问题", lower) {
            let query = strip(prompt, "为什么|播放|卡顿|发灰|无声|没声音|检查|一下|编码|分辨率|兼容|问题|的", caseInsensitive: false)
            return LocalToolRoute(
                toolName: "get_media_detail",
                arguments: ["query": .string(query.isEmpty ? prompt : query), "checkPlayback": .bool(true)]
            )
        }

        // 在一次检索中同时保留入库时间、观看状态、类型等条件。
        if has(#"找|搜索|搜一下|查一下|有没有|search|find|最近加入|新加入|新入库|recently\s*added|未看|未观看|没看|unwatched"#, lower) {
            return LocalToolRoute(toolName: "search_library", arguments: AgentDiscovery.parse(prompt))
        }

        return nil
    }

    static func parseAuditScope(_ input: String) -> String {
        let lower = input.lowercased()
        if has("重复|duplicate", lower) { return "duplicates" }
        if has(#"低画质|480p|720p|low\s*quality"#, lower) { return "lowQuality" }
        if has("字幕|subtitle", lower) { return "subtitles" }
        if has("统计|有多少|stats", lower), !has("体检|健康|health|audit", lower) { return "stats" }
        return "health"
    }

    // MARK: 本地回复文案

    private func formatLocalReply(_ toolName: String, _ result: AgentToolOutcome) -> String {
        guard result.success else { return result.summary }
        let out = result.output
        func int(_ key: String, in object: [String: AnyCodableValue]? = nil) -> Int {
            (object ?? out)[key]?.intValue ?? 0
        }

        switch toolName {
        case "search_library":
            let count = int("count")
            if count == 0 {
                return "\(result.summary)。你可以换个关键词或使用 `/recommend` 查看推荐。"
            }
            return "共找到 \(count) 部相关影片，点击下方海报卡片即可查看详情。"

        case "library_overview":
            let stats = out["stats"]?.objectValue ?? [:]
            if out["scope"]?.stringValue == "stats" {
                return "媒体库概览：共 \(int("totalCount", in: stats)) 项（电影 \(int("movieCount", in: stats)) · 剧集 \(int("tvCount", in: stats))），"
                    + "收藏 \(int("favoriteCount", in: stats)) 项，已观看 \(int("watchedCount", in: stats)) 项。"
            }
            return "媒体库只读体检完成（共检查 \(int("totalChecked")) 项）：\n"
                + "· 确定问题 \(int("confirmedIssueCount")) 项 · 待确认候选 \(int("candidateCount")) 项\n"
                + "· 电影 \(int("movieCount", in: stats)) · 剧集 \(int("tvCount", in: stats)) · 已观看 \(int("watchedCount", in: stats))\n"
                + "本次体检为只读操作，不会修改任何文件。"

        case "get_watch_memory":
            let topGenres = out["topGenres"]?.stringListValue ?? []
            let genreText = topGenres.isEmpty ? "暂无明显偏好" : topGenres.prefix(4).joined(separator: "、")
            let saved = out["savedPreferences"]?.objectListValue ?? []
            var text = "观看记忆摘要：\n"
                + "· 正在追看 / 可继续播放：\(int("continueWatchingCount")) 部\n"
                + "· 常看类型：\(genreText)"
            if !saved.isEmpty {
                let prefLines = saved.prefix(5).map {
                    "  - \($0["key"]?.stringValue ?? "偏好")：\($0["content"]?.stringValue ?? "")"
                }.joined(separator: "\n")
                text += "\n· 已保存长期偏好（\(saved.count) 条）：\n\(prefLines)"
            }
            return text + "\n点击下方条目可直接续播。"

        case "remember_preference":
            return result.summary

        case "recommend_media":
            let count = int("count")
            if count == 0 { return result.summary + "。" }
            return "结合你的观看偏好与评分，挑选了 \(count) 部影片，点击海报可查看详情。"

        case "search_dialogue":
            let count = int("count")
            if count == 0 { return "未在已索引字幕中找到匹配对白。若刚导入字幕，可先执行索引维护。" }
            return "在字幕与场景索引中找到 \(count) 条匹配记录，点击下方条目可直接跳转播放。"

        case "list_collections":
            let count = int("count")
            if count == 0 { return "当前还没有智能合集。你可以对我说“建一个科幻高分合集”来生成创建方案。" }
            let lines = (out["collections"]?.objectListValue ?? []).prefix(8).map {
                "· \($0["name"]?.stringValue ?? "")（\($0["itemCount"]?.intValue ?? 0) 部）"
            }.joined(separator: "\n")
            return "当前共有 \(count) 个智能合集：\n\(lines)"

        case "get_media_detail":
            let title = out["title"]?.stringValue ?? "影片"
            let year = out["year"]?.stringValue ?? ""
            let rating = out["rating"]?.stringValue ?? ""
            let epCount = int("episodeCount")
            let seasonCount = int("seasonCount")
            let epLabel = epCount > 0 ? " · 共\(max(1, seasonCount))季\(epCount)集" : ""
            let header = "《\(title)》" + (year.isEmpty ? "" : " (\(year))") + (rating.isEmpty ? "" : " · ★ \(rating)") + epLabel
            if let diagnosis = out["playbackDiagnosis"]?.objectValue {
                return "\(header)\n已完成 \(diagnosis["targetLabel"]?.stringValue ?? "") 播放兼容性诊断，"
                    + "需关注提示 \(diagnosis["attentionCount"]?.intValue ?? 0) 条。"
            }
            return "\(header)\n\((out["overview"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines))"

        case "play_media":
            return result.summary

        case "toggle_favorite":
            return result.summary

        case "list_sources":
            let count = int("count")
            if count == 0 { return "当前尚未配置任何文件或媒体数据源。可前往「资源 → 添加文件源」接入 SMB、WebDAV、OpenList 或 Emby。" }
            let lines = (out["sources"]?.objectListValue ?? []).prefix(8).map { src in
                let name = src["name"]?.stringValue ?? ""
                let label = src["typeLabel"]?.stringValue ?? ""
                let endpoint = src["endpoint"]?.stringValue ?? ""
                let imported = src["importedCount"]?.intValue ?? 0
                let impSuffix = imported > 0 ? "（\(imported) 个导入源）" : ""
                return "· **\(name)** [\(label)]" + (endpoint.isEmpty ? "" : " · `\(endpoint)`") + impSuffix
            }.joined(separator: "\n")
            return "当前已接入 \(count) 个数据源：\n\(lines)"

        case "propose_smart_collection", "propose_fix_metadata", "propose_library_maintenance":
            guard let plan = result.plan else { return result.summary }
            return "已生成可审批计划 **\(plan.title)**（涉及 \(plan.preview.count) 项）。\n"
                + "\(plan.description)\n"
                + "请在下方审批卡片中确认后再执行；在批准前不会改动媒体库或文件。"

        default:
            return result.summary
        }
    }

    static func dedupeResultItems(_ items: [AgentResultItem]) -> [AgentResultItem] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0.dedupeKey).inserted }
    }

    private static func chunkText(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let characters = Array(text)
        return stride(from: 0, to: characters.count, by: 48).map {
            String(characters[$0..<min($0 + 48, characters.count)])
        }
    }
}
