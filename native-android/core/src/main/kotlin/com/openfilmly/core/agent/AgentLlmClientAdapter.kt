package com.openfilmly.core.agent

import com.openfilmly.core.llm.LlmClient
import com.openfilmly.core.llm.LlmErrorKind
import com.openfilmly.core.llm.LlmHttpSupport
import com.openfilmly.core.llm.LlmMessage
import com.openfilmly.core.llm.LlmRequest
import com.openfilmly.core.llm.LlmResponse
import com.openfilmly.core.llm.LlmRole
import com.openfilmly.core.llm.LlmStreamEvent
import com.openfilmly.core.llm.LlmToolCall
import com.openfilmly.core.llm.LlmToolDeclaration
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.map

/**
 * 把多服务商 [LlmClient]（`core/llm`，android-ai-settings 维护）适配成 Agent 运行时使用的 [AgentModelGateway]。
 * 所有传输层 / 解析层异常在这里统一映射为已分类、已脱敏的 [AgentModelException]。
 */
class AgentLlmClientGateway(
    private val client: LlmClient,
    apiKeyForSanitize: String = "",
    override val supportsToolCalling: Boolean = client !is com.openfilmly.core.llm.EmbeddedLlamaLlmClient,
) : AgentModelGateway {
    private val apiKey = apiKeyForSanitize.trim()

    override val providerId: String get() = client.providerId
    override val modelName: String get() = client.modelName

    override suspend fun complete(request: AgentModelRequest): AgentModelResponse =
        try {
            client.complete(request.toLlmRequest()).toAgentResponse()
        } catch (error: Throwable) {
            if (LlmHttpSupport.isCancellation(error)) throw error
            throw mapError(error)
        }

    override fun streamEvents(request: AgentModelRequest): Flow<AgentModelStreamEvent> =
        client.streamEvents(request.toLlmRequest())
            .map { event ->
                when (event) {
                    is LlmStreamEvent.ReasoningDelta -> AgentModelStreamEvent.ReasoningDelta(event.delta)
                    is LlmStreamEvent.TextDelta -> AgentModelStreamEvent.TextDelta(event.delta)
                    is LlmStreamEvent.ToolCall -> AgentModelStreamEvent.ToolCall(event.call.toAgentCall())
                    is LlmStreamEvent.Done -> AgentModelStreamEvent.Done(event.response.toAgentResponse())
                }
            }
            // `catch` 只拦截上游（网络 / 解析）异常，下游收集方抛出的异常原样透传。
            .catch { error ->
                if (LlmHttpSupport.isCancellation(error)) throw error
                throw mapError(error)
            }

    private fun mapError(error: Throwable): AgentModelException {
        if (error is AgentModelException) return error
        val mapped = LlmHttpSupport.mapTransportError(error, apiKey)
        return AgentModelException(
            kind = mapped.kind.toAgentKind(),
            message = mapped.message,
            statusCode = mapped.statusCode,
        )
    }
}

fun LlmErrorKind.toAgentKind(): AgentErrorKind = when (this) {
    LlmErrorKind.AUTH -> AgentErrorKind.AUTH
    LlmErrorKind.RATE_LIMIT -> AgentErrorKind.RATE_LIMIT
    LlmErrorKind.NETWORK -> AgentErrorKind.NETWORK
    LlmErrorKind.TIMEOUT -> AgentErrorKind.TIMEOUT
    LlmErrorKind.BAD_REQUEST -> AgentErrorKind.BAD_REQUEST
    LlmErrorKind.SERVER -> AgentErrorKind.SERVER
    LlmErrorKind.NOT_CONFIGURED -> AgentErrorKind.NOT_CONFIGURED
    LlmErrorKind.NOT_ENTITLED -> AgentErrorKind.NOT_ENTITLED
    LlmErrorKind.UNKNOWN -> AgentErrorKind.UNKNOWN
}

private fun AgentModelRequest.toLlmRequest(): LlmRequest = LlmRequest(
    messages = messages.map { message ->
        LlmMessage(
            role = when (message.role) {
                AgentModelRole.SYSTEM -> LlmRole.SYSTEM
                AgentModelRole.USER -> LlmRole.USER
                AgentModelRole.ASSISTANT -> LlmRole.ASSISTANT
                AgentModelRole.TOOL -> LlmRole.TOOL
            },
            text = message.text,
            toolCallId = message.toolCallId,
            toolCalls = message.toolCalls.map { call ->
                LlmToolCall(
                    id = call.id,
                    name = call.name,
                    argumentsJson = call.argumentsJson,
                    thoughtSignature = call.thoughtSignature,
                )
            },
            toolName = message.toolName,
        )
    },
    temperature = temperature,
    maxOutputTokens = maxOutputTokens,
    tools = tools.map { tool ->
        LlmToolDeclaration(
            name = tool.name,
            description = tool.description,
            parametersJsonSchema = tool.parametersJsonSchema,
        )
    },
)

private fun LlmToolCall.toAgentCall(): AgentModelToolCall = AgentModelToolCall(
    id = id,
    name = name,
    argumentsJson = argumentsJson,
    thoughtSignature = thoughtSignature,
)

private fun LlmResponse.toAgentResponse(): AgentModelResponse = AgentModelResponse(
    text = text,
    toolCalls = toolCalls.map { it.toAgentCall() },
)
