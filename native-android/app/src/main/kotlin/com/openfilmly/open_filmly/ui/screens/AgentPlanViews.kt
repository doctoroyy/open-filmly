package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.core.agent.AgentPlanOperation
import com.openfilmly.core.agent.AgentPlanPreviewItem
import com.openfilmly.core.agent.AgentPlanRun
import com.openfilmly.core.agent.AgentPlanRunStatus
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyCardDecoration
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyInsetDecoration
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle

private data class AgentPlanStatusVisual(
    val dotColor: Color,
    val textColor: Color,
    val label: String
)

@Composable
private fun planStatusVisual(status: AgentPlanRunStatus): AgentPlanStatusVisual {
    val c = FilmlyTheme.colors
    return when (status) {
        AgentPlanRunStatus.PLANNED -> AgentPlanStatusVisual(c.accent, c.accent, "待审批")
        AgentPlanRunStatus.CONFIRMED -> AgentPlanStatusVisual(c.accent, c.accent, "已确认")
        AgentPlanRunStatus.RUNNING -> AgentPlanStatusVisual(c.accent, c.accent, "执行中")
        AgentPlanRunStatus.SUCCEEDED -> AgentPlanStatusVisual(c.success, c.success, "已完成")
        AgentPlanRunStatus.PARTIAL -> AgentPlanStatusVisual(c.accent, c.accent, "部分完成")
        AgentPlanRunStatus.FAILED -> AgentPlanStatusVisual(c.danger, c.danger, "执行失败")
        AgentPlanRunStatus.CANCELLED -> AgentPlanStatusVisual(c.textMuted, c.textMuted, "已取消")
        AgentPlanRunStatus.UNDONE -> AgentPlanStatusVisual(c.textMuted, c.textMuted, "已撤销")
    }
}

private val AgentPlanRun.effectivePreview: List<AgentPlanPreviewItem>
    get() = plan.preview.ifEmpty { preview }

/**
 * 结构化 Action Plan 审批卡片（双主题语义适配）。移植自 Flutter `AgentPlanCard`。
 */
@Composable
fun AgentPlanCard(
    run: AgentPlanRun,
    isBusy: Boolean = false,
    onApprove: () -> Unit,
    onExecute: () -> Unit,
    onCancel: () -> Unit,
    onUndo: () -> Unit,
    onOpenDetail: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val plan = run.plan
    val preview = run.effectivePreview
    val status = planStatusVisual(run.status)
    val dividerColor = c.divider

    Column(
        modifier = modifier
            .fillMaxWidth()
            .filmlyTag("agent_plan_panel")
            .filmlyCardDecoration(radius = 14.dp)
            .padding(14.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                modifier = Modifier
                    .size(7.dp)
                    .background(status.dotColor, CircleShape)
            )
            Spacer(Modifier.width(8.dp))
            Text(
                text = plan.title,
                color = c.textPrimary,
                style = filmlyTextStyle(13.5, FontWeight.Bold, letterSpacing = 0.0),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            Spacer(Modifier.width(8.dp))
            Text(
                text = "${status.label} · ${preview.size} 项",
                color = status.textColor,
                style = filmlyTextStyle(11, FontWeight.SemiBold, letterSpacing = 0.0, tabularFigures = true)
            )
        }

        if (plan.description.isNotEmpty()) {
            Spacer(Modifier.height(6.dp))
            Text(
                text = plan.description,
                color = c.textSecondary,
                style = filmlyTextStyle(12, lineHeight = 1.45, letterSpacing = 0.0)
            )
        }

        if (preview.isNotEmpty()) {
            Spacer(Modifier.height(10.dp))
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .filmlyInsetDecoration(radius = 10.dp)
            ) {
                preview.take(4).forEachIndexed { index, item ->
                    if (index > 0) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 10.dp)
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
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 10.dp, vertical = 7.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = item.title,
                            color = c.textPrimary,
                            style = filmlyTextStyle(12, FontWeight.Medium, letterSpacing = 0.0),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        if (item.detail.isNotEmpty()) {
                            Text(
                                text = item.detail,
                                color = c.textMuted,
                                style = filmlyTextStyle(11, letterSpacing = 0.0),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                textAlign = TextAlign.End,
                                modifier = Modifier.weight(1f, fill = false)
                            )
                        }
                    }
                }
            }

            Text(
                text = if (preview.size > 4) "查看全部 ${preview.size} 项" else "查看计划详情",
                color = c.accent,
                style = filmlyTextStyle(12, FontWeight.SemiBold, letterSpacing = 0.0),
                modifier = Modifier
                    .filmlyTag("agent_open_plan_detail_${run.id}")
                    .filmlyClickable(onClick = onOpenDetail)
                    .padding(top = 6.dp, bottom = 2.dp)
            )
        }

        Spacer(Modifier.height(10.dp))
        AgentPlanActionBar(
            run = run,
            hasMatches = preview.isNotEmpty(),
            isBusy = isBusy,
            onApprove = onApprove,
            onExecute = onExecute,
            onCancel = onCancel,
            onUndo = onUndo
        )
    }
}

/**
 * 计划详情抽屉/底部面板（桌面右侧内联或移动端底部弹层）。移植自 Flutter `AgentPlanDetailPanel`。
 */
@Composable
fun AgentPlanDetailPanel(
    run: AgentPlanRun,
    isBusy: Boolean = false,
    onClose: () -> Unit,
    onApprove: () -> Unit,
    onExecute: () -> Unit,
    onCancel: () -> Unit,
    onUndo: () -> Unit,
    onTapMedia: (String) -> Unit,
    onExcludeItem: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val plan = run.plan
    val preview = run.effectivePreview
    val status = planStatusVisual(run.status)
    val dividerColor = c.divider

    Column(
        modifier = modifier
            .fillMaxHeight()
            .background(c.surface1)
            .filmlyTag("agent_plan_detail_drawer")
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, top = 14.dp, end = 8.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = "变更详情",
                color = c.textMuted,
                style = filmlyTextStyle(11.5, FontWeight.Bold, letterSpacing = 0.0),
                modifier = Modifier.weight(1f)
            )
            Box(
                modifier = Modifier
                    .size(40.dp)
                    .filmlyTag("agent_close_plan_detail")
                    .filmlyClickable(onClick = onClose),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = "关闭",
                    tint = c.textSecondary,
                    modifier = Modifier.size(18.dp)
                )
            }
        }

        Text(
            text = plan.title,
            color = c.textPrimary,
            style = filmlyTextStyle(15, FontWeight.Bold, letterSpacing = 0.0),
            modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 6.dp)
        )
        Text(
            text = status.label,
            color = status.textColor,
            style = filmlyTextStyle(11, FontWeight.SemiBold, letterSpacing = 0.0),
            modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 6.dp)
        )
        if (plan.description.isNotEmpty()) {
            Text(
                text = plan.description,
                color = c.textSecondary,
                style = filmlyTextStyle(12, lineHeight = 1.45, letterSpacing = 0.0),
                modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 12.dp)
            )
        }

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

        if (preview.isEmpty()) {
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(18.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = "该计划暂无受影响的影片条目。",
                    color = c.textMuted,
                    style = filmlyTextStyle(12, letterSpacing = 0.0)
                )
            }
        } else {
            LazyColumn(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .filmlyBouncingOverscroll(),
                contentPadding = PaddingValues(start = 12.dp, top = 10.dp, end = 12.dp, bottom = 12.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                itemsIndexed(preview) { index, item ->
                    PlanPreviewRow(
                        run = run,
                        item = item,
                        index = index,
                        onTapMedia = onTapMedia,
                        onExcludeItem = onExcludeItem
                    )
                }
            }
        }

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

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 14.dp, top = 12.dp, end = 14.dp, bottom = 16.dp)
        ) {
            AgentPlanActionBar(
                run = run,
                hasMatches = preview.isNotEmpty(),
                isBusy = isBusy,
                onApprove = onApprove,
                onExecute = onExecute,
                onCancel = onCancel,
                onUndo = onUndo
            )
        }
    }
}

@Composable
private fun PlanPreviewRow(
    run: AgentPlanRun,
    item: AgentPlanPreviewItem,
    index: Int,
    onTapMedia: (String) -> Unit,
    onExcludeItem: (String) -> Unit
) {
    val c = FilmlyTheme.colors
    val mediaId = item.mediaId.orEmpty()
    val canExclude = run.status == AgentPlanRunStatus.PLANNED &&
        run.operation.supportsPreviewExclusion &&
        mediaId.isNotEmpty()

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .then(
                if (mediaId.isNotEmpty()) {
                    Modifier.filmlyClickable { onTapMedia(mediaId) }
                } else {
                    Modifier
                }
            )
            .filmlyTag("agent_plan_preview_$index")
            .padding(horizontal = 8.dp, vertical = 9.dp),
        verticalAlignment = Alignment.Top
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = item.title,
                color = c.textPrimary,
                style = filmlyTextStyle(13, FontWeight.SemiBold, letterSpacing = 0.0),
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
            if (item.detail.isNotEmpty()) {
                Spacer(Modifier.height(3.dp))
                Text(
                    text = item.detail,
                    color = c.textMuted,
                    style = filmlyTextStyle(11, letterSpacing = 0.0),
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
        if (canExclude) {
            Spacer(Modifier.width(6.dp))
            Text(
                text = "排除",
                color = c.danger,
                style = filmlyTextStyle(11.5, FontWeight.Bold, letterSpacing = 0.0),
                modifier = Modifier
                    .filmlyTag("agent_plan_exclude_${run.id}_$mediaId")
                    .filmlyClickable { onExcludeItem(mediaId) }
                    .padding(horizontal = 8.dp, vertical = 4.dp)
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AgentPlanActionBar(
    run: AgentPlanRun,
    hasMatches: Boolean,
    isBusy: Boolean,
    onApprove: () -> Unit,
    onExecute: () -> Unit,
    onCancel: () -> Unit,
    onUndo: () -> Unit
) {
    val c = FilmlyTheme.colors
    if (!hasMatches && run.status == AgentPlanRunStatus.PLANNED) {
        Text(
            text = "暂未匹配到本地条目，因此不会执行任何改动。",
            color = c.textMuted,
            style = filmlyTextStyle(12, letterSpacing = 0.0)
        )
        return
    }

    when (run.status) {
        AgentPlanRunStatus.PLANNED -> FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            PlanActionButton(
                label = if (run.operation == AgentPlanOperation.NAMING_DRY_RUN) "批准预检" else "批准执行",
                primary = true,
                enabled = !isBusy,
                tag = "agent_approve_plan_button",
                onClick = onApprove
            )
            PlanActionButton(
                label = "取消",
                primary = false,
                enabled = !isBusy,
                tag = "agent_cancel_plan_button",
                onClick = onCancel
            )
        }

        AgentPlanRunStatus.CONFIRMED -> FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            PlanActionButton(
                label = if (run.operation == AgentPlanOperation.NAMING_DRY_RUN) "验证 dry-run 日志" else "执行计划",
                primary = true,
                enabled = !isBusy,
                tag = "agent_execute_plan_button",
                onClick = onExecute
            )
            PlanActionButton(
                label = "取消",
                primary = false,
                enabled = !isBusy,
                tag = "agent_cancel_plan_button",
                onClick = onCancel
            )
        }

        AgentPlanRunStatus.RUNNING -> Row(verticalAlignment = Alignment.CenterVertically) {
            FilmlyLoadingIndicator(radius = 7.dp)
            Spacer(Modifier.width(8.dp))
            Text(
                text = "正在执行…",
                color = c.textSecondary,
                style = filmlyTextStyle(12, letterSpacing = 0.0)
            )
        }

        AgentPlanRunStatus.SUCCEEDED -> PlanReceiptRow(run = run, partial = false, isBusy = isBusy, onUndo = onUndo)
        AgentPlanRunStatus.PARTIAL -> PlanReceiptRow(run = run, partial = true, isBusy = isBusy, onUndo = onUndo)

        AgentPlanRunStatus.CANCELLED -> Text(
            text = run.resultSummary ?: "已取消，未做任何改动。",
            color = c.textMuted,
            style = filmlyTextStyle(12, letterSpacing = 0.0)
        )

        AgentPlanRunStatus.UNDONE -> Text(
            text = "已撤销",
            color = c.textMuted,
            style = filmlyTextStyle(12, letterSpacing = 0.0)
        )

        AgentPlanRunStatus.FAILED -> Text(
            text = run.error?.takeIf { it.isNotEmpty() } ?: "计划未能完成。",
            color = c.danger,
            style = filmlyTextStyle(12, letterSpacing = 0.0)
        )
    }
}

@Composable
private fun PlanReceiptRow(
    run: AgentPlanRun,
    partial: Boolean,
    isBusy: Boolean,
    onUndo: () -> Unit
) {
    val c = FilmlyTheme.colors
    val summary = run.resultSummary?.trim().orEmpty()
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyTag("agent_plan_receipt"),
        verticalAlignment = Alignment.Bottom
    ) {
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            Text(
                text = if (partial) "部分完成（含异常）" else "已验证",
                color = if (partial) c.accent else c.success,
                style = filmlyTextStyle(12, FontWeight.Bold, letterSpacing = 0.0)
            )
            if (summary.isNotEmpty()) {
                Text(
                    text = summary,
                    color = c.textMuted,
                    style = filmlyTextStyle(11.5, lineHeight = 1.35, letterSpacing = 0.0)
                )
            }
        }
        if (run.operation.canUndo) {
            Spacer(Modifier.width(10.dp))
            PlanActionButton(
                label = "撤销",
                primary = false,
                enabled = !isBusy,
                tag = "agent_rollback_button",
                onClick = onUndo
            )
        }
    }
}

@Composable
private fun PlanActionButton(
    label: String,
    primary: Boolean,
    enabled: Boolean,
    tag: String,
    onClick: () -> Unit
) {
    FilmlyButton(
        text = label,
        onClick = onClick,
        variant = if (primary) FilmlyButtonVariant.PRIMARY else FilmlyButtonVariant.SECONDARY,
        enabled = enabled,
        tag = tag,
        height = 34.dp,
        radius = 10.dp,
        contentPadding = PaddingValues(horizontal = 14.dp)
    )
}
