package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.agentSaveLlmCredentialAndActivate
import com.openfilmly.open_filmly.state.agentSetActiveLlmProvider
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyInsetDecoration
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.launch

/**
 * Agent 顶栏的 Provider / 模型快捷切换面板（桌面为居中对话框，移动端为底部弹层）。
 * 移植自 Flutter `_ProviderSwitcherPanel` / Swift `AgentProviderSwitcherPanel`。
 */
@Composable
fun AgentProviderSwitcherPanel(
    state: AppState,
    ui: AppUiSnapshot,
    isSheet: Boolean,
    onClose: () -> Unit,
    onOpenSettings: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val scope = rememberCoroutineScope()
    val settings = ui.config.effectiveLlmSettings
    val configuredIds = settings.configuredProviderIds

    val panelModifier = if (isSheet) {
        modifier.fillMaxWidth()
    } else {
        val shape = RoundedCornerShape(20.dp)
        modifier
            .fillMaxWidth()
            .filmlyShadow(c.floatingShadow, shape)
            .background(c.surface1, shape)
            .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
    }

    Column(
        modifier = panelModifier
            .filmlyTag("agent_provider_switcher")
            .padding(start = 18.dp, top = if (isSheet) 10.dp else 18.dp, end = 18.dp, bottom = 16.dp)
    ) {
        if (isSheet) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 12.dp),
                contentAlignment = Alignment.Center
            ) {
                Box(
                    modifier = Modifier
                        .size(width = 36.dp, height = 4.dp)
                        .background(c.surface3, RoundedCornerShape(2.dp))
                )
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = "切换模型服务",
                color = c.textPrimary,
                style = filmlyTextStyle(16.5, FontWeight.Bold, letterSpacing = -0.3),
                modifier = Modifier.weight(1f)
            )
            Box(
                modifier = Modifier
                    .size(32.dp)
                    .filmlyClickable(role = Role.Button, onClick = onClose),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = "关闭",
                    tint = c.textMuted,
                    modifier = Modifier.size(18.dp)
                )
            }
        }

        Spacer(Modifier.height(4.dp))
        Text(
            text = "可直接在已配置的服务商或推荐模型间切换。",
            color = c.textMuted,
            style = filmlyTextStyle(12, letterSpacing = 0.0)
        )
        Spacer(Modifier.height(12.dp))

        if (configuredIds.isEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .filmlyInsetDecoration(radius = 12.dp)
                    .padding(14.dp)
            ) {
                Text(
                    text = "当前还没有已配置凭证的模型服务商。请先前往 AI 服务配置页填入 API Key 或连接本地 Ollama。",
                    color = c.textSecondary,
                    style = filmlyTextStyle(12.5, lineHeight = 1.45, letterSpacing = 0.0)
                )
            }
        } else {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .then(if (isSheet) Modifier.weight(1f, fill = false) else Modifier.heightIn(max = 360.dp))
                    .filmlyBouncingOverscroll()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                configuredIds.forEach { id ->
                    ProviderSwitcherCard(
                        id = id,
                        settings = settings,
                        onSelectProvider = {
                            scope.launch {
                                state.agentSetActiveLlmProvider(id)
                                onClose()
                            }
                        },
                        onSelectModel = { model, resolved ->
                            scope.launch {
                                state.agentSaveLlmCredentialAndActivate(
                                    providerId = id,
                                    credential = LlmProviderConfig(
                                        apiKey = resolved.apiKey,
                                        baseUrl = resolved.baseUrl,
                                        model = model
                                    )
                                )
                                onClose()
                            }
                        }
                    )
                }
            }
        }

        Spacer(Modifier.height(14.dp))
        FilmlyButton(
            text = if (configuredIds.isEmpty()) "前往配置 AI 服务" else "管理 AI 服务设置",
            icon = Icons.Rounded.Tune,
            variant = if (configuredIds.isEmpty()) FilmlyButtonVariant.PRIMARY else FilmlyButtonVariant.SECONDARY,
            expanded = true,
            tag = "agent_switcher_open_settings",
            onClick = onOpenSettings
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ProviderSwitcherCard(
    id: String,
    settings: LlmSettings,
    onSelectProvider: () -> Unit,
    onSelectModel: (String, LlmProviderConfig) -> Unit
) {
    val c = FilmlyTheme.colors
    val preset = LlmProviderPresets.byIdOrCustom(id)
    val resolved = settings.resolveCredential(id)
    val active = settings.activeProviderId == id
    val currentModel = resolved?.model?.takeIf { it.isNotEmpty() } ?: preset.defaultModel
    val models = buildList {
        if (currentModel.isNotEmpty()) add(currentModel)
        preset.suggestedModels.forEach { if (it !in this) add(it) }
    }
    val shape = RoundedCornerShape(13.dp)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(if (active) c.accentSoft else c.surface2, shape)
            .then(
                if (active) Modifier.border(FilmlyColors.borderWidth, c.accent, shape) else Modifier
            )
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .filmlyTag("agent_switch_provider_${preset.id}")
                .filmlyClickable(role = Role.Button, onClick = onSelectProvider),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                modifier = Modifier
                    .size(7.dp)
                    .background(if (active) c.accent else c.success, CircleShape)
            )
            Spacer(Modifier.width(8.dp))
            Text(
                text = preset.displayName,
                color = if (active) c.accent else c.textPrimary,
                style = filmlyTextStyle(14, FontWeight.Bold, letterSpacing = 0.0),
                modifier = Modifier.weight(1f)
            )
            Text(
                text = if (active) "当前使用" else "切换",
                color = if (active) c.accent else c.textSecondary,
                style = filmlyTextStyle(11.5, FontWeight.SemiBold, letterSpacing = 0.0)
            )
        }

        if (models.isNotEmpty() && resolved != null) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                models.forEach { model ->
                    val selected = active && currentModel == model
                    SwitcherModelChip(
                        label = model,
                        selected = selected,
                        tag = "agent_switch_model_${preset.id}_$model",
                        onTap = { onSelectModel(model, resolved) }
                    )
                }
            }
        }
    }
}

@Composable
private fun SwitcherModelChip(
    label: String,
    selected: Boolean,
    tag: String,
    onTap: () -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = CircleShape
    Box(
        modifier = Modifier
            .filmlyTag(tag)
            .clip(shape)
            .filmlyClickable(role = Role.Button, onClick = onTap)
            .background(if (selected) c.accent else c.surface1, shape)
            .border(FilmlyColors.borderWidth, if (selected) c.accent else c.borderSubtle, shape)
            .padding(horizontal = 9.dp, vertical = 4.dp)
    ) {
        Text(
            text = label,
            color = if (selected) c.onAccent else c.textSecondary,
            style = filmlyTextStyle(
                11.5,
                if (selected) FontWeight.SemiBold else FontWeight.Medium,
                letterSpacing = 0.0
            ),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}
