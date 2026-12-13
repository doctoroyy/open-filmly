package com.openfilmly.open_filmly.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.KeyOff
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Menu
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.NoteAlt
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.WifiOff
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.openfilmly.core.agent.AgentErrorKind
import com.openfilmly.core.agent.isPlayable
import com.openfilmly.core.agent.startMs
import com.openfilmly.core.models.AgentConversation
import com.openfilmly.core.models.AgentConversationMessage
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.agentSession
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlyTextField
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTapScale
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.launch
import java.util.Calendar

private const val AGENT_RAIL_WIDTH_DP = 244
private const val AGENT_DETAIL_DRAWER_WIDTH_DP = 310
private const val AGENT_MAX_CONTENT_WIDTH_DP = 760

private fun buildAgentStarterSuggestions(ui: AppUiSnapshot): List<String> {
    val firstResume = ui.continueWatching.firstOrNull()?.media?.title
    val second = if (!firstResume.isNullOrBlank()) {
        "继续播放《$firstResume》"
    } else {
        "推荐几部高分未看的科幻片"
    }
    return listOf(
        "体检我的影视库健康度",
        second,
        "查看已接入片源",
        "/rename 检查命名规范"
    )
}

private fun buildAgentFollowUpSuggestions(
    message: AgentConversationMessage,
    hasPlan: Boolean
): List<String> {
    if (hasPlan) {
        return listOf("先只清理最高优先级几项", "说明这批修改的影响")
    }
    if (message.items.isNotEmpty()) {
        val first = message.items.firstOrNull()
        val firstTitle = first?.title.orEmpty()
        return if (first != null && first.isPlayable && firstTitle.isNotBlank()) {
            listOf("直接播放《$firstTitle》", "从里面挑最值得看的一部", "按相同风格再找几部")
        } else {
            listOf("从里面挑最值得看的一部", "按相同风格再找几部", "整理成智能合集")
        }
    }
    return listOf("查看已接入片源", "查看我的观看记忆与口味")
}

/**
 * Filmly Agent 统一对话工作台（逐个 widget 移植自 Flutter `MediaAgentPage` / Swift `AgentWorkbenchView`）。
 *
 * 收敛找片、体检、观看记忆、智能合集与媒体库整理计划为单一流式会话界面：
 * - 顶栏提供会话历史、标题、Provider/模型快捷切换入口与新对话按钮；
 * - 完整渲染流式与最终 Markdown 回复、折叠工具轨迹、可点击海报横条与审批计划卡片；
 * - 精准区分 9 类错误状态并提供直达操作按钮（去配置、重试、切换模型、解锁 Pro）；
 * - 宽屏（>=820）显示会话侧栏，（>=1120）内联计划详情抽屉；手机走底部弹层。
 */
@Composable
fun AgentChatScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val context = LocalContext.current
    val session = state.agentSession
    val scope = rememberCoroutineScope()
    val config = LocalConfiguration.current
    val isPhone = config.smallestScreenWidthDp < 600
    val isMobile = FilmlyTheme.isMobileLayout
    val compactHeight = config.screenHeightDp < 480

    var inputValue by remember { mutableStateOf(TextFieldValue("")) }
    var expandedResultLists by remember { mutableStateOf<Set<String>>(emptySet()) }
    var resultActionLoading by remember { mutableStateOf<Set<String>>(emptySet()) }
    var resultActionErrors by remember { mutableStateOf<Map<String, String>>(emptyMap()) }
    var detailPlanId by remember { mutableStateOf<String?>(null) }
    var sheetPlanId by remember { mutableStateOf<String?>(null) }
    var dismissedErrorKey by remember { mutableStateOf<String?>(null) }
    var showHistorySheet by remember { mutableStateOf(false) }
    var showProviderDialog by remember { mutableStateOf(false) }
    var showProviderSheet by remember { mutableStateOf(false) }
    var renameTarget by remember { mutableStateOf<AgentConversation?>(null) }
    var renameText by remember { mutableStateOf("") }
    var deleteTarget by remember { mutableStateOf<AgentConversation?>(null) }
    var pendingConsentPrompt by remember { mutableStateOf<String?>(null) }

    val hasApiKey = session.hasApiKey(ui)
    val modeLabel = session.modeLabel(ui)

    val currentErrorSignature = session.errorMessage?.let { msg ->
        "${session.errorKind?.name.orEmpty()}|$msg"
    }
    LaunchedEffect(currentErrorSignature) {
        if (currentErrorSignature != null && dismissedErrorKey != null && dismissedErrorKey != currentErrorSignature) {
            dismissedErrorKey = null
        }
    }
    val showErrorCard = !session.errorMessage.isNullOrBlank() && dismissedErrorKey != currentErrorSignature

    // 启动与路由预置 prompt（对应 Flutter `_bootstrapRouteArgs`）
    LaunchedEffect(state, state.shell.agentEpoch) {
        session.loadConversationsIfNeeded()
        val prompt = state.pendingAgentPrompt?.trim().orEmpty()
        if (prompt.isNotEmpty()) {
            state.pendingAgentPrompt = null
            detailPlanId = null
            dismissedErrorKey = null
            scope.launch { session.loadInitialPrompt(prompt) }
        }
    }

    fun sendPrompt(text: String) {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return
        if (AndroidAiPrivacyConsent.needsCloudConsent(context, state, ui)) {
            pendingConsentPrompt = trimmed
            return
        }
        dismissedErrorKey = null
        scope.launch { session.sendMessage(trimmed) }
    }

    fun startNewConversation() {
        detailPlanId = null
        sheetPlanId = null
        dismissedErrorKey = null
        scope.launch { session.newSession() }
    }

    fun selectConversation(id: String) {
        detailPlanId = null
        sheetPlanId = null
        dismissedErrorKey = null
        scope.launch { session.selectSession(id) }
    }

    fun openAiSettings() {
        state.shellPush(AppDestination.AiSettings())
    }

    fun openProviderSwitcher() {
        if (isMobile) showProviderSheet = true else showProviderDialog = true
    }

    fun retryLastMessage(signature: String) {
        dismissedErrorKey = signature
        scope.launch { session.retryLastMessage() }
    }

    fun activateResultItem(messageId: String, item: AgentResultItem, index: Int) {
        val key = "$messageId:$index"
        if (key in resultActionLoading) return
        resultActionLoading = resultActionLoading + key
        resultActionErrors = resultActionErrors - key
        scope.launch {
            try {
                val mediaId = item.mediaId?.takeIf { it.isNotEmpty() }
                val media = mediaId?.let { id ->
                    state.librarySnapshot.mediaById(id) ?: state.mediaRepository.findById(id)
                }
                if (media == null) {
                    resultActionErrors = resultActionErrors + (key to friendlyAgentError("媒体条目已不存在，可能已被移出媒体库"))
                    return@launch
                }
                if (item.isPlayable && item.startMs != null) {
                    state.openPlayer(media.id, offsetMs = item.startMs!!.toLong())
                } else {
                    state.shellPush(AppDestination.MediaDetail(media.id))
                }
            } finally {
                resultActionLoading = resultActionLoading - key
            }
        }
    }

    BackHandler(enabled = showProviderDialog || renameTarget != null || deleteTarget != null) {
        when {
            renameTarget != null -> renameTarget = null
            deleteTarget != null -> deleteTarget = null
            showProviderDialog -> showProviderDialog = false
        }
    }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .windowInsetsPadding(
                WindowInsets.systemBars.union(WindowInsets.displayCutout)
                    .only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
            )
            .windowInsetsPadding(WindowInsets.navigationBars.union(WindowInsets.ime))
    ) {
        val width = maxWidth
        val railVisible = !isPhone && width >= 820.dp
        val detailRun = detailPlanId?.let { session.planRuns[it] }
        val detailInline = !isPhone && width >= 1120.dp && detailRun != null

        LaunchedEffect(width >= 1120.dp) {
            if (width < 1120.dp && detailPlanId != null) {
                sheetPlanId = detailPlanId
                detailPlanId = null
            }
        }

        fun openPlanDetail(runId: String) {
            if (!isPhone && width >= 1120.dp) {
                detailPlanId = runId
            } else {
                sheetPlanId = runId
            }
        }

        Row(modifier = Modifier.fillMaxSize()) {
            if (railVisible) {
                AgentConversationRail(
                    conversations = session.conversations,
                    activeConversationId = session.conversationId,
                    inSheet = false,
                    onNewConversation = ::startNewConversation,
                    onSelectConversation = ::selectConversation,
                    onRequestRename = { conv ->
                        renameText = conv.title
                        renameTarget = conv
                    },
                    onRequestDelete = { conv -> deleteTarget = conv },
                    modifier = Modifier
                        .width(AGENT_RAIL_WIDTH_DP.dp)
                        .fillMaxHeight()
                )
                AgentHairlineDivider(vertical = true)
            }

            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
            ) {
                AgentTopBar(
                    title = session.activeConversation?.title ?: "Filmly Agent",
                    chipLabel = if (hasApiKey) modeLabel else "本地模式",
                    hasApiKey = hasApiKey,
                    railVisible = railVisible,
                    canPop = state.shellCanPop,
                    isMobile = isMobile,
                    onBack = { state.shellGoBack() },
                    onOpenHistory = { showHistorySheet = true },
                    onOpenProviderSwitcher = ::openProviderSwitcher,
                    onNewConversation = ::startNewConversation
                )
                AgentHairlineDivider(vertical = false)

                AgentConversationCanvas(
                    state = state,
                    ui = ui,
                    compactHeight = compactHeight,
                    expandedResultLists = expandedResultLists,
                    resultActionLoading = resultActionLoading,
                    resultActionErrors = resultActionErrors,
                    dismissedErrorKey = dismissedErrorKey,
                    onSendSuggestion = ::sendPrompt,
                    onStopGeneration = { session.stopGeneration() },
                    onTapResultItem = ::activateResultItem,
                    onPlayResultItem = { item -> scope.launch { session.openPlayback(item) } },
                    onToggleExpandResult = { msgId ->
                        expandedResultLists = if (msgId in expandedResultLists) {
                            expandedResultLists - msgId
                        } else {
                            expandedResultLists + msgId
                        }
                    },
                    onApprovePlan = { plan -> scope.launch { session.approvePlan(plan) } },
                    onCancelPlan = { plan -> scope.launch { session.cancelPlan(plan) } },
                    onUndoPlan = { run -> scope.launch { session.undoPlan(run) } },
                    onOpenPlanDetail = { run -> openPlanDetail(run.id) },
                    onRegenerateMessage = { msgId -> scope.launch { session.regenerateAssistantMessage(msgId) } },
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                )

                if (showErrorCard && currentErrorSignature != null) {
                    AgentErrorCard(
                        errorMessage = session.errorMessage.orEmpty(),
                        errorKind = session.errorKind,
                        isErrorMissingKey = session.isErrorMissingKey,
                        onDismiss = { dismissedErrorKey = currentErrorSignature },
                        onRetry = { retryLastMessage(currentErrorSignature) },
                        onOpenSettings = ::openAiSettings,
                        onSwitchModel = ::openProviderSwitcher,
                        onUnlockPro = {
                            state.presentAiProPaywall {
                                dismissedErrorKey = currentErrorSignature
                            }
                        }
                    )
                }

                if (session.queuedPrompts.isNotEmpty()) {
                    AgentPromptQueueBar(
                        prompts = session.queuedPrompts,
                        onRemove = { session.removeQueuedPrompt(it) },
                        onClear = { session.clearQueuedPrompts() }
                    )
                }

                AgentComposer(
                    value = inputValue,
                    onValueChange = { inputValue = it },
                    isRunning = session.isRunning,
                    hasApiKey = hasApiKey,
                    compactHeight = compactHeight,
                    onSend = ::sendPrompt,
                    onStop = { session.stopGeneration() },
                    onTapModeBadge = ::openAiSettings,
                    onClearSession = ::startNewConversation
                )
            }

            if (detailInline && detailRun != null) {
                AgentHairlineDivider(vertical = true)
                AgentPlanDetailPanel(
                    run = detailRun,
                    isBusy = detailRun.id in session.busyPlanIds,
                    onClose = { detailPlanId = null },
                    onApprove = { scope.launch { session.approvePlan(detailRun.plan) } },
                    onExecute = { scope.launch { session.approvePlan(detailRun.plan) } },
                    onCancel = { scope.launch { session.cancelPlan(detailRun.plan) } },
                    onUndo = { scope.launch { session.undoPlan(detailRun) } },
                    onTapMedia = { mediaId -> state.shellPush(AppDestination.MediaDetail(mediaId)) },
                    onExcludeItem = { mediaId -> scope.launch { session.excludePlanItem(detailRun, mediaId) } },
                    modifier = Modifier
                        .width(AGENT_DETAIL_DRAWER_WIDTH_DP.dp)
                        .fillMaxHeight()
                )
            }
        }

        // ── 底部弹层（会话历史 / 模型切换 / 计划详情） ──
        if (showHistorySheet) {
            AgentBottomSheet(
                heightFraction = 0.76f,
                topRadiusDp = 20,
                onDismiss = { showHistorySheet = false }
            ) { dismiss ->
                AgentConversationRail(
                    conversations = session.conversations,
                    activeConversationId = session.conversationId,
                    inSheet = true,
                    onNewConversation = {
                        dismiss()
                        startNewConversation()
                    },
                    onSelectConversation = { id ->
                        dismiss()
                        selectConversation(id)
                    },
                    onRequestRename = { conv ->
                        dismiss()
                        renameText = conv.title
                        renameTarget = conv
                    },
                    onRequestDelete = { conv ->
                        dismiss()
                        deleteTarget = conv
                    },
                    modifier = Modifier
                        .fillMaxSize()
                        .navigationBarsPadding()
                )
            }
        }

        if (showProviderSheet) {
            AgentBottomSheet(
                heightFraction = null,
                topRadiusDp = 22,
                onDismiss = { showProviderSheet = false }
            ) { dismiss ->
                AgentProviderSwitcherPanel(
                    state = state,
                    ui = ui,
                    isSheet = true,
                    onClose = dismiss,
                    onOpenSettings = {
                        dismiss()
                        openAiSettings()
                    },
                    modifier = Modifier
                        .heightIn(max = this@BoxWithConstraints.maxHeight * 0.72f)
                        .navigationBarsPadding()
                )
            }
        }

        val activeSheetPlanId = sheetPlanId
        val sheetRun = activeSheetPlanId?.let { session.planRuns[it] }
        if (sheetRun != null) {
            AgentBottomSheet(
                heightFraction = 0.80f,
                topRadiusDp = 20,
                onDismiss = { sheetPlanId = null }
            ) { dismiss ->
                AgentPlanDetailPanel(
                    run = sheetRun,
                    isBusy = sheetRun.id in session.busyPlanIds,
                    onClose = dismiss,
                    onApprove = { scope.launch { session.approvePlan(sheetRun.plan) } },
                    onExecute = { scope.launch { session.approvePlan(sheetRun.plan) } },
                    onCancel = { scope.launch { session.cancelPlan(sheetRun.plan) } },
                    onUndo = { scope.launch { session.undoPlan(sheetRun) } },
                    onTapMedia = { mediaId ->
                        dismiss()
                        state.shellPush(AppDestination.MediaDetail(mediaId))
                    },
                    onExcludeItem = { mediaId -> scope.launch { session.excludePlanItem(sheetRun, mediaId) } },
                    modifier = Modifier
                        .fillMaxSize()
                        .navigationBarsPadding()
                )
            }
        }

        // ── 宽屏模型切换对话框 ──
        if (showProviderDialog) {
            Dialog(
                onDismissRequest = { showProviderDialog = false },
                properties = DialogProperties(usePlatformDefaultWidth = false)
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.28f))
                        .pointerInput(Unit) { detectTapGestures { showProviderDialog = false } },
                    contentAlignment = Alignment.Center
                ) {
                    Box(
                        modifier = Modifier
                            .padding(horizontal = 24.dp, vertical = 28.dp)
                            .widthIn(max = 440.dp)
                            .heightIn(max = 560.dp)
                            .pointerInput(Unit) { detectTapGestures { } }
                    ) {
                        AgentProviderSwitcherPanel(
                            state = state,
                            ui = ui,
                            isSheet = false,
                            onClose = { showProviderDialog = false },
                            onOpenSettings = {
                                showProviderDialog = false
                                openAiSettings()
                            }
                        )
                    }
                }
            }
        }

        // ── 重命名对话 ──
        renameTarget?.let { target ->
            fun commitRename() {
                val trimmed = renameText.trim()
                renameTarget = null
                if (trimmed.isNotEmpty()) {
                    scope.launch { session.renameSession(target.id, trimmed) }
                }
            }
            AgentAlertDialog(
                title = "重命名对话",
                onDismiss = { renameTarget = null },
                body = {
                    FilmlyTextField(
                        value = renameText,
                        onValueChange = { renameText = it },
                        placeholder = "输入对话标题",
                        tag = "agent_rename_field",
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                        keyboardActions = KeyboardActions(onDone = { commitRename() })
                    )
                },
                actions = {
                    FilmlyButton(
                        text = "取消",
                        variant = FilmlyButtonVariant.GHOST,
                        height = 36.dp,
                        contentPadding = PaddingValues(horizontal = 14.dp),
                        onClick = { renameTarget = null }
                    )
                    FilmlyButton(
                        text = "保存",
                        variant = FilmlyButtonVariant.PRIMARY,
                        height = 36.dp,
                        contentPadding = PaddingValues(horizontal = 16.dp),
                        onClick = ::commitRename
                    )
                }
            )
        }

        // ── 删除对话确认 ──
        deleteTarget?.let { target ->
            AgentAlertDialog(
                title = "删除此对话？",
                onDismiss = { deleteTarget = null },
                body = {
                    Text(
                        text = "将删除“${target.title}”的本地记录，不影响媒体库与已执行计划。",
                        color = c.textSecondary,
                        style = filmlyTextStyle(13.5, letterSpacing = 0.0)
                    )
                },
                actions = {
                    FilmlyButton(
                        text = "取消",
                        variant = FilmlyButtonVariant.GHOST,
                        height = 36.dp,
                        contentPadding = PaddingValues(horizontal = 14.dp),
                        onClick = { deleteTarget = null }
                    )
                    FilmlyButton(
                        text = "删除",
                        variant = FilmlyButtonVariant.DANGER,
                        height = 36.dp,
                        contentPadding = PaddingValues(horizontal = 16.dp),
                        onClick = {
                            deleteTarget = null
                            detailPlanId = null
                            sheetPlanId = null
                            scope.launch { session.deleteSession(target.id) }
                        }
                    )
                }
            )
        }

        if (pendingConsentPrompt != null) {
            AndroidAiPrivacyConsentDialog(
                providerName = AndroidAiPrivacyConsent.activeProviderName(ui),
                onDecline = { pendingConsentPrompt = null },
                onAccept = {
                    val prompt = pendingConsentPrompt
                    pendingConsentPrompt = null
                    AndroidAiPrivacyConsent.markConsented(context)
                    if (!prompt.isNullOrEmpty()) {
                        dismissedErrorKey = null
                        scope.launch { session.sendMessage(prompt) }
                    }
                }
            )
        }
    }
}

// ───────────────────────────── 顶栏 ─────────────────────────────

@Composable
private fun AgentTopBar(
    title: String,
    chipLabel: String,
    hasApiKey: Boolean,
    railVisible: Boolean,
    canPop: Boolean,
    isMobile: Boolean,
    onBack: () -> Unit,
    onOpenHistory: () -> Unit,
    onOpenProviderSwitcher: () -> Unit,
    onNewConversation: () -> Unit
) {
    val c = FilmlyTheme.colors
    val iconExtent = if (isMobile) 40.dp else 36.dp

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(if (isMobile) 52.dp else 54.dp)
            .background(c.canvas)
            .padding(horizontal = if (isMobile) 8.dp else 20.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (!railVisible) {
            if (canPop) {
                Box(
                    modifier = Modifier
                        .size(iconExtent)
                        .filmlyTag("agent_back_btn")
                        .filmlyClickable(role = Role.Button, onClick = onBack),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Rounded.ChevronLeft,
                        contentDescription = "返回",
                        tint = c.textPrimary,
                        modifier = Modifier.size(24.dp)
                    )
                }
            }
            Box(
                modifier = Modifier
                    .size(iconExtent)
                    .filmlyTag("agent_open_history")
                    .filmlyClickable(role = Role.Button, onClick = onOpenHistory),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.Menu,
                    contentDescription = "会话历史",
                    tint = c.textPrimary,
                    modifier = Modifier.size(20.dp)
                )
            }
        }

        Text(
            text = title,
            color = c.textPrimary,
            style = filmlyTextStyle(16, FontWeight.Bold, letterSpacing = -0.3),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier
                .weight(1f)
                .padding(horizontal = 6.dp)
                .filmlyTag("agent_thread_title")
        )

        Row(
            modifier = Modifier
                .widthIn(max = if (isMobile) 134.dp else 220.dp)
                .filmlyTag("agent_provider_chip")
                .clip(CircleShape)
                .filmlyClickable(role = Role.Button, onClick = onOpenProviderSwitcher)
                .background(c.surface1, CircleShape)
                .border(FilmlyColors.borderWidth, c.borderSubtle, CircleShape)
                .padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                modifier = Modifier
                    .size(6.dp)
                    .background(if (hasApiKey) c.success else c.textMuted, CircleShape)
            )
            Spacer(Modifier.width(6.dp))
            Text(
                text = chipLabel,
                color = c.textPrimary,
                style = filmlyTextStyle(12, FontWeight.SemiBold, letterSpacing = 0.0),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false)
            )
            Spacer(Modifier.width(2.dp))
            Icon(
                imageVector = Icons.Rounded.KeyboardArrowDown,
                contentDescription = null,
                tint = c.textMuted,
                modifier = Modifier.size(16.dp)
            )
        }

        if (!railVisible) {
            Spacer(Modifier.width(4.dp))
            Box(
                modifier = Modifier
                    .size(iconExtent)
                    .filmlyTag("agent_new_conversation")
                    .filmlyClickable(role = Role.Button, onClick = onNewConversation),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.NoteAlt,
                    contentDescription = "新对话",
                    tint = c.textPrimary,
                    modifier = Modifier.size(19.dp)
                )
            }
        }
    }
}

// ───────────────────────────── 会话侧栏 / 历史列表 ─────────────────────────────

internal fun agentDateGroupLabel(updatedAtMs: Long, nowMs: Long = System.currentTimeMillis()): String {
    val nowCal = Calendar.getInstance().apply { timeInMillis = nowMs }
    val targetCal = Calendar.getInstance().apply { timeInMillis = updatedAtMs }
    if (nowCal.get(Calendar.YEAR) == targetCal.get(Calendar.YEAR) &&
        nowCal.get(Calendar.DAY_OF_YEAR) == targetCal.get(Calendar.DAY_OF_YEAR)
    ) {
        return "今天"
    }
    val yesterdayCal = Calendar.getInstance().apply {
        timeInMillis = nowMs
        add(Calendar.DAY_OF_YEAR, -1)
    }
    if (yesterdayCal.get(Calendar.YEAR) == targetCal.get(Calendar.YEAR) &&
        yesterdayCal.get(Calendar.DAY_OF_YEAR) == targetCal.get(Calendar.DAY_OF_YEAR)
    ) {
        return "昨天"
    }
    val diffDays = (nowMs - updatedAtMs) / 86_400_000L
    if (diffDays in 0..6) return "最近 7 天"
    return "更早"
}

private sealed interface HistoryRowEntry {
    data class Header(val title: String) : HistoryRowEntry
    data class Item(val conversation: AgentConversation) : HistoryRowEntry
}

@Composable
private fun AgentConversationRail(
    conversations: List<AgentConversation>,
    activeConversationId: String?,
    inSheet: Boolean,
    onNewConversation: () -> Unit,
    onSelectConversation: (String) -> Unit,
    onRequestRename: (AgentConversation) -> Unit,
    onRequestDelete: (AgentConversation) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val groupedRows = remember(conversations) {
        val entries = ArrayList<HistoryRowEntry>()
        var currentGroup: String? = null
        conversations.forEach { conv ->
            val group = agentDateGroupLabel(conv.updatedAtEpochMs)
            if (group != currentGroup) {
                currentGroup = group
                entries += HistoryRowEntry.Header(group)
            }
            entries += HistoryRowEntry.Item(conv)
        }
        entries
    }

    Column(
        modifier = modifier.background(c.surface1)
    ) {
        Box(modifier = Modifier.padding(start = 14.dp, top = 14.dp, end = 14.dp, bottom = 10.dp)) {
            FilmlyButton(
                text = "新对话",
                icon = Icons.Rounded.Add,
                variant = FilmlyButtonVariant.SECONDARY,
                expanded = true,
                height = 40.dp,
                radius = 10.dp,
                tag = if (inSheet) "agent_sheet_new_conversation" else "agent_new_conversation",
                onClick = onNewConversation
            )
        }
        AgentHairlineDivider(vertical = false)

        if (conversations.isEmpty()) {
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(18.dp),
                contentAlignment = Alignment.TopStart
            ) {
                Text(
                    text = "暂无历史对话",
                    color = c.textMuted,
                    style = filmlyTextStyle(12.5, letterSpacing = 0.0)
                )
            }
        } else {
            LazyColumn(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .filmlyTag("agent_conversation_history")
                    .filmlyBouncingOverscroll(),
                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 8.dp)
            ) {
                itemsIndexed(groupedRows, key = { idx, row ->
                    when (row) {
                        is HistoryRowEntry.Header -> "h_${row.title}_$idx"
                        is HistoryRowEntry.Item -> "c_${row.conversation.id}"
                    }
                }) { _, row ->
                    when (row) {
                        is HistoryRowEntry.Header -> Text(
                            text = row.title,
                            color = c.textMuted,
                            style = filmlyTextStyle(11, FontWeight.SemiBold, letterSpacing = 0.0),
                            modifier = Modifier.padding(start = 10.dp, top = 10.dp, end = 10.dp, bottom = 4.dp)
                        )
                        is HistoryRowEntry.Item -> AgentConversationRow(
                            conversation = row.conversation,
                            active = row.conversation.id == activeConversationId,
                            onSelect = { onSelectConversation(row.conversation.id) },
                            onRename = { onRequestRename(row.conversation) },
                            onDelete = { onRequestDelete(row.conversation) }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun AgentConversationRow(
    conversation: AgentConversation,
    active: Boolean,
    onSelect: () -> Unit,
    onRename: () -> Unit,
    onDelete: () -> Unit
) {
    val c = FilmlyTheme.colors
    var menuExpanded by remember { mutableStateOf(false) }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyTag("agent_conversation_${conversation.id}")
            .clip(RoundedCornerShape(9.dp))
            .background(if (active) c.accentSoft else Color.Transparent, RoundedCornerShape(9.dp))
            .filmlyClickable(role = Role.Button, onClick = onSelect)
            .padding(start = 10.dp, top = 8.dp, end = 4.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = conversation.title,
            color = if (active) c.accent else c.textPrimary,
            style = filmlyTextStyle(13, if (active) FontWeight.SemiBold else FontWeight.Medium, letterSpacing = 0.0),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        Box {
            Box(
                modifier = Modifier
                    .size(36.dp)
                    .filmlyClickable(role = Role.Button) { menuExpanded = true },
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.MoreHoriz,
                    contentDescription = "会话操作",
                    tint = c.textMuted,
                    modifier = Modifier.size(16.dp)
                )
            }
            DropdownMenu(
                expanded = menuExpanded,
                onDismissRequest = { menuExpanded = false },
                containerColor = c.surface1
            ) {
                DropdownMenuItem(
                    text = { Text("重命名", color = c.textPrimary, style = filmlyTextStyle(14)) },
                    onClick = {
                        menuExpanded = false
                        onRename()
                    }
                )
                DropdownMenuItem(
                    text = { Text("删除", color = c.danger, style = filmlyTextStyle(14)) },
                    onClick = {
                        menuExpanded = false
                        onDelete()
                    }
                )
            }
        }
    }
}

// ───────────────────────────── 对话画布与空态 ─────────────────────────────

@Composable
private fun AgentConversationCanvas(
    state: AppState,
    ui: AppUiSnapshot,
    compactHeight: Boolean,
    expandedResultLists: Set<String>,
    resultActionLoading: Set<String>,
    resultActionErrors: Map<String, String>,
    dismissedErrorKey: String?,
    onSendSuggestion: (String) -> Unit,
    onStopGeneration: () -> Unit,
    onTapResultItem: (String, AgentResultItem, Int) -> Unit,
    onPlayResultItem: (AgentResultItem) -> Unit,
    onToggleExpandResult: (String) -> Unit,
    onApprovePlan: (com.openfilmly.core.agent.AgentPlan) -> Unit,
    onCancelPlan: (com.openfilmly.core.agent.AgentPlan) -> Unit,
    onUndoPlan: (com.openfilmly.core.agent.AgentPlanRun) -> Unit,
    onOpenPlanDetail: (com.openfilmly.core.agent.AgentPlanRun) -> Unit,
    onRegenerateMessage: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val session = state.agentSession
    val isMobile = FilmlyTheme.isMobileLayout
    val hPad = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val focusManager = LocalFocusManager.current

    if (session.messages.isEmpty() && !session.hasLiveTurn) {
        val starterSuggestions = remember(ui.continueWatching) { buildAgentStarterSuggestions(ui) }
        AgentEmptyState(
            compact = compactHeight,
            isRunning = session.isRunning,
            suggestions = starterSuggestions,
            onTapSuggestion = onSendSuggestion,
            modifier = modifier
        )
        return
    }

    val listState = rememberLazyListState()
    val hasLive = session.hasLiveTurn
    val totalCount = session.messages.size + if (hasLive) 1 else 0
    val scrollToken = session.messages.size * 10 +
        session.liveToolTraces.size +
        (if (session.isRunning) 1 else 0) +
        (session.liveText.length / 64)

    LaunchedEffect(scrollToken, totalCount) {
        if (totalCount > 0) {
            listState.animateScrollToItem(totalCount - 1)
        }
    }

    val imeBottom = WindowInsets.ime.getBottom(LocalDensity.current)
    var lastImeBottom by remember { mutableIntStateOf(0) }
    LaunchedEffect(imeBottom) {
        if (imeBottom > lastImeBottom && imeBottom > 0 && totalCount > 0) {
            listState.animateScrollToItem(totalCount - 1)
        }
        lastImeBottom = imeBottom
    }

    val dismissKeyboardOnDrag = remember(focusManager) {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (source == NestedScrollSource.UserInput) {
                    focusManager.clearFocus()
                }
                return Offset.Zero
            }
        }
    }

    LazyColumn(
        state = listState,
        modifier = modifier
            .filmlyTag("agent_conversation_thread")
            .nestedScroll(dismissKeyboardOnDrag)
            .filmlyBouncingOverscroll(),
        contentPadding = PaddingValues(horizontal = hPad, vertical = 20.dp)
    ) {
        itemsIndexed(
            items = session.messages,
            key = { _, msg -> msg.id }
        ) { index, msg ->
            AgentPersistedMessageView(
                state = state,
                ui = ui,
                message = msg,
                isLastMessage = index == session.messages.lastIndex,
                dismissedErrorKey = dismissedErrorKey,
                expanded = msg.id in expandedResultLists,
                loadingKeys = resultActionLoading,
                errorMessages = resultActionErrors,
                onTapResultItem = { item, itemIdx -> onTapResultItem(msg.id, item, itemIdx) },
                onPlayResultItem = onPlayResultItem,
                onSendSuggestion = onSendSuggestion,
                onToggleExpandResult = { onToggleExpandResult(msg.id) },
                onApprovePlan = onApprovePlan,
                onCancelPlan = onCancelPlan,
                onUndoPlan = onUndoPlan,
                onOpenPlanDetail = onOpenPlanDetail,
                onRegenerate = { onRegenerateMessage(msg.id) }
            )
        }

        if (hasLive) {
            item(key = "agent_live_turn") {
                AgentLiveTurnView(
                    state = state,
                    ui = ui,
                    expanded = "live" in expandedResultLists,
                    loadingKeys = resultActionLoading,
                    errorMessages = resultActionErrors,
                    onStopGeneration = onStopGeneration,
                    onTapResultItem = { item, itemIdx -> onTapResultItem("live", item, itemIdx) },
                    onPlayResultItem = onPlayResultItem,
                    onToggleExpandResult = { onToggleExpandResult("live") },
                    onApprovePlan = onApprovePlan,
                    onCancelPlan = onCancelPlan,
                    onUndoPlan = onUndoPlan,
                    onOpenPlanDetail = onOpenPlanDetail
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AgentEmptyState(
    compact: Boolean,
    isRunning: Boolean,
    suggestions: List<String>,
    onTapSuggestion: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val hPad = FilmlyMetrics.pageHorizontalPadding(FilmlyTheme.isMobileLayout)
    val focusManager = LocalFocusManager.current

    BoxWithConstraints(modifier = modifier.fillMaxSize()) {
        val viewportHeight = maxHeight
        Column(
            modifier = Modifier
                .fillMaxSize()
                .filmlyTag("agent_conversation_empty")
                .filmlyBouncingOverscroll()
                .verticalScroll(rememberScrollState())
                .pointerInput(Unit) { detectTapGestures { focusManager.clearFocus() } }
                .padding(horizontal = hPad, vertical = if (compact) 14.dp else 32.dp)
                .heightIn(min = (viewportHeight - if (compact) 28.dp else 64.dp).coerceAtLeast(0.dp)),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Column(
                modifier = Modifier.widthIn(max = 580.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text(
                    text = "Filmly Agent",
                    color = c.textPrimary,
                    style = filmlyTextStyle(
                        if (compact) 22 else 28,
                        FontWeight.ExtraBold,
                        lineHeight = 1.25,
                        letterSpacing = -0.7
                    ),
                    textAlign = TextAlign.Center
                )
                Spacer(Modifier.height(if (compact) 4.dp else 8.dp))
                Text(
                    text = "用自然语言找片、体检媒体库或规划整理任务",
                    color = c.textSecondary,
                    style = filmlyTextStyle(14, lineHeight = 1.5, letterSpacing = 0.0),
                    textAlign = TextAlign.Center
                )
                Spacer(Modifier.height(if (compact) 16.dp else 28.dp))
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    suggestions.forEachIndexed { index, suggestion ->
                        AgentSuggestionChip(
                            label = suggestion,
                            enabled = !isRunning,
                            tag = if (index == 0) "slash_audit" else "agent_suggestion_$index",
                            onTap = { onTapSuggestion(suggestion) }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun AgentSuggestionChip(
    label: String,
    enabled: Boolean,
    tag: String,
    onTap: () -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = CircleShape
    Box(
        modifier = Modifier
            .filmlyTag(tag)
            .filmlyTapScale(onClick = if (enabled) onTap else null, pressedScale = 0.95f)
            .filmlyShadow(c.cardShadow, shape)
            .background(c.surface1, shape)
            .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
            .padding(horizontal = 14.dp, vertical = 10.dp)
    ) {
        Text(
            text = label,
            color = c.textPrimary,
            style = filmlyTextStyle(13, FontWeight.SemiBold, letterSpacing = -0.1),
            maxLines = 1,
            softWrap = false,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
private fun AgentPersistedMessageView(
    state: AppState,
    ui: AppUiSnapshot,
    message: AgentConversationMessage,
    isLastMessage: Boolean,
    dismissedErrorKey: String?,
    expanded: Boolean,
    loadingKeys: Set<String>,
    errorMessages: Map<String, String>,
    onTapResultItem: (AgentResultItem, Int) -> Unit,
    onPlayResultItem: (AgentResultItem) -> Unit,
    onSendSuggestion: (String) -> Unit,
    onToggleExpandResult: () -> Unit,
    onApprovePlan: (com.openfilmly.core.agent.AgentPlan) -> Unit,
    onCancelPlan: (com.openfilmly.core.agent.AgentPlan) -> Unit,
    onUndoPlan: (com.openfilmly.core.agent.AgentPlanRun) -> Unit,
    onOpenPlanDetail: (com.openfilmly.core.agent.AgentPlanRun) -> Unit,
    onRegenerate: () -> Unit
) {
    val c = FilmlyTheme.colors
    val session = state.agentSession
    if (message.role == AgentConversationRole.USER) {
        AgentUserBubble(messageId = message.id, text = message.content)
        return
    }

    val content = message.content.trim()
    val isRedundantActiveError = isLastMessage &&
        message.status == AgentConversationMessageStatus.ERROR &&
        session.errorMessage?.trim() == content &&
        dismissedErrorKey == null
    if (isRedundantActiveError && message.toolTraces.isEmpty() && message.items.isEmpty() && message.runId == null) {
        return
    }

    val run = message.runId?.let { session.planRuns[it] }
    val traces = remember(message.toolTraces) {
        message.toolTraces.map { AgentToolTraceViewModel.fromTrace(it) }
    }

    Box(
        modifier = Modifier.fillMaxWidth(),
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = AGENT_MAX_CONTENT_WIDTH_DP.dp)
                .fillMaxWidth()
                .padding(bottom = 22.dp)
                .filmlyTag("agent_message_${message.id}")
        ) {
            if (traces.isNotEmpty()) {
                AgentToolTraceBar(traces = traces, groupId = message.id)
                Spacer(Modifier.height(10.dp))
            }
            if (content.isNotEmpty() && !isRedundantActiveError) {
                AgentMarkdownView(
                    data = content,
                    textColor = if (message.role == AgentConversationRole.SYSTEM) c.danger else c.textPrimary
                )
            }
            if (message.status == AgentConversationMessageStatus.CANCELLED) {
                Spacer(Modifier.height(6.dp))
                Text(
                    text = "已停止生成",
                    color = c.textMuted,
                    style = filmlyTextStyle(11.5, letterSpacing = 0.0)
                )
            }
            if (message.role == AgentConversationRole.ASSISTANT && content.isNotEmpty() && !isRedundantActiveError) {
                Spacer(Modifier.height(6.dp))
                AgentAssistantActionBar(
                    content = content,
                    canRegenerate = !session.isRunning,
                    onRegenerate = onRegenerate
                )
            }
            if (message.items.isNotEmpty()) {
                Spacer(Modifier.height(12.dp))
                AgentPosterStrip(
                    messageId = message.id,
                    items = message.items,
                    expanded = expanded,
                    loadingKeys = loadingKeys,
                    errorMessages = errorMessages,
                    imageCache = state.imageCache,
                    tmdbImageBaseUrl = ui.config.tmdbImageBaseUrl,
                    mediaLookup = { id -> state.librarySnapshot.mediaById(id) ?: ui.allMedia.firstOrNull { it.id == id } },
                    onTapItem = onTapResultItem,
                    onToggleExpand = onToggleExpandResult,
                    onPlayItem = onPlayResultItem
                )
            }
            if (run != null) {
                Spacer(Modifier.height(12.dp))
                AgentPlanCard(
                    run = run,
                    isBusy = run.id in session.busyPlanIds,
                    onApprove = { onApprovePlan(run.plan) },
                    onExecute = { onApprovePlan(run.plan) },
                    onCancel = { onCancelPlan(run.plan) },
                    onUndo = { onUndoPlan(run) },
                    onOpenDetail = { onOpenPlanDetail(run) }
                )
            }
            if (
                isLastMessage &&
                !session.isRunning &&
                message.role == AgentConversationRole.ASSISTANT &&
                message.status != AgentConversationMessageStatus.ERROR
            ) {
                val followUps = remember(message.id, message.items, run != null) {
                    buildAgentFollowUpSuggestions(message, hasPlan = run != null)
                }
                if (followUps.isNotEmpty()) {
                    Spacer(Modifier.height(10.dp))
                    LazyRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        itemsIndexed(followUps) { idx, prompt ->
                            AgentSuggestionChip(
                                label = prompt,
                                enabled = !session.isRunning,
                                tag = "agent_followup_$idx",
                                onTap = { onSendSuggestion(prompt) }
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun AgentLiveTurnView(
    state: AppState,
    ui: AppUiSnapshot,
    expanded: Boolean,
    loadingKeys: Set<String>,
    errorMessages: Map<String, String>,
    onStopGeneration: () -> Unit,
    onTapResultItem: (AgentResultItem, Int) -> Unit,
    onPlayResultItem: (AgentResultItem) -> Unit,
    onToggleExpandResult: () -> Unit,
    onApprovePlan: (com.openfilmly.core.agent.AgentPlan) -> Unit,
    onCancelPlan: (com.openfilmly.core.agent.AgentPlan) -> Unit,
    onUndoPlan: (com.openfilmly.core.agent.AgentPlanRun) -> Unit,
    onOpenPlanDetail: (com.openfilmly.core.agent.AgentPlanRun) -> Unit
) {
    val c = FilmlyTheme.colors
    val session = state.agentSession
    val traces = remember(session.liveToolTraces) {
        session.liveToolTraces.map { AgentToolTraceViewModel.fromLive(it) }
    }
    val liveText = session.liveText.trimEnd()
    val liveRun = session.livePlan?.let { session.planRuns[it.id] }

    Box(
        modifier = Modifier.fillMaxWidth(),
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = AGENT_MAX_CONTENT_WIDTH_DP.dp)
                .fillMaxWidth()
                .padding(bottom = 22.dp)
                .filmlyTag("agent_live_turn")
        ) {
            if (session.liveReasoningText.isNotBlank()) {
                AgentReasoningCard(
                    text = session.liveReasoningText,
                    isStreaming = session.isRunning && liveText.isEmpty()
                )
                Spacer(Modifier.height(10.dp))
            }
            if (traces.isNotEmpty()) {
                AgentToolTraceBar(traces = traces, groupId = "live")
                Spacer(Modifier.height(10.dp))
            }
            if (liveText.isNotEmpty()) {
                AgentMarkdownView(data = liveText, isStreaming = true)
                if (session.isRunning) {
                    Spacer(Modifier.height(8.dp))
                    AgentStreamingPulseBar(onStop = onStopGeneration)
                }
            } else if (session.isRunning) {
                Row(
                    modifier = Modifier.filmlyTag("agent_thinking_indicator"),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    FilmlyLoadingIndicator(radius = 7.dp)
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = session.liveThinkingText ?: "正在思考…",
                        color = c.textMuted,
                        style = filmlyTextStyle(12.5, letterSpacing = 0.0),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
            if (session.liveResultItems.isNotEmpty()) {
                Spacer(Modifier.height(12.dp))
                AgentPosterStrip(
                    messageId = "live",
                    items = session.liveResultItems,
                    expanded = expanded,
                    loadingKeys = loadingKeys,
                    errorMessages = errorMessages,
                    imageCache = state.imageCache,
                    tmdbImageBaseUrl = ui.config.tmdbImageBaseUrl,
                    mediaLookup = { id -> state.librarySnapshot.mediaById(id) ?: ui.allMedia.firstOrNull { it.id == id } },
                    onTapItem = onTapResultItem,
                    onToggleExpand = onToggleExpandResult,
                    onPlayItem = onPlayResultItem
                )
            }
            if (liveRun != null) {
                Spacer(Modifier.height(12.dp))
                AgentPlanCard(
                    run = liveRun,
                    isBusy = liveRun.id in session.busyPlanIds,
                    onApprove = { onApprovePlan(liveRun.plan) },
                    onExecute = { onApprovePlan(liveRun.plan) },
                    onCancel = { onCancelPlan(liveRun.plan) },
                    onUndo = { onUndoPlan(liveRun) },
                    onOpenDetail = { onOpenPlanDetail(liveRun) }
                )
            }
        }
    }
}

@Composable
private fun AgentUserBubble(messageId: String, text: String) {
    val c = FilmlyTheme.colors
    Box(
        modifier = Modifier.fillMaxWidth(),
        contentAlignment = Alignment.Center
    ) {
        Box(
            modifier = Modifier
                .widthIn(max = AGENT_MAX_CONTENT_WIDTH_DP.dp)
                .fillMaxWidth()
                .padding(bottom = 18.dp)
                .filmlyTag("agent_message_$messageId"),
            contentAlignment = Alignment.CenterEnd
        ) {
            Box(
                modifier = Modifier
                    .widthIn(max = 540.dp)
                    .background(c.accent, RoundedCornerShape(18.dp))
                    .padding(horizontal = 14.dp, vertical = 10.dp)
            ) {
                SelectionContainer {
                    Text(
                        text = text,
                        color = c.onAccent,
                        style = filmlyTextStyle(
                            14.5,
                            FontWeight.Medium,
                            lineHeight = 1.45,
                            letterSpacing = 0.0,
                            color = c.onAccent
                        )
                    )
                }
            }
        }
    }
}

// ───────────────────────────── 错误卡片 ─────────────────────────────

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AgentErrorCard(
    errorMessage: String,
    errorKind: AgentErrorKind?,
    isErrorMissingKey: Boolean,
    onDismiss: () -> Unit,
    onRetry: () -> Unit,
    onOpenSettings: () -> Unit,
    onSwitchModel: () -> Unit,
    onUnlockPro: () -> Unit
) {
    val c = FilmlyTheme.colors
    val hPad = FilmlyMetrics.pageHorizontalPadding(FilmlyTheme.isMobileLayout)
    val effectiveKind = if ((errorKind == null || errorKind == AgentErrorKind.UNKNOWN) && isErrorMissingKey) {
        AgentErrorKind.NOT_CONFIGURED
    } else {
        errorKind ?: AgentErrorKind.UNKNOWN
    }

    val (title, icon) = when (effectiveKind) {
        AgentErrorKind.AUTH -> "API Key 无效或无访问权限" to Icons.Rounded.KeyOff
        AgentErrorKind.RATE_LIMIT -> "请求限流或配额已耗尽" to Icons.Rounded.Speed
        AgentErrorKind.NETWORK -> "无法连接到模型服务" to Icons.Rounded.WifiOff
        AgentErrorKind.TIMEOUT -> "连接模型服务超时" to Icons.Rounded.Schedule
        AgentErrorKind.NOT_CONFIGURED -> "尚未配置 AI 服务" to Icons.Rounded.Tune
        AgentErrorKind.NOT_ENTITLED -> "需要解锁 Filmly AI Pro" to Icons.Rounded.Lock
        AgentErrorKind.BAD_REQUEST -> "模型请求参数有误" to Icons.Rounded.ErrorOutline
        AgentErrorKind.SERVER -> "模型服务暂时异常" to Icons.Rounded.CloudOff
        AgentErrorKind.UNKNOWN -> "对话未能完成" to Icons.Rounded.ErrorOutline
    }

    val shape = RoundedCornerShape(14.dp)
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = hPad, end = hPad, bottom = 6.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = AGENT_MAX_CONTENT_WIDTH_DP.dp)
                .fillMaxWidth()
                .filmlyTag("agent_error_card")
                .filmlyShadow(c.cardShadow, shape)
                .background(c.surface1, shape)
                .border(FilmlyColors.borderWidth, c.danger.copy(alpha = 0.35f), shape)
                .padding(start = 14.dp, top = 11.dp, end = 10.dp, bottom = 11.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = c.danger,
                    modifier = Modifier.size(16.dp)
                )
                Spacer(Modifier.width(7.dp))
                Text(
                    text = title,
                    color = c.textPrimary,
                    style = filmlyTextStyle(13, FontWeight.Bold, letterSpacing = 0.0),
                    modifier = Modifier.weight(1f)
                )
                Box(
                    modifier = Modifier
                        .size(26.dp)
                        .filmlyClickable(role = Role.Button, onClick = onDismiss),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = "关闭提示",
                        tint = c.textMuted,
                        modifier = Modifier.size(16.dp)
                    )
                }
            }

            Spacer(Modifier.height(4.dp))
            SelectionContainer {
                Text(
                    text = errorMessage.trim(),
                    color = c.danger,
                    style = filmlyTextStyle(12.5, lineHeight = 1.4, letterSpacing = 0.0, color = c.danger),
                    modifier = Modifier.filmlyTag("agent_error_text")
                )
            }

            Spacer(Modifier.height(10.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                when (effectiveKind) {
                    AgentErrorKind.AUTH -> ErrorActionButton("前往 AI 设置", primary = true, tag = "agent_error_action_settings", onClick = onOpenSettings)
                    AgentErrorKind.RATE_LIMIT -> {
                        ErrorActionButton("重试", primary = true, tag = "agent_error_action_retry", onClick = onRetry)
                        ErrorActionButton("切换模型", primary = false, tag = "agent_error_action_switch_model", onClick = onSwitchModel)
                    }
                    AgentErrorKind.NETWORK,
                    AgentErrorKind.TIMEOUT,
                    AgentErrorKind.SERVER,
                    AgentErrorKind.UNKNOWN -> ErrorActionButton("重试", primary = true, tag = "agent_error_action_retry", onClick = onRetry)
                    AgentErrorKind.BAD_REQUEST -> {
                        ErrorActionButton("重试", primary = false, tag = "agent_error_action_retry", onClick = onRetry)
                        ErrorActionButton("前往 AI 设置", primary = true, tag = "agent_error_action_settings", onClick = onOpenSettings)
                    }
                    AgentErrorKind.NOT_CONFIGURED -> ErrorActionButton("配置 AI 服务", primary = true, tag = "agent_error_action_settings", onClick = onOpenSettings)
                    AgentErrorKind.NOT_ENTITLED -> ErrorActionButton("立即解锁 Pro", primary = true, tag = "agent_error_action_unlock_pro", onClick = onUnlockPro)
                }
            }
        }
    }
}

@Composable
private fun ErrorActionButton(
    label: String,
    primary: Boolean,
    tag: String,
    onClick: () -> Unit
) {
    FilmlyButton(
        text = label,
        onClick = onClick,
        variant = if (primary) FilmlyButtonVariant.PRIMARY else FilmlyButtonVariant.SECONDARY,
        tag = tag,
        height = 32.dp,
        radius = 9.dp,
        contentPadding = PaddingValues(horizontal = 12.dp)
    )
}

// ───────────────────────────── 通用弹层与弹窗 ─────────────────────────────

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AgentBottomSheet(
    heightFraction: Float?,
    topRadiusDp: Int,
    onDismiss: () -> Unit,
    content: @Composable ColumnScope.(dismiss: () -> Unit) -> Unit
) {
    val c = FilmlyTheme.colors
    val scope = rememberCoroutineScope()
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val screenHeight = LocalConfiguration.current.screenHeightDp.dp
    val dismiss: () -> Unit = {
        scope.launch { sheetState.hide() }.invokeOnCompletion { onDismiss() }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        shape = RoundedCornerShape(topStart = topRadiusDp.dp, topEnd = topRadiusDp.dp),
        containerColor = c.surface1,
        contentColor = c.textPrimary,
        tonalElevation = 0.dp,
        scrimColor = Color.Black.copy(alpha = 0.54f),
        dragHandle = null,
        contentWindowInsets = { WindowInsets(0, 0, 0, 0) }
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .then(
                    if (heightFraction != null) Modifier.height(screenHeight * heightFraction)
                    else Modifier
                )
        ) {
            content(dismiss)
        }
    }
}

@Composable
private fun AgentAlertDialog(
    title: String,
    onDismiss: () -> Unit,
    body: @Composable () -> Unit,
    actions: @Composable () -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(18.dp)
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.54f))
                .pointerInput(Unit) { detectTapGestures { onDismiss() } },
            contentAlignment = Alignment.Center
        ) {
            Column(
                modifier = Modifier
                    .padding(horizontal = 40.dp)
                    .widthIn(max = 420.dp)
                    .fillMaxWidth()
                    .pointerInput(Unit) { detectTapGestures { } }
                    .filmlyShadow(c.floatingShadow, shape)
                    .background(c.surface1, shape)
                    .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
                    .padding(24.dp)
            ) {
                Text(
                    text = title,
                    color = c.textPrimary,
                    style = filmlyTextStyle(20, FontWeight.Bold, letterSpacing = 0.0)
                )
                Spacer(Modifier.height(16.dp))
                body()
                Spacer(Modifier.height(24.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)
                ) {
                    actions()
                }
            }
        }
    }
}

@Composable
private fun AgentHairlineDivider(vertical: Boolean) {
    val dividerColor = FilmlyTheme.colors.divider
    if (vertical) {
        Box(
            modifier = Modifier
                .fillMaxHeight()
                .width(1.dp)
                .drawBehind {
                    drawLine(
                        color = dividerColor,
                        start = Offset(size.width / 2f, 0f),
                        end = Offset(size.width / 2f, size.height),
                        strokeWidth = 0.5.dp.toPx()
                    )
                }
        )
    } else {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(1.dp)
                .drawBehind {
                    drawLine(
                        color = dividerColor,
                        start = Offset(0f, size.height / 2f),
                        end = Offset(size.width, size.height / 2f),
                        strokeWidth = 0.5.dp.toPx()
                    )
                }
        )
    }
}

private fun friendlyAgentError(raw: String): String {
    val trimmed = raw.trim()
    return if (trimmed.length <= 48) trimmed else "${trimmed.take(45)}…"
}
