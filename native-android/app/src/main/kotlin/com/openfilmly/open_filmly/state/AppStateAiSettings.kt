package com.openfilmly.open_filmly.state

import com.openfilmly.core.llm.LlmConnectionTester
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderPresets
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext

/**
 * AppState 拓展：多模型 AI 服务设置页的连通性校验与安全落盘操作
 * （对应 Flutter `AiProviderSettingsPage` 与 Swift `State/AppState+AiSettings.swift`）。
 */

/** 用未落盘的表单凭证发起一次真实轻量补全请求，成功返回耗时（毫秒），失败抛出已脱敏 [com.openfilmly.core.llm.LlmException]。 */
suspend fun AppState.testLlmConnection(
    providerId: String,
    credential: LlmProviderConfig
): Long = LlmConnectionTester.test(providerId, credential, appHttp)

/**
 * 保存指定服务商凭证并设为当前激活服务商；Gemini 同步写回旧版 `geminiApiKey` 字段
 * （底层由 `ConfigRepository.saveConfig` 拆分 API Key 写入 `AndroidSecretStore`）。
 */
suspend fun AppState.saveLlmCredentialAndActivate(
    providerId: String,
    credential: LlmProviderConfig
) {
    val current = ui.value.config
    val nextLlm = current.effectiveLlmSettings.withProviderCredential(
        providerId = providerId,
        credential = credential,
        activate = true,
    )
    val syncedGeminiKey = if (providerId == LlmProviderPresets.gemini.id) {
        credential.apiKey
    } else {
        current.geminiApiKey
    }
    val updated = current.copy(llm = nextLlm, geminiApiKey = syncedGeminiKey)
    withContext(NonCancellable) { configRepository.saveConfig(updated) }
    configApplyInMemory(updated)
}

/**
 * 清除指定服务商的已保存凭证；若它是当前激活项，自动回退到下一个已配置的服务商（都没有时回退 Gemini）。
 */
suspend fun AppState.clearLlmProviderCredential(providerId: String) {
    val current = ui.value.config
    val nextLlm = current.effectiveLlmSettings.removingProvider(providerId)
    val syncedGeminiKey = if (providerId == LlmProviderPresets.gemini.id) "" else current.geminiApiKey
    val updated = current.copy(llm = nextLlm, geminiApiKey = syncedGeminiKey)
    withContext(NonCancellable) { configRepository.saveConfig(updated) }
    configApplyInMemory(updated)
}
