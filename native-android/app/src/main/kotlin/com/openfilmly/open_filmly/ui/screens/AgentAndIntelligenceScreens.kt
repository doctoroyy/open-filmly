package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.LockOpen
import androidx.compose.material.icons.rounded.Restore
import androidx.compose.material.icons.rounded.Terminal
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.agent.AgentSlashCommand
import com.openfilmly.core.database.maskSecret
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyIconPlate
import com.openfilmly.open_filmly.ui.design.FilmlySectionHeader
import com.openfilmly.open_filmly.ui.design.FilmlyStatusBadge
import com.openfilmly.open_filmly.ui.design.FilmlySwitch
import com.openfilmly.open_filmly.ui.design.FilmlyTextField
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyTypography

/**
 * 媒体助手 Agent 工作台（斜杠快捷指令 /audit /collections /memory /clean /clear + 变更快照回滚）。
 */
@Composable
fun AgentChatScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    var promptInput by remember { mutableStateOf("") }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(horizontal = 18.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // 顶部返回栏
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(999.dp))
                    .background(c.surface)
                    .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                    .clickable { state.closeOverlay() }
                    .padding(horizontal = 12.dp, vertical = 7.dp)
                    .semantics { testTag = "agent_back_btn" },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "返回", tint = c.inkPrimary, modifier = Modifier.size(18.dp))
                Spacer(modifier = Modifier.width(5.dp))
                Text(text = "返回", color = c.inkPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
            }
            Text(text = "媒体库 Agent 管家", color = c.inkPrimary, style = FilmlyTypography.sectionHeading)
            FilmlyStatusBadge(text = if (ui.proState.developerBypassEnabled) "调试免付费" else "AI Pro", accent = true)
        }

        // 斜杠命令快捷栏
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            AgentSlashCommand.entries.forEach { cmd ->
                Row(
                    modifier = Modifier
                        .clip(RoundedCornerShape(999.dp))
                        .background(c.surface)
                        .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                        .clickable { state.sendAgentMessage(cmd.command) }
                        .padding(horizontal = 12.dp, vertical = 7.dp)
                        .semantics { testTag = "slash_${cmd.command.removePrefix("/")}" },
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Rounded.Terminal, contentDescription = null, tint = c.accent, modifier = Modifier.size(14.dp))
                    Spacer(modifier = Modifier.width(5.dp))
                    Text(text = "${cmd.command} ${cmd.title}", color = c.inkPrimary, fontSize = 12.sp, fontWeight = FontWeight.Medium)
                }
            }
        }

        // 对话消息流
        Column(
            modifier = Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            if (ui.agentMessages.isEmpty()) {
                FilmlyCard(modifier = Modifier.fillMaxWidth()) {
                    Text(text = "欢迎使用 Open Filmly 媒体库管家", color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                    Spacer(modifier = Modifier.height(6.dp))
                    Text(
                        text = "你可以点击上方 /audit 对本地与 NAS 片库执行全景体检，或者用 /clean 安全规范化命名（带一键快照回滚）。",
                        color = c.inkSecondary,
                        style = FilmlyTypography.body
                    )
                }
            }

            ui.agentMessages.forEach { msg ->
                val isUser = msg.role == AgentConversationRole.USER
                FilmlyCard(
                    modifier = Modifier.fillMaxWidth(),
                    elevated = !isUser,
                    padding = PaddingValues(14.dp)
                ) {
                    Text(
                        text = if (isUser) "你" else "OPEN FILMLY AGENT",
                        color = if (isUser) c.inkMuted else c.accent,
                        style = FilmlyTypography.micro
                    )
                    Spacer(modifier = Modifier.height(4.dp))
                    Text(text = msg.content, color = c.inkPrimary, style = FilmlyTypography.body)

                    if (msg.toolTraces.isNotEmpty()) {
                        Spacer(modifier = Modifier.height(8.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            msg.toolTraces.forEach { tr ->
                                FilmlyStatusBadge(text = "${tr.toolName}: ${tr.outputSummary}")
                            }
                        }
                    }

                    if (msg.actions.isNotEmpty()) {
                        Spacer(modifier = Modifier.height(10.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            msg.actions.forEach { act ->
                                FilmlyButton(
                                    text = act.label,
                                    variant = if (act.actionType == "rollback_run") FilmlyButtonVariant.DESTRUCTIVE else FilmlyButtonVariant.SECONDARY,
                                    onClick = {
                                        when (act.actionType) {
                                            "apply_run" -> act.targetId?.let { state.applyAgentRun(it) }
                                            "rollback_run" -> act.targetId?.let { state.rollbackAgentRun(it) }
                                            "open_media" -> act.targetId?.let {
                                                state.closeOverlay()
                                                state.openDetail(it)
                                            }
                                        }
                                    }
                                )
                            }
                        }
                    }
                }
            }
        }

        // 输入提交框
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            FilmlyTextField(
                value = promptInput,
                onValueChange = { promptInput = it },
                placeholder = "输入指令（如 /audit 或 帮我找诺兰科幻片）",
                modifier = Modifier.weight(1f),
                tag = "agent_input_field"
            )
            FilmlyButton(
                text = if (ui.agentBusy) "…" else "发送",
                icon = Icons.AutoMirrored.Rounded.Send,
                onClick = {
                    val q = promptInput
                    promptInput = ""
                    state.sendAgentMessage(q)
                },
                tag = "agent_send_btn"
            )
        }
    }
}

/**
 * 11 家多大模型供应商集成与连通性检测页。
 */
@Composable
fun AiProviderSettingsScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val effectiveLlm = ui.config.effectiveLlmSettings
    var selectedId by remember(effectiveLlm.activeProviderId) { mutableStateOf(effectiveLlm.activeProviderId) }
    val preset = LlmProviderPresets.byIdOrCustom(selectedId)
    val existingCfg = effectiveLlm.providers[selectedId] ?: LlmProviderConfig()

    var apiKeyInput by remember(selectedId) { mutableStateOf(existingCfg.apiKey) }
    var baseUrlInput by remember(selectedId) { mutableStateOf(existingCfg.baseUrl.ifBlank { preset.defaultBaseUrl }) }
    var modelInput by remember(selectedId) { mutableStateOf(existingCfg.model.ifBlank { preset.defaultModel }) }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding()
            .navigationBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(999.dp))
                    .background(c.surface)
                    .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                    .clickable { state.closeOverlay() }
                    .padding(horizontal = 12.dp, vertical = 7.dp)
                    .semantics { testTag = "ai_settings_back_btn" },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "返回", tint = c.inkPrimary, modifier = Modifier.size(18.dp))
                Spacer(modifier = Modifier.width(5.dp))
                Text(text = "返回", color = c.inkPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
            }
            Text(text = "多模型 AI 服务商", color = c.inkPrimary, style = FilmlyTypography.sectionHeading)
            FilmlyStatusBadge(text = "${LlmProviderPresets.all.size} 家预设", accent = true)
        }

        FilmlySectionHeader(
            title = "选择激活模型供应商",
            subtitle = "支持 Gemini、OpenAI、Anthropic 及全部国产与本地 Ollama 端点"
        )

        // 11 家供应商网格标签
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            LlmProviderPresets.all.chunked(3).forEach { rowPresets ->
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    rowPresets.forEach { p ->
                        val isSelected = p.id == selectedId
                        val configured = !effectiveLlm.providers[p.id]?.apiKey.isNullOrBlank() || !p.requiresApiKey
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .clip(RoundedCornerShape(12.dp))
                                .background(if (isSelected) c.accent else c.surface)
                                .border(1.dp, if (isSelected) Color.Transparent else c.hairline, RoundedCornerShape(12.dp))
                                .clickable { selectedId = p.id }
                                .padding(horizontal = 8.dp, vertical = 10.dp)
                                .semantics { testTag = "provider_chip_${p.id}" },
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                text = if (configured && !isSelected) "● ${p.displayName}" else p.displayName,
                                color = if (isSelected) c.onAccent else c.inkPrimary,
                                fontSize = 12.sp,
                                fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Medium,
                                maxLines = 1
                            )
                        }
                    }
                    repeat(3 - rowPresets.size) {
                        Spacer(modifier = Modifier.weight(1f))
                    }
                }
            }
        }

        // 参数表单卡片
        FilmlyCard(modifier = Modifier.fillMaxWidth(), elevated = true) {
            Text(text = "${preset.displayName} 接入参数", color = c.inkPrimary, style = FilmlyTypography.sectionHeading)
            Spacer(modifier = Modifier.height(4.dp))
            Text(
                text = if (preset.requiresApiKey) "密钥仅存放在 Android Keystore，数据库导出不会明文携带" else "本地推理无需 API Key",
                color = c.inkSecondary,
                style = FilmlyTypography.caption
            )
            Spacer(modifier = Modifier.height(12.dp))

            if (preset.requiresApiKey) {
                FilmlyTextField(
                    value = apiKeyInput,
                    onValueChange = { apiKeyInput = it },
                    placeholder = if (existingCfg.apiKey.isNotBlank()) "已保存 (${maskSecret(existingCfg.apiKey)})" else "输入 API Key",
                    tag = "ai_key_input"
                )
                Spacer(modifier = Modifier.height(10.dp))
            }

            FilmlyTextField(
                value = baseUrlInput,
                onValueChange = { baseUrlInput = it },
                placeholder = "Base URL"
            )
            Spacer(modifier = Modifier.height(10.dp))

            FilmlyTextField(
                value = modelInput,
                onValueChange = { modelInput = it },
                placeholder = "模型名称（如 ${preset.defaultModel.ifBlank { "gpt-4o-mini" }}）"
            )

            if (preset.suggestedModels.isNotEmpty()) {
                Spacer(modifier = Modifier.height(10.dp))
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    preset.suggestedModels.forEach { m ->
                        Box(
                            modifier = Modifier
                                .clip(RoundedCornerShape(999.dp))
                                .background(c.surfaceMuted)
                                .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                                .clickable { modelInput = m }
                                .padding(horizontal = 10.dp, vertical = 5.dp)
                        ) {
                            Text(text = m, color = c.inkSecondary, style = FilmlyTypography.micro)
                        }
                    }
                }
            }

            Spacer(modifier = Modifier.height(14.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                FilmlyButton(
                    text = "保存配置",
                    onClick = { state.saveLlmProvider(selectedId, apiKeyInput, baseUrlInput, modelInput) },
                    modifier = Modifier.weight(1f),
                    tag = "ai_save_btn"
                )
                FilmlyButton(
                    text = "连通测试",
                    variant = FilmlyButtonVariant.SECONDARY,
                    onClick = { state.testLlmConnection(selectedId, apiKeyInput, baseUrlInput, modelInput) },
                    modifier = Modifier.weight(1f),
                    tag = "ai_test_btn"
                )
            }

            if (ui.llmTestMessage.isNotBlank()) {
                Spacer(modifier = Modifier.height(10.dp))
                Text(text = ui.llmTestMessage, color = c.accent, style = FilmlyTypography.caption)
            }
        }
    }
}

/**
 * AI Pro 一次性买断权益与付费解锁页（支持 Google Play 买断 + 恢复购买 + 开发者免付费调试）。
 */
@Composable
fun AiProPaywallScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val benefits = listOf(
        "Ask Filmly 全库台词与剧情毫秒级语义定位",
        "播放器内无剧透 AI 伴看（严格按进度封锁后续剧透）",
        "媒体库 Agent 管家（/audit /clean 快照安全回滚）",
        "个人观影记忆轨迹与智能专题片单自动策展",
        "支持自带全部 11 家 AI 服务商 Key，本地隐私零抽成"
    )

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding()
            .navigationBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(text = "OPEN FILMLY PRO", color = c.accent, style = FilmlyTypography.micro)
            Box(
                modifier = Modifier
                    .size(34.dp)
                    .clip(RoundedCornerShape(999.dp))
                    .background(c.surface)
                    .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                    .clickable { state.closeOverlay() }
                    .semantics { testTag = "paywall_close_btn" },
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.Rounded.Close, contentDescription = "关闭", tint = c.inkPrimary, modifier = Modifier.size(18.dp))
            }
        }

        FilmlyCard(modifier = Modifier.fillMaxWidth(), elevated = true) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                FilmlyIconPlate(icon = Icons.Rounded.AutoAwesome, size = 44.dp)
                Column {
                    Text(text = "Open Filmly AI Pro", color = c.inkPrimary, style = FilmlyTypography.screenTitle)
                    Text(text = "一次买断，永久解锁全端智能影库矩阵", color = c.inkSecondary, style = FilmlyTypography.caption)
                }
            }
            Spacer(modifier = Modifier.height(14.dp))
            benefits.forEach { item ->
                Row(
                    modifier = Modifier.padding(vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(Icons.Rounded.CheckCircle, contentDescription = null, tint = c.accent, modifier = Modifier.size(16.dp))
                    Text(text = item, color = c.inkPrimary, style = FilmlyTypography.body)
                }
            }
        }

        FilmlyCard(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column {
                    Text(text = "当前授权状态", color = c.inkSecondary, style = FilmlyTypography.caption)
                    Spacer(modifier = Modifier.height(2.dp))
                    Text(text = ui.proState.accessSource.label, color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                }
                FilmlyStatusBadge(
                    text = if (ui.proState.isUnlocked) "已激活" else ui.proState.displayPrice,
                    accent = true
                )
            }
            if (ui.proState.lastStatusMessage.isNotBlank()) {
                Spacer(modifier = Modifier.height(8.dp))
                Text(text = ui.proState.lastStatusMessage, color = c.accent, style = FilmlyTypography.caption)
            }
        }

        if (!ui.proState.isUnlocked) {
            FilmlyButton(
                text = "一次性永久解锁（${ui.proState.displayPrice}）",
                icon = Icons.Rounded.LockOpen,
                onClick = { state.purchaseProLifetime() },
                modifier = Modifier.fillMaxWidth(),
                tag = "paywall_buy_btn"
            )
            FilmlyButton(
                text = "恢复过往购买记录",
                icon = Icons.Rounded.Restore,
                variant = FilmlyButtonVariant.SECONDARY,
                onClick = { state.restoreProPurchases() },
                modifier = Modifier.fillMaxWidth(),
                tag = "paywall_restore_btn"
            )
        } else {
            FilmlyButton(
                text = "立即进入 AI 管家",
                icon = Icons.Rounded.AutoAwesome,
                onClick = { state.openAgentUnchecked() },
                modifier = Modifier.fillMaxWidth()
            )
        }

        // 开发者调试免付费快速开关
        FilmlyCard(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(text = "开发者调试免付费开关", color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                    Text(
                        text = "调试与真机验证期间免付款直通全部 AI 实验室功能",
                        color = c.inkSecondary,
                        style = FilmlyTypography.caption
                    )
                }
                FilmlySwitch(
                    checked = ui.proState.developerBypassEnabled,
                    onCheckedChange = { state.setDeveloperBypass(it) },
                    tag = "paywall_dev_bypass_switch"
                )
            }
        }
    }
}
