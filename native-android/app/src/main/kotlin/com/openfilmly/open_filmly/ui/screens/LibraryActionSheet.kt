package com.openfilmly.open_filmly.ui.screens

import android.view.WindowManager
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.launch

/** 底部操作表里的一项（Flutter `CupertinoActionSheetAction`）。 */
class LibraryActionSheetAction(
    val label: String,
    /** 默认动作：粗体显示（`isDefaultAction`）。 */
    val isDefault: Boolean = false,
    /** 破坏性动作：危险色显示（`isDestructiveAction`）。 */
    val isDestructive: Boolean = false,
    val tag: String? = null,
    val onClick: () -> Unit
)

/**
 * 底部操作表：Flutter 在 Android 上同样使用 `showCupertinoModalPopup` + `CupertinoActionSheet`，这里按其度量还原——
 * 距屏幕边 8dp 的圆角 12 主面板（标题 13sp + 逐项 57dp 高、17sp 强调色文字、0.3 分隔线），
 * 下方 8dp 处是独立的「取消」按钮；自底部以 iOS 标准弹簧滑入，遮罩随之淡入。
 *
 * 点击任一项立即执行回调并收起操作表；点遮罩、系统返回键或「取消」只收起。
 *
 * @param onDismiss 操作表完全收起后调用（调用方据此把「是否显示」的状态置回 false）
 */
@Composable
fun LibraryActionSheet(
    title: String?,
    actions: List<LibraryActionSheetAction>,
    onDismiss: () -> Unit,
    cancelLabel: String = "取消"
) {
    val c = FilmlyTheme.colors
    val scope = rememberCoroutineScope()
    // 0 = 完全在屏幕下方，1 = 完全展开。
    val progress = remember { Animatable(0f) }
    var closing by remember { mutableStateOf(false) }
    var sheetHeightPx by remember { mutableStateOf(0) }
    // 操作表弹出后内容不再变化（Flutter 的弹层路由不会随页面状态重建）：选中排序后滑出的过程中「✓」不跳动。
    val shownActions = remember { actions }
    // Flutter：SafeArea(minimum: bottom 8) —— 底部留白取「导航栏高度」与 8 的较大者。
    // 对话框窗口本身已经避让了系统栏，这里只补不足 8dp 的部分。
    val navigationBarBottom = with(LocalDensity.current) { WindowInsets.navigationBars.getBottom(this).toDp() }
    val bottomGap = (8.dp - navigationBarBottom).coerceAtLeast(0.dp)

    fun close(then: (() -> Unit)? = null) {
        if (closing) return
        closing = true
        // 与 Flutter 一致：先触发动作（`Navigator.pop()` 后立刻执行回调），操作表同时滑出。
        then?.invoke()
        scope.launch {
            try {
                progress.animateTo(0f, SheetSpring)
            } finally {
                onDismiss()
            }
        }
    }

    LaunchedEffect(Unit) { progress.animateTo(1f, SheetSpring) }

    Dialog(
        onDismissRequest = { close() },
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        // 遮罩用窗口自带的全屏压暗（能盖住状态栏与导航栏），浓度随滑入进度变化；关掉系统默认的对话框缩放动画。
        val window = (LocalView.current.parent as? DialogWindowProvider)?.window
        val maxDim = if (c.isDark) 0x7A / 255f else 0x33 / 255f
        // 首帧绘制前就把窗口调成「全屏、无系统动画、压暗量为 0」，避免闪一下系统默认的对话框压暗。
        var windowPrepared by remember { mutableStateOf(false) }
        SideEffect {
            if (!windowPrepared && window != null) {
                windowPrepared = true
                window.setWindowAnimations(0)
                window.setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
                window.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
                window.setDimAmount(0f)
            }
        }
        LaunchedEffect(window, maxDim) {
            window ?: return@LaunchedEffect
            // 不在组合里读进度：每帧只更新窗口压暗量，不触发重组。
            snapshotFlow { progress.value.coerceIn(0f, 1f) * maxDim }.collect { window.setDimAmount(it) }
        }

        val landscape = LocalConfiguration.current.screenWidthDp > LocalConfiguration.current.screenHeightDp
        // Flutter：竖屏占满屏宽，横屏时宽度取屏幕短边。
        val maxWidth = if (landscape) LocalConfiguration.current.screenHeightDp.dp else Dp.Unspecified

        Box(
            modifier = Modifier
                .fillMaxSize()
                .filmlyClickable(onClickLabel = cancelLabel) { close() },
            contentAlignment = Alignment.BottomCenter
        ) {
            Column(
                modifier = Modifier
                    .widthIn(max = maxWidth)
                    .fillMaxWidth()
                    .onSizeChanged { sheetHeightPx = it.height }
                    .graphicsLayer {
                        // 首帧尚未量出高度时先移出屏幕，避免闪一下。
                        translationY = if (sheetHeightPx == 0) size.height + 2000f
                        else (1f - progress.value) * sheetHeightPx
                    }
                    .padding(start = 8.dp, end = 8.dp, bottom = bottomGap)
                    // 面板自身吃掉点击，避免点在分隔线 / 标题上被当成点遮罩。
                    .filmlyClickable { }
                    .semantics { if (title != null) paneTitle = title }
            ) {
                val backgroundColor = if (c.isDark) Color(0xF2292929) else Color(0xF7FCFCFC)
                val dividerColor = if (c.isDark) Color(0xD57D7D7D) else Color(0xD4C9C9C9)
                Column(
                    modifier = Modifier
                        .weight(1f, fill = false)
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(backgroundColor)
                        .verticalScroll(rememberScrollState())
                ) {
                    if (title != null) {
                        Text(
                            text = title,
                            color = if (c.isDark) Color(0x96F1F1F1) else Color(0x851D1D1D),
                            style = filmlyTextStyle(13, FontWeight.Normal, lineHeight = 1.35, letterSpacing = -0.08),
                            textAlign = TextAlign.Center,
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 16.dp, vertical = 13.5.dp)
                        )
                    }
                    shownActions.forEachIndexed { index, action ->
                        if (index > 0 || title != null) {
                            Spacer(
                                Modifier
                                    .fillMaxWidth()
                                    .height(0.3.dp)
                                    .background(dividerColor)
                            )
                        }
                        SheetButton(
                            label = action.label,
                            color = if (action.isDestructive) SystemRed(c.isDark) else c.accent,
                            bold = action.isDefault,
                            pressedColor = if (c.isDark) Color(0xC1515151) else Color(0xCAE0E0E0),
                            tag = action.tag,
                            onClick = { close(action.onClick) }
                        )
                    }
                }
                Spacer(Modifier.height(8.dp))
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(if (c.isDark) Color(0xFF2C2C2C) else Color.White)
                ) {
                    SheetButton(
                        label = cancelLabel,
                        color = c.accent,
                        bold = true,
                        pressedColor = if (c.isDark) Color(0xFF494949) else Color(0xFFECECEC),
                        tag = "action_sheet_cancel",
                        onClick = { close() }
                    )
                }
            }
        }
    }
}

@Composable
private fun SheetButton(
    label: String,
    color: Color,
    bold: Boolean,
    pressedColor: Color,
    tag: String?,
    onClick: () -> Unit
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 57.17.dp)
            .background(if (pressed) pressedColor else Color.Transparent)
            .filmlyTag(tag)
            .clickable(interactionSource = interaction, indication = null, role = Role.Button, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = label,
            color = color,
            style = filmlyTextStyle(
                17,
                if (bold) FontWeight.SemiBold else FontWeight.Normal,
                lineHeight = 1.3,
                letterSpacing = -0.2
            ),
            textAlign = TextAlign.Center
        )
    }
}

/** `CupertinoColors.systemRed`。 */
@Suppress("FunctionName")
private fun SystemRed(isDark: Boolean): Color = if (isDark) Color(0xFFFF453A) else Color(0xFFFF3B30)

/** Flutter `CupertinoModalPopupRoute` 的标准弹簧（刚度 522.35、临界阻尼，约 0.4 秒到位）。 */
private val SheetSpring = spring<Float>(
    dampingRatio = Spring.DampingRatioNoBouncy,
    stiffness = 522.35f,
    visibilityThreshold = 0.001f
)
