package com.openfilmly.open_filmly.ui.screens

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.CheckCircleOutline
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.NetworkCheck
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.Memory
import androidx.compose.material3.LinearProgressIndicator
import com.openfilmly.core.llm.EmbeddedModelDownloadProgress
import com.openfilmly.core.llm.EmbeddedModelManager
import com.openfilmly.core.llm.EmbeddedModelSpec
import com.openfilmly.core.llm.LlmException
import com.openfilmly.core.llm.LlmHttpSupport
import kotlinx.coroutines.Job
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderKind
import com.openfilmly.core.models.LlmProviderPreset
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.ShellRootItem
import com.openfilmly.open_filmly.state.clearLlmProviderCredential
import com.openfilmly.open_filmly.state.saveLlmCredentialAndActivate
import com.openfilmly.open_filmly.state.testLlmConnection
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlyPageHeader
import com.openfilmly.open_filmly.ui.design.FilmlySectionHeader
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyInputTextStyle
import com.openfilmly.open_filmly.ui.design.filmlyInsetDecoration
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.net.URI

private enum class ConnectionTestPhase { IDLE, TESTING, SUCCESS, FAILURE }

/**
 * 多 Provider AI 服务配置页（逐 widget 对照 Flutter `AiProviderSettingsPage`，路由 `/config/ai`）。
 *
 * 支持切换全部 11 个预设服务商、独立表单草稿保留、Key 明密文切换、Base URL 一键恢复默认、
 * 快捷模型胶囊、「测试连接」与「保存并设为当前模型」，以及宽屏（≥ 760dp）双栏与窄屏流式两套布局。
 */
@Composable
fun AiProviderSettingsScreen(
    state: AppState,
    ui: AppUiSnapshot,
    initialProviderId: String? = null
) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val hPad = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val scope = rememberCoroutineScope()
    val focusManager = LocalFocusManager.current
    val persistedLlm = ui.config.effectiveLlmSettings

    val drafts = remember { mutableStateMapOf<String, LlmProviderConfig>() }
    var initialized by remember { mutableStateOf(false) }
    var selectedProviderId by remember { mutableStateOf(LlmProviderPresets.gemini.id) }
    var apiKeyText by remember { mutableStateOf("") }
    var baseUrlText by remember { mutableStateOf("") }
    var modelText by remember { mutableStateOf("") }

    var obscureApiKey by remember { mutableStateOf(true) }
    var saving by remember { mutableStateOf(false) }
    var testPhase by remember { mutableStateOf(ConnectionTestPhase.IDLE) }
    var testMessage by remember { mutableStateOf("") }
    var testLatencyMs by remember { mutableStateOf<Long?>(null) }
    var testRequestSeq by remember { mutableIntStateOf(0) }

    fun applyDraftToFields(providerId: String) {
        val preset = LlmProviderPresets.byIdOrCustom(providerId)
        val savedOrDraft = drafts[providerId]
        apiKeyText = savedOrDraft?.apiKey.orEmpty()
        baseUrlText = savedOrDraft?.baseUrl?.trim()?.takeIf { it.isNotEmpty() } ?: preset.defaultBaseUrl
        modelText = savedOrDraft?.model?.trim()?.takeIf { it.isNotEmpty() } ?: preset.defaultModel
    }

    LaunchedEffect(ui.isReady) {
        if (!ui.isReady || initialized) return@LaunchedEffect
        val effective = ui.config.effectiveLlmSettings
        val requested = initialProviderId?.trim().orEmpty()
        val targetId = requested.ifEmpty { effective.activeProviderId.trim() }
        selectedProviderId = LlmProviderPresets.findById(targetId)?.id ?: LlmProviderPresets.gemini.id
        effective.providers.forEach { (key, value) -> drafts[key] = value }
        applyDraftToFields(selectedProviderId)
        initialized = true
    }

    DisposableEffect(Unit) {
        onDispose {
            // 离开页面后丢弃仍在途的连接测试结果
            testRequestSeq += 1
        }
    }

    fun currentFormCredential() = LlmProviderConfig(
        apiKey = apiKeyText.trim(),
        baseUrl = baseUrlText.trim(),
        model = modelText.trim(),
    )

    fun commitCurrentDraft() {
        drafts[selectedProviderId] = currentFormCredential()
    }

    fun resetTestFeedback() {
        if (testPhase != ConnectionTestPhase.IDLE || testMessage.isNotEmpty()) {
            testRequestSeq += 1
            testPhase = ConnectionTestPhase.IDLE
            testMessage = ""
            testLatencyMs = null
        }
    }

    fun selectProvider(providerId: String) {
        if (selectedProviderId == providerId) return
        focusManager.clearFocus(force = true)
        commitCurrentDraft()
        testRequestSeq += 1
        selectedProviderId = providerId
        obscureApiKey = true
        testPhase = ConnectionTestPhase.IDLE
        testMessage = ""
        testLatencyMs = null
        applyDraftToFields(providerId)
    }

    fun validateForm(preset: LlmProviderPreset, cred: LlmProviderConfig): String? {
        if (preset.requiresApiKey && cred.apiKey.trim().isEmpty()) {
            return "请先填写 ${preset.displayName} 的 API Key"
        }
        if (cred.baseUrl.trim().isEmpty()) {
            return "请先填写 Base URL"
        }
        val parsedUri = runCatching { URI(cred.baseUrl.trim()) }.getOrNull()
        val scheme = parsedUri?.scheme?.lowercase().orEmpty()
        val host = parsedUri?.host?.trim().orEmpty()
        if (parsedUri == null || (scheme != "http" && scheme != "https") || host.isEmpty()) {
            return "Base URL 格式不正确，请使用 http:// 或 https:// 开头的地址"
        }
        if (cred.model.trim().isEmpty()) {
            return "请先填写或选择一个模型名称"
        }
        return null
    }

    fun showValidationFailure(message: String) {
        testRequestSeq += 1
        testPhase = ConnectionTestPhase.FAILURE
        testMessage = message
        testLatencyMs = null
    }

    fun runConnectionTest() {
        val preset = LlmProviderPresets.byIdOrCustom(selectedProviderId)
        val draft = currentFormCredential()
        commitCurrentDraft()

        validateForm(preset, draft)?.let {
            showValidationFailure(it)
            return
        }

        val requestSeq = ++testRequestSeq
        testPhase = ConnectionTestPhase.TESTING
        testMessage = "正在连接 ${preset.displayName}…"
        testLatencyMs = null

        scope.launch {
            try {
                val latency = state.testLlmConnection(preset.id, draft)
                if (requestSeq != testRequestSeq) return@launch
                testPhase = ConnectionTestPhase.SUCCESS
                testLatencyMs = latency
                testMessage = "连接成功 · $latency ms"
            } catch (cancel: CancellationException) {
                throw cancel
            } catch (error: LlmException) {
                if (requestSeq != testRequestSeq) return@launch
                testPhase = ConnectionTestPhase.FAILURE
                testLatencyMs = null
                testMessage = error.message
            } catch (error: Throwable) {
                if (requestSeq != testRequestSeq) return@launch
                val safe = LlmHttpSupport.sanitizeErrorText(
                    error.message ?: error.toString(),
                    apiKey = draft.apiKey,
                )
                testPhase = ConnectionTestPhase.FAILURE
                testLatencyMs = null
                testMessage = if (safe.isEmpty()) "连接失败，请检查网络或配置" else "连接失败：$safe"
            }
        }
    }

    fun runSaveAndActivate() {
        val preset = LlmProviderPresets.byIdOrCustom(selectedProviderId)
        val draft = currentFormCredential()
        commitCurrentDraft()

        validateForm(preset, draft)?.let {
            showValidationFailure(it)
            return
        }

        saving = true
        scope.launch {
            try {
                state.saveLlmCredentialAndActivate(preset.id, draft)
                state.showToast("已保存并切换至 ${preset.displayName}（${draft.model}）")
            } catch (cancel: CancellationException) {
                throw cancel
            } catch (error: Throwable) {
                val safe = LlmHttpSupport.sanitizeErrorText(
                    error.message ?: error.toString(),
                    apiKey = draft.apiKey,
                )
                state.showToast("保存失败：$safe")
            } finally {
                saving = false
            }
        }
    }

    fun runClearProvider() {
        val preset = LlmProviderPresets.byIdOrCustom(selectedProviderId)
        saving = true
        scope.launch {
            try {
                state.clearLlmProviderCredential(preset.id)
                testRequestSeq += 1
                drafts.remove(preset.id)
                if (selectedProviderId == preset.id) {
                    applyDraftToFields(preset.id)
                    testPhase = ConnectionTestPhase.IDLE
                    testMessage = ""
                    testLatencyMs = null
                }
                state.showToast("已清除 ${preset.displayName} 配置")
            } catch (cancel: CancellationException) {
                throw cancel
            } catch (error: Throwable) {
                val safe = LlmHttpSupport.sanitizeErrorText(error.message ?: error.toString())
                state.showToast("清除失败：$safe")
            } finally {
                saving = false
            }
        }
    }

    fun goBack() {
        focusManager.clearFocus(force = true)
        if (state.shellCanPop) state.shellGoBack() else state.shellGo(ShellRootItem.Settings)
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .windowInsetsPadding(WindowInsets.systemBars.union(WindowInsets.displayCutout))
            .imePadding()
    ) {
        if (!initialized) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                FilmlyLoadingIndicator()
            }
            return@Box
        }

        BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
            val isWide = maxWidth >= 760.dp
            if (isWide) {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
                    Column(
                        modifier = Modifier
                            .widthIn(max = 980.dp)
                            .fillMaxSize()
                            .padding(horizontal = hPad, vertical = 24.dp)
                    ) {
                        AiSettingsHeader(onBack = ::goBack)
                        Spacer(Modifier.height(20.dp))
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            verticalAlignment = Alignment.Top
                        ) {
                            Box(modifier = Modifier.width(268.dp)) {
                                WideProviderList(
                                    persistedLlm = persistedLlm,
                                    selectedProviderId = selectedProviderId,
                                    onSelect = ::selectProvider,
                                )
                            }
                            Spacer(Modifier.width(20.dp))
                            Column(
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight()
                                    .filmlyBouncingOverscroll()
                                    .verticalScroll(rememberScrollState())
                            ) {
                                AiProviderFormPanel(
                                    state = state,
                                    preset = LlmProviderPresets.byIdOrCustom(selectedProviderId),
                                    persistedLlm = persistedLlm,
                                    apiKeyText = apiKeyText,
                                    baseUrlText = baseUrlText,
                                    modelText = modelText,
                                    obscureApiKey = obscureApiKey,
                                    saving = saving,
                                    testPhase = testPhase,
                                    testMessage = testMessage,
                                    testLatencyMs = testLatencyMs,
                                    onApiKeyChanged = {
                                        apiKeyText = it
                                        commitCurrentDraft()
                                        resetTestFeedback()
                                    },
                                    onToggleObscure = { obscureApiKey = !obscureApiKey },
                                    onBaseUrlChanged = {
                                        baseUrlText = it
                                        commitCurrentDraft()
                                        resetTestFeedback()
                                    },
                                    onResetBaseUrl = {
                                        baseUrlText = LlmProviderPresets.byIdOrCustom(selectedProviderId).defaultBaseUrl
                                        commitCurrentDraft()
                                        resetTestFeedback()
                                    },
                                    onModelChanged = {
                                        modelText = it
                                        commitCurrentDraft()
                                        resetTestFeedback()
                                    },
                                    onSelectSuggestedModel = { model ->
                                        modelText = model
                                        commitCurrentDraft()
                                        resetTestFeedback()
                                    },
                                    onClearProvider = ::runClearProvider,
                                    onTestConnection = ::runConnectionTest,
                                    onSaveAndActivate = ::runSaveAndActivate,
                                )
                            }
                        }
                    }
                }
            } else {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .filmlyBouncingOverscroll()
                        .verticalScroll(rememberScrollState())
                        .padding(
                            start = hPad,
                            top = if (isMobile) 12.dp else 20.dp,
                            end = hPad,
                            bottom = 28.dp
                        ),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Column(
                        modifier = Modifier
                            .widthIn(max = 640.dp)
                            .fillMaxWidth()
                    ) {
                        AiSettingsHeader(onBack = ::goBack)
                        Spacer(Modifier.height(18.dp))
                        NarrowProviderSelector(
                            persistedLlm = persistedLlm,
                            selectedProviderId = selectedProviderId,
                            onSelect = ::selectProvider,
                        )
                        Spacer(Modifier.height(16.dp))
                        AiProviderFormPanel(
                            state = state,
                            preset = LlmProviderPresets.byIdOrCustom(selectedProviderId),
                            persistedLlm = persistedLlm,
                            apiKeyText = apiKeyText,
                            baseUrlText = baseUrlText,
                            modelText = modelText,
                            obscureApiKey = obscureApiKey,
                            saving = saving,
                            testPhase = testPhase,
                            testMessage = testMessage,
                            testLatencyMs = testLatencyMs,
                            onApiKeyChanged = {
                                apiKeyText = it
                                commitCurrentDraft()
                                resetTestFeedback()
                            },
                            onToggleObscure = { obscureApiKey = !obscureApiKey },
                            onBaseUrlChanged = {
                                baseUrlText = it
                                commitCurrentDraft()
                                resetTestFeedback()
                            },
                            onResetBaseUrl = {
                                baseUrlText = LlmProviderPresets.byIdOrCustom(selectedProviderId).defaultBaseUrl
                                commitCurrentDraft()
                                resetTestFeedback()
                            },
                            onModelChanged = {
                                modelText = it
                                commitCurrentDraft()
                                resetTestFeedback()
                            },
                            onSelectSuggestedModel = { model ->
                                modelText = model
                                commitCurrentDraft()
                                resetTestFeedback()
                            },
                            onClearProvider = ::runClearProvider,
                            onTestConnection = ::runConnectionTest,
                            onSaveAndActivate = ::runSaveAndActivate,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun AiSettingsHeader(onBack: () -> Unit) {
    FilmlyPageHeader(
        title = "AI 服务",
        subtitle = "配置模型服务商凭证、端点与默认模型，支持即测即用。",
        onBack = onBack,
        backTag = "ai_settings_back_button",
    )
}

@Composable
private fun WideProviderList(
    persistedLlm: LlmSettings,
    selectedProviderId: String,
    onSelect: (String) -> Unit,
) {
    val c = FilmlyTheme.colors
    FilmlyCard(
        radius = 18.dp,
        padding = PaddingValues(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .filmlyTag("ai_provider_list")
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .filmlyBouncingOverscroll()
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            LlmProviderPresets.all.forEach { preset ->
                val selected = preset.id == selectedProviderId
                val isConfigured = persistedLlm.isProviderConfigured(preset.id)
                val isActive = persistedLlm.activeProviderId == preset.id && isConfigured
                val rowBg by animateColorAsState(
                    if (selected) c.accentSoft else Color.Transparent,
                    tween(140),
                    label = "wideProviderRowBg",
                )
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(11.dp))
                        .background(rowBg, RoundedCornerShape(11.dp))
                        .filmlyTag("ai_provider_item_${preset.id}")
                        .filmlyClickable(role = Role.Button) { onSelect(preset.id) }
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Box(
                        modifier = Modifier
                            .size(7.dp)
                            .background(
                                when {
                                    isActive -> c.accent
                                    isConfigured -> c.success
                                    else -> c.surface3
                                },
                                CircleShape
                            )
                    )
                    Spacer(Modifier.width(10.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = preset.displayName,
                            color = if (selected) c.accent else c.textPrimary,
                            style = filmlyTextStyle(13.5, if (selected) FontWeight.Bold else FontWeight.Medium),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Spacer(Modifier.height(1.dp))
                        Text(
                            text = protocolLabel(preset.kind),
                            color = c.textMuted,
                            style = filmlyTextStyle(10.5),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    when {
                        isActive -> AiProviderStatusPill(text = "当前", active = true)
                        isConfigured -> AiProviderStatusPill(text = "已配置", active = false)
                        !preset.requiresApiKey -> AiProviderStatusPill(text = "本地", active = false, muted = true)
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NarrowProviderSelector(
    persistedLlm: LlmSettings,
    selectedProviderId: String,
    onSelect: (String) -> Unit,
) {
    Column(modifier = Modifier.fillMaxWidth()) {
        FilmlySectionHeader(title = "选择模型服务商")
        FilmlyCard(
            radius = 18.dp,
            padding = PaddingValues(12.dp),
            modifier = Modifier
                .fillMaxWidth()
                .filmlyTag("ai_provider_list")
        ) {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                LlmProviderPresets.all.forEach { preset ->
                    val selected = preset.id == selectedProviderId
                    val isConfigured = persistedLlm.isProviderConfigured(preset.id)
                    val isActive = persistedLlm.activeProviderId == preset.id && isConfigured
                    NarrowProviderChip(
                        preset = preset,
                        selected = selected,
                        isActive = isActive,
                        isConfigured = isConfigured,
                        onClick = { onSelect(preset.id) },
                    )
                }
            }
        }
    }
}

@Composable
private fun NarrowProviderChip(
    preset: LlmProviderPreset,
    selected: Boolean,
    isActive: Boolean,
    isConfigured: Boolean,
    onClick: () -> Unit,
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(10.dp)
    val bg by animateColorAsState(if (selected) c.primary else c.surface2, tween(160), label = "providerChipBg")
    val borderColor = if (selected) c.primary else c.borderSubtle
    Row(
        modifier = Modifier
            .filmlyTag("ai_provider_item_${preset.id}")
            .filmlyClickable(role = Role.Button, onClick = onClick)
            .background(bg, shape)
            .border(FilmlyColors.borderWidth, borderColor, shape)
            .padding(horizontal = 11.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (isActive || isConfigured) {
            val dotColor = if (selected) {
                if (isActive) c.onPrimary else c.success
            } else {
                if (isActive) c.accent else c.success
            }
            Box(
                modifier = Modifier
                    .size(6.dp)
                    .background(dotColor, CircleShape)
            )
            Spacer(Modifier.width(6.dp))
        }
        Text(
            text = preset.displayName,
            color = if (selected) c.onPrimary else c.textPrimary,
            style = filmlyTextStyle(12.5, if (selected) FontWeight.Bold else FontWeight.Medium),
            maxLines = 1,
        )
        if (isActive) {
            Spacer(Modifier.width(5.dp))
            Text(
                text = "当前",
                color = if (selected) c.onPrimary.copy(alpha = 0.85f) else c.accent,
                style = filmlyTextStyle(10.5, FontWeight.Bold),
                maxLines = 1,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AiProviderFormPanel(
    state: AppState,
    preset: LlmProviderPreset,
    persistedLlm: LlmSettings,
    apiKeyText: String,
    baseUrlText: String,
    modelText: String,
    obscureApiKey: Boolean,
    saving: Boolean,
    testPhase: ConnectionTestPhase,
    testMessage: String,
    testLatencyMs: Long?,
    onApiKeyChanged: (String) -> Unit,
    onToggleObscure: () -> Unit,
    onBaseUrlChanged: (String) -> Unit,
    onResetBaseUrl: () -> Unit,
    onModelChanged: (String) -> Unit,
    onSelectSuggestedModel: (String) -> Unit,
    onClearProvider: () -> Unit,
    onTestConnection: () -> Unit,
    onSaveAndActivate: () -> Unit,
) {
    val c = FilmlyTheme.colors
    val isSaved = persistedLlm.providers.containsKey(preset.id)
    val isConfigured = persistedLlm.isProviderConfigured(preset.id)
    val isActive = persistedLlm.activeProviderId == preset.id && isConfigured
    val isTesting = testPhase == ConnectionTestPhase.TESTING
    val currentModelTrimmed = modelText.trim()

    FilmlyCard(
        radius = 18.dp,
        padding = PaddingValues(18.dp),
        modifier = Modifier.fillMaxWidth()
    ) {
        // 标题行：服务商名称 + 状态徽标 + 清除配置
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = preset.displayName,
                        color = c.textPrimary,
                        style = filmlyTextStyle(18, FontWeight.Bold, letterSpacing = -0.3),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    if (isActive || isConfigured) {
                        Spacer(Modifier.width(8.dp))
                        if (isActive) {
                            AiProviderStatusPill(text = "当前激活", active = true)
                        } else {
                            AiProviderStatusPill(text = "已配置", active = false)
                        }
                    }
                }
                Spacer(Modifier.height(3.dp))
                Text(
                    text = protocolSubtitle(preset),
                    color = c.textMuted,
                    style = filmlyTextStyle(12),
                )
            }
            if (isSaved) {
                Spacer(Modifier.width(8.dp))
                FilmlyButton(
                    text = "清除配置",
                    variant = FilmlyButtonVariant.GHOST,
                    height = 30.dp,
                    contentPadding = PaddingValues(horizontal = 10.dp),
                    enabled = !saving,
                    tag = "ai_provider_clear_button",
                    onClick = onClearProvider,
                )
            }
        }

        Spacer(Modifier.height(18.dp))

        if (preset.id == LlmProviderPresets.llamacpp.id) {
            EmbeddedModelManagerCard(state = state)
            Spacer(Modifier.height(14.dp))
        } else if (!preset.requiresApiKey) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 14.dp)
                    .filmlyInsetDecoration(radius = 12.dp)
                    .padding(horizontal = 12.dp, vertical = 10.dp)
                    .filmlyTag("ai_provider_no_key_notice"),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = Icons.Rounded.Dns,
                    contentDescription = null,
                    tint = c.textSecondary,
                    modifier = Modifier.size(16.dp),
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = "本地服务无需 API Key，确保本机或局域网服务已启动即可直接测试连接与保存。",
                    color = c.textSecondary,
                    style = filmlyTextStyle(12.5, lineHeight = 1.4),
                    modifier = Modifier.weight(1f),
                )
            }
        }

        // API Key
        AiFormField(
            value = apiKeyText,
            onValueChange = onApiKeyChanged,
            label = if (preset.requiresApiKey) "API Key" else "API Key（可选）",
            hint = if (preset.requiresApiKey) "输入服务商提供的 API Key" else "本地服务通常留空即可",
            obscure = obscureApiKey,
            tag = "ai_provider_api_key_input",
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.None,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Password,
            ),
            trailing = {
                Box(
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .filmlyTag("ai_provider_toggle_obscure")
                        .filmlyClickable(
                            role = Role.Button,
                            onClickLabel = if (obscureApiKey) "显示明文" else "隐藏密钥",
                            onClick = onToggleObscure,
                        ),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = if (obscureApiKey) Icons.Rounded.Visibility else Icons.Rounded.VisibilityOff,
                        contentDescription = if (obscureApiKey) "显示明文" else "隐藏密钥",
                        tint = c.textMuted,
                        modifier = Modifier.size(20.dp),
                    )
                }
            }
        )

        // Base URL
        AiFormField(
            value = baseUrlText,
            onValueChange = onBaseUrlChanged,
            label = "Base URL",
            hint = if (preset.defaultBaseUrl.isNotEmpty()) preset.defaultBaseUrl else "例如：https://api.example.com/v1",
            tag = "ai_provider_base_url_input",
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.None,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Uri,
            ),
            labelTrailing = if (preset.defaultBaseUrl.isNotEmpty() && baseUrlText.trim() != preset.defaultBaseUrl) {
                {
                    Text(
                        text = "恢复默认地址",
                        color = c.accent,
                        style = filmlyTextStyle(12, FontWeight.Medium),
                        modifier = Modifier
                            .filmlyTag("ai_provider_reset_base_url")
                            .filmlyClickable(role = Role.Button, onClick = onResetBaseUrl),
                    )
                }
            } else {
                null
            },
        )

        // 模型名称 + 快捷模型胶囊
        Text(
            text = "模型名称",
            color = c.textSecondary,
            style = filmlyTextStyle(13, FontWeight.Medium),
        )
        if (preset.suggestedModels.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                preset.suggestedModels.forEach { suggested ->
                    ModelQuickChip(
                        label = suggested,
                        selected = currentModelTrimmed == suggested,
                        onClick = { onSelectSuggestedModel(suggested) },
                    )
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        AiFormInputBox(
            value = modelText,
            onValueChange = onModelChanged,
            hint = if (preset.defaultModel.isNotEmpty()) preset.defaultModel else "输入模型标识，例如 gpt-4o-mini",
            tag = "ai_provider_model_input",
        )

        if (testPhase != ConnectionTestPhase.IDLE) {
            Spacer(Modifier.height(14.dp))
            TestStatusBanner(
                phase = testPhase,
                message = if (testPhase == ConnectionTestPhase.SUCCESS && testLatencyMs != null) {
                    "连接成功 · $testLatencyMs ms"
                } else {
                    testMessage
                },
            )
        }

        Spacer(Modifier.height(18.dp))

        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.End),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            FilmlyButton(
                text = if (isTesting) "测试中…" else "测试连接",
                variant = FilmlyButtonVariant.SECONDARY,
                icon = if (isTesting) null else Icons.Rounded.NetworkCheck,
                loading = isTesting,
                enabled = !isTesting && !saving,
                tag = "ai_provider_test_button",
                onClick = onTestConnection,
            )
            FilmlyButton(
                text = if (saving) "保存中…" else "保存并设为当前模型",
                variant = FilmlyButtonVariant.PRIMARY,
                icon = if (saving) null else Icons.Rounded.Check,
                loading = saving,
                enabled = !saving,
                tag = "ai_provider_save_button",
                onClick = onSaveAndActivate,
            )
        }

        Spacer(Modifier.height(12.dp))

        Text(
            text = "API Key 仅保存在本地应用配置中，请求直连所选服务商，不经过任何第三方中转服务器。",
            color = c.textMuted,
            style = filmlyTextStyle(11.5, lineHeight = 1.45),
        )
    }
}

@Composable
private fun AiFormField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String,
    hint: String,
    tag: String,
    obscure: Boolean = false,
    keyboardOptions: KeyboardOptions = KeyboardOptions(
        capitalization = KeyboardCapitalization.None,
        autoCorrectEnabled = false,
    ),
    labelTrailing: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
) {
    val c = FilmlyTheme.colors
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(bottom = 14.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = label,
                color = c.textSecondary,
                style = filmlyTextStyle(13, FontWeight.Medium),
                modifier = Modifier.weight(1f),
            )
            if (labelTrailing != null) labelTrailing()
        }
        Spacer(Modifier.height(8.dp))
        AiFormInputBox(
            value = value,
            onValueChange = onValueChange,
            hint = hint,
            tag = tag,
            obscure = obscure,
            keyboardOptions = keyboardOptions,
            trailing = trailing,
        )
    }
}

@Composable
private fun AiFormInputBox(
    value: String,
    onValueChange: (String) -> Unit,
    hint: String,
    tag: String,
    obscure: Boolean = false,
    keyboardOptions: KeyboardOptions = KeyboardOptions(
        capitalization = KeyboardCapitalization.None,
        autoCorrectEnabled = false,
    ),
    trailing: (@Composable () -> Unit)? = null,
) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyInsetDecoration(radius = 12.dp)
            .padding(start = 13.dp, end = if (trailing != null) 4.dp else 13.dp, top = 2.dp, bottom = 2.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            textStyle = filmlyInputTextStyle(14.5, color = c.textPrimary),
            cursorBrush = SolidColor(c.accent),
            keyboardOptions = keyboardOptions,
            visualTransformation = if (obscure) PasswordVisualTransformation() else VisualTransformation.None,
            modifier = Modifier
                .weight(1f)
                .filmlyTag(tag),
            decorationBox = { innerTextField ->
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 12.dp),
                    contentAlignment = Alignment.CenterStart
                ) {
                    if (value.isEmpty()) {
                        Text(
                            text = hint,
                            color = c.textMuted,
                            style = filmlyInputTextStyle(13.5, color = c.textMuted),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    innerTextField()
                }
            }
        )
        if (trailing != null) trailing()
    }
}

@Composable
private fun ModelQuickChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(999.dp)
    val bg by animateColorAsState(if (selected) c.accentSoft else c.surface2, tween(140), label = "modelChipBg")
    val borderColor = if (selected) c.accent.copy(alpha = 0.45f) else c.borderSubtle
    Box(
        modifier = Modifier
            .semantics { testTag = "ai_provider_model_chip_$label" }
            .filmlyClickable(role = Role.Button, onClick = onClick)
            .background(bg, shape)
            .border(FilmlyColors.borderWidth, borderColor, shape)
            .padding(horizontal = 11.dp, vertical = 6.dp)
    ) {
        Text(
            text = label,
            color = if (selected) c.accent else c.textSecondary,
            style = filmlyTextStyle(12, if (selected) FontWeight.SemiBold else FontWeight.Medium),
            maxLines = 1,
        )
    }
}

@Composable
private fun TestStatusBanner(
    phase: ConnectionTestPhase,
    message: String,
) {
    val c = FilmlyTheme.colors
    val bg: Color
    val border: Color
    val fg: Color
    when (phase) {
        ConnectionTestPhase.SUCCESS -> {
            bg = c.successSoft
            border = c.success.copy(alpha = 0.35f)
            fg = c.success
        }
        ConnectionTestPhase.FAILURE -> {
            bg = c.dangerSoft
            border = c.danger.copy(alpha = 0.35f)
            fg = c.danger
        }
        ConnectionTestPhase.TESTING, ConnectionTestPhase.IDLE -> {
            bg = c.surface2
            border = c.borderSubtle
            fg = c.textSecondary
        }
    }
    val shape = RoundedCornerShape(11.dp)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyTag("ai_provider_test_status")
            .background(bg, shape)
            .border(FilmlyColors.borderWidth, border, shape)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        when (phase) {
            ConnectionTestPhase.TESTING -> FilmlyLoadingIndicator(radius = 7.dp)
            ConnectionTestPhase.SUCCESS -> Icon(
                imageVector = Icons.Rounded.CheckCircleOutline,
                contentDescription = null,
                tint = fg,
                modifier = Modifier.size(16.dp),
            )
            ConnectionTestPhase.FAILURE -> Icon(
                imageVector = Icons.Rounded.ErrorOutline,
                contentDescription = null,
                tint = fg,
                modifier = Modifier.size(16.dp),
            )
            ConnectionTestPhase.IDLE -> Unit
        }
        Spacer(Modifier.width(8.dp))
        Text(
            text = message,
            color = fg,
            style = filmlyTextStyle(12.5, FontWeight.Medium, lineHeight = 1.35),
            modifier = Modifier.weight(1f),
        )
    }
}

@Composable
private fun AiProviderStatusPill(
    text: String,
    active: Boolean,
    muted: Boolean = false,
) {
    val c = FilmlyTheme.colors
    val bg = when {
        active -> c.accentSoft
        muted -> c.surface2
        else -> c.successSoft
    }
    val fg = when {
        active -> c.accent
        muted -> c.textMuted
        else -> c.success
    }
    Box(
        modifier = Modifier
            .background(bg, RoundedCornerShape(6.dp))
            .padding(horizontal = 7.dp, vertical = 2.dp)
    ) {
        Text(
            text = text,
            color = fg,
            style = filmlyTextStyle(10.5, FontWeight.SemiBold),
            maxLines = 1,
        )
    }
}

@Composable
private fun EmbeddedModelManagerCard(state: AppState) {
    val c = FilmlyTheme.colors
    val scope = rememberCoroutineScope()
    val spec = EmbeddedModelSpec.QWEN35_0_8B
    var ready by remember { mutableStateOf(EmbeddedModelManager.isDownloaded(state.modelsDir, spec)) }
    var downloading by remember { mutableStateOf(false) }
    var progress by remember { mutableStateOf<EmbeddedModelDownloadProgress?>(null) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var downloadJob by remember { mutableStateOf<Job?>(null) }

    DisposableEffect(Unit) {
        onDispose { downloadJob?.cancel() }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyInsetDecoration(radius = 12.dp)
            .padding(14.dp)
            .filmlyTag("ai_embedded_model_card")
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(
                imageVector = Icons.Rounded.Memory,
                contentDescription = null,
                tint = c.accent,
                modifier = Modifier.size(18.dp),
            )
            Spacer(Modifier.width(8.dp))
            Column(modifier = Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = "内置端侧模型（设备离线运行）",
                        color = c.textPrimary,
                        style = filmlyTextStyle(13.5, FontWeight.SemiBold),
                    )
                    Spacer(Modifier.width(6.dp))
                    AiProviderStatusPill(
                        text = when {
                            ready -> "已就绪"
                            downloading -> "下载中"
                            else -> "未下载"
                        },
                        active = ready,
                        muted = !ready && !downloading,
                    )
                }
                Spacer(Modifier.height(2.dp))
                Text(
                    text = "${spec.displayName} · 无需外部服务与 API Key，下完永久离线可用。",
                    color = c.textMuted,
                    style = filmlyTextStyle(11.5, lineHeight = 1.35),
                )
            }
        }

        if (downloading && progress != null) {
            val p = progress!!
            Spacer(Modifier.height(10.dp))
            LinearProgressIndicator(
                progress = { p.fraction },
                modifier = Modifier.fillMaxWidth(),
                color = c.accent,
                trackColor = c.surface3,
            )
            Spacer(Modifier.height(4.dp))
            val doneMb = p.downloadedBytes / 1_048_576.0
            val totalMb = p.totalBytes / 1_048_576.0
            Text(
                text = String.format("正在下载：%.1f MB / %.1f MB (%.0f%%)", doneMb, totalMb, p.fraction * 100f),
                color = c.textSecondary,
                style = filmlyTextStyle(11.5),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }

        if (!errorText.isNullOrBlank()) {
            Spacer(Modifier.height(8.dp))
            Text(
                text = errorText!!,
                color = c.danger,
                style = filmlyTextStyle(11.5, lineHeight = 1.35),
            )
        }

        Spacer(Modifier.height(10.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            when {
                downloading -> FilmlyButton(
                    text = "取消下载",
                    variant = FilmlyButtonVariant.SECONDARY,
                    height = 32.dp,
                    onClick = {
                        downloadJob?.cancel()
                        downloading = false
                    },
                )
                ready -> FilmlyButton(
                    text = "删除模型释放空间",
                    variant = FilmlyButtonVariant.GHOST,
                    height = 32.dp,
                    onClick = {
                        EmbeddedModelManager.delete(state.modelsDir, spec)
                        ready = EmbeddedModelManager.isDownloaded(state.modelsDir, spec)
                        scope.launch { state.onDeviceLlamaRuntime.unload() }
                        state.showToast("已删除内置端侧模型")
                    },
                )
                else -> FilmlyButton(
                    text = "一键下载内置模型",
                    variant = FilmlyButtonVariant.PRIMARY,
                    icon = Icons.Rounded.Download,
                    height = 34.dp,
                    tag = "ai_embedded_download_button",
                    onClick = {
                        downloading = true
                        errorText = null
                        progress = EmbeddedModelDownloadProgress(0L, spec.estimatedBytes)
                        downloadJob = scope.launch {
                            try {
                                EmbeddedModelManager.download(state.modelsDir, spec) { p ->
                                    progress = p
                                }
                                downloading = false
                                ready = EmbeddedModelManager.isDownloaded(state.modelsDir, spec)
                                state.showToast("内置端侧模型已就绪，可离线使用 AI 助手")
                            } catch (ce: CancellationException) {
                                downloading = false
                                progress = null
                            } catch (error: Throwable) {
                                downloading = false
                                errorText = error.message ?: "模型下载失败，请检查网络"
                            }
                        }
                    },
                )
            }
        }
    }
}

private fun protocolLabel(kind: LlmProviderKind): String = when (kind) {
    LlmProviderKind.GEMINI -> "Gemini API"
    LlmProviderKind.OPENAI_COMPATIBLE -> "OpenAI 兼容"
    LlmProviderKind.ANTHROPIC -> "Anthropic API"
}

private fun protocolSubtitle(preset: LlmProviderPreset): String = when (preset.kind) {
    LlmProviderKind.GEMINI -> "Google Gemini REST / SSE 流式协议"
    LlmProviderKind.ANTHROPIC -> "Anthropic Messages 流式协议"
    LlmProviderKind.OPENAI_COMPATIBLE -> if (preset.requiresApiKey) {
        "OpenAI Chat Completions 兼容协议"
    } else {
        "本地 OpenAI 兼容协议（免 Key）"
    }
}
