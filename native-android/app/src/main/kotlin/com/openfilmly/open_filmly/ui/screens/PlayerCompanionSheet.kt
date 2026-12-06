package com.openfilmly.open_filmly.ui.screens

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.PlayCircleOutline
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import com.openfilmly.core.intelligence.PlayerCompanionAnswer
import com.openfilmly.core.llm.LlmErrorKind
import com.openfilmly.core.llm.LlmException
import com.openfilmly.core.llm.LlmHttpSupport
import com.openfilmly.core.playback.PlayerFormatting
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.ConfigAiAccess
import com.openfilmly.open_filmly.state.configAiAccess
import com.openfilmly.open_filmly.state.playerCompanionAnswer
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyChip
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyEaseOutCubic
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyThemeProvider
import com.openfilmly.open_filmly.ui.design.filmlyInputTextStyle
import com.openfilmly.open_filmly.ui.design.filmlyInsetDecoration
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import com.openfilmly.open_filmly.ui.design.resolveFilmlyColors
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/**
 * 播放器内防剧透 AI 伴看底部弹层（1:1 对齐 Flutter `CompanionSheet` 与 Swift `PlayerCompanionOverlay`）。
 * 面板遵循应用全局主题（而不是播放器的强制深色），支持点遮罩或下拉把手关闭。
 */
@Composable
internal fun PlayerCompanionOverlay(
    model: PlayerSessionModel,
    state: AppState,
    ui: AppUiSnapshot
) {
    val request = model.companionRequest
    val sheetColors = resolveFilmlyColors(state.shell.debugThemeOverride ?: ui.themeMode)
    var dragOffsetPx by remember(request?.assetId) { mutableFloatStateOf(0f) }
    val maxSheetHeight = (LocalConfiguration.current.screenHeightDp - 24).coerceAtLeast(240).dp

    AnimatedVisibility(
        visible = request != null,
        enter = fadeIn(tween(200)),
        exit = fadeOut(tween(160))
    ) {
        if (request != null) {
            FilmlyThemeProvider(colors = sheetColors) {
                val c = FilmlyTheme.colors
                val sheetShape = RoundedCornerShape(topStart = 22.dp, topEnd = 22.dp)
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.54f))
                        .clickable(
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null
                        ) { model.dismissCompanion() },
                    contentAlignment = Alignment.BottomCenter
                ) {
                    Column(
                        modifier = Modifier
                            .widthIn(max = 640.dp)
                            .heightIn(max = maxSheetHeight)
                            .fillMaxWidth()
                            .offset { IntOffset(0, dragOffsetPx.roundToInt()) }
                            .clip(sheetShape)
                            .background(c.surface1, sheetShape)
                            .border(FilmlyColors.borderWidth, c.borderSubtle, sheetShape)
                            .clickable(
                                interactionSource = remember { MutableInteractionSource() },
                                indication = null
                            ) { /* 阻止穿透点击到遮罩 */ }
                            .windowInsetsPadding(WindowInsets.navigationBars.union(WindowInsets.ime))
                            .pointerInput(request.assetId) {
                                detectVerticalDragGestures(
                                    onDragEnd = {
                                        if (dragOffsetPx > 80.dp.toPx()) {
                                            model.dismissCompanion()
                                        }
                                        dragOffsetPx = 0f
                                    },
                                    onDragCancel = { dragOffsetPx = 0f },
                                    onVerticalDrag = { _, dragAmount ->
                                        dragOffsetPx = (dragOffsetPx + dragAmount).coerceAtLeast(0f)
                                    }
                                )
                            }
                    ) {
                        CompanionSheetContent(
                            request = request,
                            state = state,
                            ui = ui,
                            onJumpTo = { model.jumpFromCompanion(it) },
                            onOpenAiSettings = { model.openAiSettingsFromCompanion() }
                        )
                    }
                }
            }
        }
    }
}

private val companionStarters = listOf("他是谁？", "前面发生了什么？", "这里为什么这样说？")

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CompanionSheetContent(
    request: PlayerCompanionRequest,
    state: AppState,
    ui: AppUiSnapshot,
    onJumpTo: (Int) -> Unit,
    onOpenAiSettings: () -> Unit
) {
    val c = FilmlyTheme.colors
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val focusRequester = remember { FocusRequester() }
    val aiAccess = configAiAccess(ui)

    var question by remember(request.assetId) { mutableStateOf("") }
    var response by remember(request.assetId) { mutableStateOf<PlayerCompanionAnswer?>(null) }
    var loading by remember(request.assetId) { mutableStateOf(false) }
    var errorMessage by remember(request.assetId) { mutableStateOf<String?>(null) }
    var errorKind by remember(request.assetId) { mutableStateOf<LlmErrorKind?>(null) }
    var lastQuestion by remember(request.assetId) { mutableStateOf("") }
    var pendingConsentQuestion by remember(request.assetId) { mutableStateOf<String?>(null) }

    LaunchedEffect(request.assetId) {
        runCatching { focusRequester.requestFocus() }
    }

    fun executeAsk(text: String, fromStarterOverride: Boolean) {
        if (fromStarterOverride) question = text
        lastQuestion = text
        loading = true
        errorMessage = null
        errorKind = null

        scope.launch {
            try {
                response = state.playerCompanionAnswer(
                    assetId = request.assetId,
                    question = text,
                    positionMs = request.positionMs
                )
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (e: LlmException) {
                errorMessage = e.message
                errorKind = e.kind
            } catch (e: Throwable) {
                val mapped = LlmHttpSupport.mapTransportError(e)
                if (mapped.kind != LlmErrorKind.UNKNOWN) {
                    errorMessage = mapped.message
                    errorKind = mapped.kind
                } else {
                    val safe = LlmHttpSupport.sanitizeErrorText(e.message ?: e.toString())
                    val lower = safe.lowercase()
                    val missingKey = lower.contains("api key") || lower.contains("not configured") || lower.contains("未配置")
                    errorKind = if (missingKey) LlmErrorKind.NOT_CONFIGURED else LlmErrorKind.UNKNOWN
                    errorMessage = when {
                        missingKey -> "尚未配置可用的 AI 服务 Key，请前往 AI 设置完成配置。"
                        safe.isEmpty() -> "伴看回答生成失败，请稍后重试。"
                        else -> "生成失败：$safe"
                    }
                }
            } finally {
                loading = false
            }
        }
    }

    fun ask(override: String? = null) {
        val text = (override ?: question).trim()
        if (text.isEmpty() || loading) return
        if (AndroidAiPrivacyConsent.needsCloudConsent(context, state, ui)) {
            if (override != null) question = override
            pendingConsentQuestion = text
            return
        }
        executeAsk(text, override != null)
    }

    if (pendingConsentQuestion != null) {
        Dialog(
            onDismissRequest = { pendingConsentQuestion = null },
            properties = DialogProperties(usePlatformDefaultWidth = false)
        ) {
            AndroidAiPrivacyConsentDialog(
                providerName = AndroidAiPrivacyConsent.activeProviderName(ui),
                onDecline = { pendingConsentQuestion = null },
                onAccept = {
                    val pending = pendingConsentQuestion
                    pendingConsentQuestion = null
                    AndroidAiPrivacyConsent.markConsented(context)
                    if (!pending.isNullOrEmpty()) {
                        executeAsk(pending, fromStarterOverride = false)
                    }
                }
            )
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(start = 18.dp, top = 12.dp, end = 18.dp, bottom = 18.dp)
    ) {
        // 顶部把手
        Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            Box(
                modifier = Modifier
                    .padding(bottom = 12.dp)
                    .size(width = 36.dp, height = 4.dp)
                    .clip(RoundedCornerShape(2.dp))
                    .background(c.surface3)
            )
        }

        Text(
            text = "AI Companion · ${request.title}",
            color = c.textPrimary,
            style = filmlyTextStyle(16, FontWeight.Bold),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
        Spacer(Modifier.height(4.dp))
        Text(
            text = "仅基于当前播放进度之前的内容回答，严防剧透 · ${PlayerFormatting.formatLongClock(request.positionMs.toLong())}",
            color = c.textMuted,
            style = filmlyTextStyle(12)
        )
        Spacer(Modifier.height(14.dp))

        if (!ui.proState.isUnlocked) {
            CompanionProGateCard(onUnlock = { state.presentAiProPaywall() })
        } else {
            if (aiAccess == ConfigAiAccess.NOT_CONFIGURED) {
                CompanionNotConfiguredBanner(onOpenSettings = onOpenAiSettings)
                Spacer(Modifier.height(12.dp))
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                companionStarters.forEach { starter ->
                    FilmlyChip(
                        label = starter,
                        onClick = if (loading) null else ({ ask(starter) })
                    )
                }
            }
            Spacer(Modifier.height(12.dp))

            // 提问输入框
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .filmlyInsetDecoration(radius = 14.dp)
                    .padding(start = 12.dp, end = 4.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                BasicTextField(
                    value = question,
                    onValueChange = { question = it },
                    singleLine = true,
                    textStyle = filmlyInputTextStyle(14.5, color = c.textPrimary),
                    cursorBrush = SolidColor(c.accent),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                    keyboardActions = KeyboardActions(onSend = { ask() }),
                    modifier = Modifier
                        .weight(1f)
                        .focusRequester(focusRequester)
                        .semantics { testTag = "companion_question_input" },
                    decorationBox = { inner ->
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 13.dp),
                            contentAlignment = Alignment.CenterStart
                        ) {
                            if (question.isEmpty()) {
                                Text(
                                    text = "他是谁？前面发生了什么？",
                                    color = c.textMuted,
                                    style = filmlyInputTextStyle(13.5),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            inner()
                        }
                    }
                )
                Box(
                    modifier = Modifier
                        .size(48.dp)
                        .semantics { testTag = "companion_send_button" }
                        .clickable(enabled = !loading) { ask() },
                    contentAlignment = Alignment.Center
                ) {
                    if (loading) {
                        FilmlyLoadingIndicator(radius = 8.dp)
                    } else {
                        Icon(
                            imageVector = Icons.Rounded.ArrowUpward,
                            contentDescription = "发送",
                            tint = c.accent,
                            modifier = Modifier.size(20.dp)
                        )
                    }
                }
            }

            if (loading) {
                Spacer(Modifier.height(12.dp))
                Row(
                    modifier = Modifier.semantics { testTag = "companion_loading_indicator" },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    FilmlyLoadingIndicator(radius = 7.dp)
                    Text(
                        text = "正在结合已看过的情节与字幕思考…",
                        color = c.textMuted,
                        style = filmlyTextStyle(12.5)
                    )
                }
            }

            val errMsg = errorMessage
            if (errMsg != null) {
                Spacer(Modifier.height(12.dp))
                CompanionErrorBanner(
                    message = errMsg,
                    needsSettings = errorKind == LlmErrorKind.AUTH || errorKind == LlmErrorKind.NOT_CONFIGURED,
                    canRetry = lastQuestion.isNotEmpty(),
                    onOpenSettings = onOpenAiSettings,
                    onRetry = { ask(lastQuestion) }
                )
            }

            val ans = response
            if (ans != null) {
                Spacer(Modifier.height(14.dp))
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .filmlyInsetDecoration(radius = 14.dp)
                        .padding(14.dp)
                ) {
                    SelectionContainer {
                        Text(
                            text = formatCompanionMarkdown(ans.text),
                            color = c.textPrimary,
                            style = filmlyTextStyle(14, lineHeight = 1.55)
                        )
                    }
                }

                if (ans.citations.isNotEmpty()) {
                    Spacer(Modifier.height(12.dp))
                    Text(
                        text = "可回看依据",
                        color = c.textMuted,
                        style = filmlyTextStyle(11.5, FontWeight.Bold)
                    )
                    Spacer(Modifier.height(6.dp))
                    ans.citations.forEach { citation ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { onJumpTo(citation.startMs) }
                                .padding(vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(14.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.PlayCircleOutline,
                                contentDescription = null,
                                tint = c.accent,
                                modifier = Modifier.size(22.dp)
                            )
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = citation.text,
                                    color = c.textPrimary,
                                    style = filmlyTextStyle(13, lineHeight = 1.43),
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    text = PlayerFormatting.formatLongClock(citation.startMs.toLong()),
                                    color = c.textMuted,
                                    style = filmlyTextStyle(11.5, tabularFigures = true)
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun CompanionProGateCard(onUnlock: () -> Unit) {
    val c = FilmlyTheme.colors
    FilmlyCard(
        modifier = Modifier
            .fillMaxWidth()
            .semantics { testTag = "companion_pro_gate" },
        radius = 16.dp,
        glowAccent = true,
        padding = PaddingValues(16.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(Icons.Rounded.AutoAwesome, contentDescription = null, tint = c.accent, modifier = Modifier.size(18.dp))
            Text(
                text = "解锁 Filmly AI Pro 伴看",
                color = c.textPrimary,
                style = filmlyTextStyle(15, FontWeight.Bold)
            )
        }
        Spacer(Modifier.height(8.dp))
        Text(
            text = "一次性买断即可在播放中随时提问剧情脉络与人物关系，严格屏蔽未观看片段，不剧透。",
            color = c.textSecondary,
            style = filmlyTextStyle(13, lineHeight = 1.45)
        )
        Spacer(Modifier.height(14.dp))
        FilmlyButton(
            text = "解锁 AI Pro",
            variant = FilmlyButtonVariant.ACCENT,
            expanded = true,
            tag = "companion_unlock_pro_button",
            onClick = onUnlock
        )
    }
}

@Composable
private fun CompanionNotConfiguredBanner(onOpenSettings: () -> Unit) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .semantics { testTag = "companion_not_configured_banner" }
            .filmlyInsetDecoration(radius = 11.dp)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = "尚未配置模型服务，当前使用本地字幕摘录回答",
            color = c.textSecondary,
            style = filmlyTextStyle(12),
            modifier = Modifier.weight(1f)
        )
        Spacer(Modifier.width(8.dp))
        TextButton(
            onClick = onOpenSettings,
            contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
            modifier = Modifier.semantics { testTag = "companion_open_ai_settings" }
        ) {
            Text(text = "去配置", color = c.accent, style = filmlyTextStyle(12, FontWeight.SemiBold), maxLines = 1, softWrap = false)
        }
    }
}

@Composable
private fun CompanionErrorBanner(
    message: String,
    needsSettings: Boolean,
    canRetry: Boolean,
    onOpenSettings: () -> Unit,
    onRetry: () -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .semantics { testTag = "companion_error_card" }
            .background(c.dangerSoft, shape)
            .border(FilmlyColors.borderWidth, c.danger.copy(alpha = 0.35f), shape)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(Icons.Rounded.ErrorOutline, contentDescription = null, tint = c.danger, modifier = Modifier.size(16.dp))
        Spacer(Modifier.width(8.dp))
        Text(
            text = message,
            color = c.danger,
            style = filmlyTextStyle(12.5, lineHeight = 1.35),
            modifier = Modifier.weight(1f)
        )
        Spacer(Modifier.width(8.dp))
        if (needsSettings) {
            TextButton(
                onClick = onOpenSettings,
                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                modifier = Modifier.semantics { testTag = "companion_error_settings_button" }
            ) {
                Text(text = "前往设置", color = c.accent, style = filmlyTextStyle(12, FontWeight.SemiBold), maxLines = 1, softWrap = false)
            }
        } else if (canRetry) {
            TextButton(
                onClick = onRetry,
                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                modifier = Modifier.semantics { testTag = "companion_error_retry_button" }
            ) {
                Text(text = "重试", color = c.accent, style = filmlyTextStyle(12, FontWeight.SemiBold), maxLines = 1, softWrap = false)
            }
        }
    }
}

/** 轻量渲染加粗（`**...**`）与列表符号，避免在回答卡片里直接显示原始星号。 */
private fun formatCompanionMarkdown(raw: String): AnnotatedString {
    val normalized = raw.replace(Regex("(?m)^\\s*[-*]\\s+"), "• ")
    return buildAnnotatedString {
        var cursor = 0
        val boldRegex = Regex("\\*\\*(.+?)\\*\\*")
        for (match in boldRegex.findAll(normalized)) {
            if (match.range.first > cursor) {
                append(normalized.substring(cursor, match.range.first))
            }
            pushStyle(SpanStyle(fontWeight = FontWeight.Bold))
            append(match.groupValues[1])
            pop()
            cursor = match.range.last + 1
        }
        if (cursor < normalized.length) {
            append(normalized.substring(cursor))
        }
    }
}
