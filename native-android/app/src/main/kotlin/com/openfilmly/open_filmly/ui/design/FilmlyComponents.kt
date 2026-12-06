package com.openfilmly.open_filmly.ui.design

import android.view.HapticFeedbackConstants
import android.view.View
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.openfilmly.open_filmly.R

// ─────────────────────────────────────────────────────────────────────────────
// Open Filmly 设计系统组件：逐个对应 Flutter `lib/design/components/*.dart` 与 `lib/widgets/filmly_design.dart`。
// 所有组件自绘，不使用 Material 默认按钮 / 开关 / 列表项的外观；无水波纹、无 48dp 最小触控尺寸强制。
// 输入类组件（FilmlyTextField / FilmlySearchField）与页头、空态、Snackbar 见 `FilmlyControls.kt`。
// ─────────────────────────────────────────────────────────────────────────────

/** Flutter `Curves.easeOutCubic`。 */
val FilmlyEaseOutCubic = CubicBezierEasing(0.215f, 0.61f, 0.355f, 1f)

/**
 * Flutter 的 `PlatformCapabilities` 在 Android 上的取值：`isMobile` 恒为 true（平板也是），
 * `isDesktop` / `isIOS` / `isMacOS` 恒为 false。移植带这些分支的 Flutter 代码时按此取值。
 */
object FilmlyPlatform {
    const val isMobile = true
    const val isDesktop = false
    const val isIOS = false
}

internal fun Modifier.filmlyTag(tag: String?): Modifier =
    if (tag != null) this.semantics { testTag = tag } else this

// ───────────────────────────── 触感 ─────────────────────────────

/** Flutter `HapticFeedback.*` 在 Android 引擎里的映射。 */
object FilmlyHaptics {
    /** `HapticFeedback.lightImpact()` */
    fun lightImpact(view: View) {
        view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
    }

    /** `HapticFeedback.mediumImpact()` */
    fun mediumImpact(view: View) {
        view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
    }

    /** `HapticFeedback.heavyImpact()` */
    fun heavyImpact(view: View) {
        view.performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
    }

    /** `HapticFeedback.selectionClick()` */
    fun selectionClick(view: View) {
        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
    }
}

// ───────────────────────────── 点击 / 按压缩放 ─────────────────────────────

/** 无视觉反馈的点击（等价 `GestureDetector(behavior: HitTestBehavior.opaque, onTap:)`）。 */
fun Modifier.filmlyClickable(
    enabled: Boolean = true,
    role: Role? = null,
    onClickLabel: String? = null,
    onClick: () -> Unit
): Modifier = composed {
    this.clickable(
        interactionSource = remember { MutableInteractionSource() },
        indication = null,
        enabled = enabled,
        onClickLabel = onClickLabel,
        role = role,
        onClick = onClick
    )
}

/**
 * Flutter `FilmlyTapScale` 的 Modifier 形式：按下时 120ms `easeOutCubic` 缩放到 [pressedScale]，
 * 点击触发 `lightImpact`、长按触发 `mediumImpact` 触感。[onClick] 与 [onLongClick] 都为 null 时不响应手势。
 */
@OptIn(ExperimentalFoundationApi::class)
fun Modifier.filmlyTapScale(
    onClick: (() -> Unit)?,
    onLongClick: (() -> Unit)? = null,
    pressedScale: Float = 0.96f,
    enableHaptics: Boolean = true,
    role: Role? = null
): Modifier = composed {
    if (onClick == null && onLongClick == null) return@composed this
    val view = LocalView.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) pressedScale else 1f,
        animationSpec = tween(120, easing = FilmlyEaseOutCubic),
        label = "filmlyTapScale"
    )
    this
        .graphicsLayer {
            scaleX = scale
            scaleY = scale
        }
        .combinedClickable(
            interactionSource = interaction,
            indication = null,
            role = role,
            onLongClick = onLongClick?.let { action ->
                {
                    if (enableHaptics) FilmlyHaptics.mediumImpact(view)
                    action()
                }
            },
            onClick = {
                if (onClick != null) {
                    if (enableHaptics) FilmlyHaptics.lightImpact(view)
                    onClick()
                }
            }
        )
}

/** 轻量触感缩放反馈容器（Flutter `FilmlyTapScale`），用于海报卡片、续播卡片与核心按钮。 */
@Composable
fun FilmlyTapScale(
    onTap: (() -> Unit)?,
    modifier: Modifier = Modifier,
    onLongPress: (() -> Unit)? = null,
    pressedScale: Float = 0.96f,
    enableHaptics: Boolean = true,
    content: @Composable BoxScope.() -> Unit
) {
    Box(
        modifier = modifier.filmlyTapScale(
            onClick = onTap,
            onLongClick = onLongPress,
            pressedScale = pressedScale,
            enableHaptics = enableHaptics
        ),
        content = content
    )
}

// ───────────────────────────── 加载指示器 ─────────────────────────────

/** Flutter `FilmlyLoadingIndicator`（非 iOS 分支）：品牌强调色 2.5 线宽圆环，直径 = radius × 2。 */
@Composable
fun FilmlyLoadingIndicator(
    modifier: Modifier = Modifier,
    radius: Dp = 12.dp,
    color: Color? = null,
    strokeWidth: Dp = 2.5.dp
) {
    CircularProgressIndicator(
        modifier = modifier.size(radius * 2),
        color = color ?: FilmlyTheme.colors.accent,
        strokeWidth = strokeWidth,
        trackColor = Color.Transparent
    )
}

// ───────────────────────────── 卡片 ─────────────────────────────

/**
 * Flutter `FilmlyCard`：统一双主题圆角、0.6 微描边与轻柔浮影。
 *
 * @param elevated 旧参数：为 true 时用 `surface2` 作底色
 * @param glowAccent 强调渐变卡片（左上角叠加强调色 + 强调色描边）
 */
@Composable
fun FilmlyCard(
    modifier: Modifier = Modifier,
    elevated: Boolean = false,
    padding: PaddingValues = PaddingValues(0.dp),
    onClick: (() -> Unit)? = null,
    radius: Dp = 16.dp,
    color: Color? = null,
    glowAccent: Boolean = false,
    content: @Composable ColumnScope.() -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(radius)
    val decorated = if (glowAccent) {
        Modifier
            .filmlyShadow(c.cardShadow, shape)
            .background(
                Brush.linearGradient(
                    colors = listOf(
                        c.accent.copy(alpha = if (c.isDark) 0.14f else 0.08f).compositeOver(c.surface1),
                        c.surface1
                    ),
                    start = Offset.Zero,
                    end = Offset.Infinite
                ),
                shape
            )
            .border(
                FilmlyColors.borderWidth,
                c.accent.copy(alpha = if (c.isDark) 0.28f else 0.18f),
                shape
            )
    } else {
        Modifier.filmlyCardDecoration(
            radius = radius,
            color = color ?: if (elevated) c.surface2 else null
        )
    }

    Column(
        modifier = modifier
            .filmlyTapScale(onClick = onClick, pressedScale = 0.985f)
            .then(decorated)
            .padding(padding),
        content = content
    )
}

/** Flutter `FilmlyGlassPanel`：表面容器面板（主表面带卡片浮影）。 */
@Composable
fun FilmlyGlassPanel(
    modifier: Modifier = Modifier,
    padding: PaddingValues = PaddingValues(0.dp),
    radius: Dp = 16.dp,
    color: Color? = null,
    shadows: List<FilmlyShadow>? = null,
    contentAlignment: Alignment = Alignment.TopStart,
    content: @Composable BoxScope.() -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(radius)
    val isPrimarySurface = color == null || color == c.surface1
    Box(
        modifier = modifier
            .filmlyShadow(shadows ?: if (isPrimarySurface) c.cardShadow else emptyList(), shape)
            .background(color ?: c.surface1, shape)
            .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
            .padding(padding),
        contentAlignment = contentAlignment,
        content = content
    )
}

// ───────────────────────────── 开关 ─────────────────────────────

/** Flutter `FilmlySwitch`：46×26 胶片胶囊开关，彻底替代系统绿 / 蓝 Switch。 */
@Composable
fun FilmlySwitch(
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    tag: String? = null,
    enabled: Boolean = true
) {
    val view = LocalView.current
    FilmlySwitchVisual(
        checked = checked,
        enabled = enabled,
        modifier = modifier
            .filmlyTag(tag)
            .clickable(
                enabled = enabled,
                role = Role.Switch,
                interactionSource = remember { MutableInteractionSource() },
                indication = null
            ) {
                FilmlyHaptics.selectionClick(view)
                onCheckedChange(!checked)
            }
    )
}

private val SWITCH_THUMB_SHADOW = listOf(FilmlyShadow(Color(0x30000000), 4.dp, offsetY = 1.5.dp))

/** Flutter `FilmlySwitchTile`：带标题、副标题与自研开关的设置行，点击整行切换。 */
@Composable
fun FilmlySwitchTile(
    title: String,
    checked: Boolean,
    onCheckedChange: ((Boolean) -> Unit)?,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    icon: ImageVector? = null,
    accentIcon: Boolean = false,
    padding: PaddingValues = PaddingValues(horizontal = 14.dp, vertical = 12.dp),
    tag: String? = null
) {
    val c = FilmlyTheme.colors
    val view = LocalView.current
    val enabled = onCheckedChange != null
    Row(
        modifier = modifier
            .fillMaxWidth()
            .filmlyTag(tag)
            .clickable(
                enabled = enabled,
                role = Role.Switch,
                interactionSource = remember { MutableInteractionSource() },
                indication = null
            ) {
                FilmlyHaptics.selectionClick(view)
                onCheckedChange?.invoke(!checked)
            }
            .padding(padding),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (icon != null) {
            FilmlyIconPlate(icon = icon, size = 32.dp, accentTinted = accentIcon)
            Spacer(Modifier.width(12.dp))
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                color = c.textPrimary,
                style = filmlyTextStyle(15, FontWeight.SemiBold, letterSpacing = -0.2)
            )
            if (!subtitle.isNullOrEmpty()) {
                Spacer(Modifier.height(3.dp))
                Text(
                    text = subtitle,
                    color = c.textMuted,
                    style = filmlyTextStyle(12, lineHeight = 1.35)
                )
            }
        }
        Spacer(Modifier.width(14.dp))
        // 整行已可点击；内部开关只负责显示，避免重复触发。
        FilmlySwitchVisual(checked = checked, enabled = enabled)
    }
}

@Composable
private fun FilmlySwitchVisual(checked: Boolean, enabled: Boolean, modifier: Modifier = Modifier) {
    val c = FilmlyTheme.colors
    val spec = tween<Color>(180, easing = FilmlyEaseOutCubic)
    val trackColor by animateColorAsState(if (checked) c.accent else c.surface3, spec, label = "switchTrack")
    val borderColor by animateColorAsState(
        if (checked) c.accent.copy(alpha = 0.4f) else c.borderSubtle,
        spec,
        label = "switchBorder"
    )
    val thumbColor = if (checked) c.onAccent else if (c.isDark) c.textPrimary else Color.White
    val thumbOffset by animateDpAsState(
        targetValue = if (checked) 20.dp else 0.dp,
        animationSpec = tween(180, easing = FilmlyEaseOutCubic),
        label = "switchThumb"
    )
    val shape = RoundedCornerShape(13.dp)
    Box(
        modifier = modifier
            .alpha(if (enabled) 1f else 0.55f)
            .size(width = 46.dp, height = 26.dp)
            .background(trackColor, shape)
            .border(FilmlyColors.borderWidth, borderColor, shape)
            .padding(3.dp),
        contentAlignment = Alignment.CenterStart
    ) {
        Box(
            modifier = Modifier
                .offset(x = thumbOffset)
                .size(20.dp)
                .filmlyShadow(SWITCH_THUMB_SHADOW, CircleShape)
                .background(thumbColor, CircleShape)
        )
    }
}

// ───────────────────────────── 按钮 ─────────────────────────────

/** Flutter `FilmlyButtonVariant`：primary / accent / secondary / ghost / danger。 */
enum class FilmlyButtonVariant {
    /** 主色实心（深色主题为琥珀，浅色主题为浓缩墨色）。 */
    PRIMARY,

    /** 强调色实心。 */
    ACCENT,

    /** `surface2` 底 + 微描边；`selected` 时为强调柔色。Flutter 的默认变体。 */
    SECONDARY,

    /** 透明底、次级文本色。 */
    GHOST,

    /** 危险柔色底 + 危险色描边。 */
    DANGER,

    /** 旧名，等同 [DANGER]。 */
    DESTRUCTIVE
}

/**
 * Flutter `FilmlyButton`：高 44、圆角 12、水平内边距 18，文字 14 w600 字距 -0.2；按压缩放 0.97。
 *
 * - [enabled] 为 false 或 [loading] 时不响应点击并显示禁用配色（`surface3` 底 / `textMuted` 字，对应 Flutter `onTap == null`）；
 * - [expanded] 为 true 时占满父宽度（`MainAxisSize.max`）；
 * - [leading] 优先于 [icon]；[loading] 时二者都被 16dp 圆环替代。
 */
@Composable
fun FilmlyButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    variant: FilmlyButtonVariant = FilmlyButtonVariant.SECONDARY,
    icon: ImageVector? = null,
    enabled: Boolean = true,
    tag: String? = null,
    selected: Boolean = false,
    expanded: Boolean = false,
    loading: Boolean = false,
    height: Dp = 44.dp,
    radius: Dp = 12.dp,
    contentPadding: PaddingValues = PaddingValues(horizontal = 18.dp),
    foregroundColor: Color? = null,
    leading: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    val active = enabled && !loading

    val bg: Color
    val fg: Color
    var borderColor: Color? = null
    when (variant) {
        FilmlyButtonVariant.PRIMARY -> {
            bg = if (active) c.primary else c.surface3
            fg = foregroundColor ?: if (active) c.onPrimary else c.textMuted
        }

        FilmlyButtonVariant.ACCENT -> {
            bg = if (active) c.accent else c.surface3
            fg = foregroundColor ?: if (active) c.onAccent else c.textMuted
        }

        FilmlyButtonVariant.SECONDARY -> {
            if (selected) {
                bg = c.accentSoft
                fg = foregroundColor ?: c.accent
                borderColor = c.accent.copy(alpha = 0.45f)
            } else {
                bg = c.surface2
                fg = foregroundColor ?: if (active) c.textPrimary else c.textMuted
                borderColor = c.borderSubtle
            }
        }

        FilmlyButtonVariant.GHOST -> {
            bg = Color.Transparent
            fg = foregroundColor ?: if (active) c.textSecondary else c.textMuted
        }

        FilmlyButtonVariant.DANGER, FilmlyButtonVariant.DESTRUCTIVE -> {
            bg = if (active) c.dangerSoft else c.surface3
            fg = foregroundColor ?: if (active) c.danger else c.textMuted
            borderColor = c.danger.copy(alpha = 0.35f)
        }
    }

    val animatedBg by animateColorAsState(bg, tween(160), label = "filmlyButtonBg")
    val shape = RoundedCornerShape(radius)

    Row(
        modifier = modifier
            .filmlyTag(tag)
            .filmlyTapScale(onClick = if (active) onClick else null, pressedScale = 0.97f, role = Role.Button)
            .then(if (expanded) Modifier.fillMaxWidth() else Modifier)
            .height(height)
            .background(animatedBg, shape)
            .then(
                if (borderColor != null) Modifier.border(FilmlyColors.borderWidth, borderColor, shape) else Modifier
            )
            .padding(contentPadding),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically
    ) {
        when {
            loading -> {
                CircularProgressIndicator(
                    modifier = Modifier.size(16.dp),
                    color = fg,
                    strokeWidth = 2.dp,
                    trackColor = Color.Transparent
                )
                Spacer(Modifier.width(8.dp))
            }

            leading != null -> {
                leading()
                Spacer(Modifier.width(9.dp))
            }

            icon != null -> {
                Icon(icon, contentDescription = null, tint = fg, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
            }
        }
        Text(
            text = text,
            color = fg,
            style = filmlyTextStyle(14, FontWeight.SemiBold, letterSpacing = -0.2),
            maxLines = 1,
            softWrap = false,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false)
        )
        if (trailing != null) {
            Spacer(Modifier.width(8.dp))
            trailing()
        }
    }
}

/**
 * Flutter `FilmlyGlassButton`：语义按钮包装器——`accent` 为 true 时是 primary 变体，否则 secondary（可带选中态）。
 */
@Composable
fun FilmlyGlassButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    accent: Boolean = false,
    selected: Boolean = false,
    enabled: Boolean = true,
    height: Dp = 44.dp,
    radius: Dp = 12.dp,
    contentPadding: PaddingValues = PaddingValues(horizontal = 18.dp),
    foregroundColor: Color? = null,
    tag: String? = null,
    leading: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    FilmlyButton(
        text = text,
        onClick = onClick,
        modifier = modifier,
        variant = if (accent) FilmlyButtonVariant.PRIMARY else FilmlyButtonVariant.SECONDARY,
        icon = icon,
        enabled = enabled,
        tag = tag,
        selected = !accent && selected,
        height = height,
        radius = radius,
        contentPadding = contentPadding,
        foregroundColor = foregroundColor,
        leading = leading,
        trailing = trailing
    )
}

/**
 * Flutter `FilmlyCircleButton`：38dp 单色工具按钮（图标 19），用于顶栏与轻操作入口；按压缩放 0.92。
 * Android 上默认圆形（`circle ?? PlatformCapabilities.isMobile`）；[circle] 为 false 时是 11 圆角方形。
 */
@Composable
fun FilmlyCircleButton(
    icon: ImageVector,
    contentDescription: String,
    tag: String? = null,
    modifier: Modifier = Modifier,
    size: Dp = 38.dp,
    iconSize: Dp = 19.dp,
    circle: Boolean = true,
    accent: Boolean = false,
    enabled: Boolean = true,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = if (circle) CircleShape else RoundedCornerShape(11.dp)
    val bg = if (accent) c.accentSoft else c.surface1
    val fg = if (accent) c.accent else if (enabled) c.textPrimary else c.textMuted
    Box(
        modifier = modifier
            .filmlyTag(tag)
            .filmlyTapScale(onClick = if (enabled) onClick else null, pressedScale = 0.92f, role = Role.Button)
            .size(size)
            .filmlyShadow(c.cardShadow, shape)
            .background(bg, shape)
            .border(
                FilmlyColors.borderWidth,
                if (accent) c.accent.copy(alpha = 0.35f) else c.borderSubtle,
                shape
            ),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = contentDescription,
            tint = fg,
            modifier = Modifier.size(iconSize)
        )
    }
}

/**
 * Flutter `FilmlyIconButton`：顶栏及工具操作单色图标按钮。Android 上是 40dp、11 圆角的方形
 * （`circle: PlatformCapabilities.isIOS` 为 false）。
 */
@Composable
fun FilmlyIconButton(
    icon: ImageVector,
    contentDescription: String,
    modifier: Modifier = Modifier,
    size: Dp = 40.dp,
    tag: String? = null,
    enabled: Boolean = true,
    onClick: () -> Unit
) {
    FilmlyCircleButton(
        icon = icon,
        contentDescription = contentDescription,
        tag = tag,
        modifier = modifier,
        size = size,
        circle = FilmlyPlatform.isIOS,
        enabled = enabled,
        onClick = onClick
    )
}

// ───────────────────────────── 分段选择器 ─────────────────────────────

/** Flutter `FilmlySegmentOption`。 */
data class FilmlySegmentOption<T>(
    val value: T,
    val label: String,
    val icon: ImageVector? = null,
    val tag: String? = null
)

/**
 * Flutter `FilmlySegmentedControl`：`surface2` 底槽 + `surface1` 滑块（微描边 + 卡片浮影），
 * 用于外观主题、筛选等切换。
 */
@Composable
fun <T> FilmlySegmentedControl(
    options: List<FilmlySegmentOption<T>>,
    value: T,
    onChanged: (T) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val view = LocalView.current
    Row(
        modifier = modifier
            .background(c.surface2, RoundedCornerShape(12.dp))
            .padding(4.dp)
    ) {
        options.forEach { opt ->
            val isSelected = opt.value == value
            val pillShape = RoundedCornerShape(9.dp)
            val pillColor by animateColorAsState(
                if (isSelected) c.surface1 else Color.Transparent,
                tween(180, easing = FilmlyEaseOutCubic),
                label = "segmentBg"
            )
            Row(
                modifier = Modifier
                    .weight(1f)
                    .filmlyTag(opt.tag)
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        role = Role.Tab
                    ) {
                        FilmlyHaptics.selectionClick(view)
                        onChanged(opt.value)
                    }
                    .then(if (isSelected) Modifier.filmlyShadow(c.cardShadow, pillShape) else Modifier)
                    .background(pillColor, pillShape)
                    .then(
                        if (isSelected) Modifier.border(FilmlyColors.borderWidth, c.borderSubtle, pillShape)
                        else Modifier
                    )
                    .padding(horizontal = 8.dp, vertical = 9.dp),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (opt.icon != null) {
                    Icon(
                        imageVector = opt.icon,
                        contentDescription = null,
                        tint = if (isSelected) c.accent else c.textMuted,
                        modifier = Modifier.size(14.dp)
                    )
                    Spacer(Modifier.width(5.dp))
                }
                Text(
                    text = opt.label,
                    color = if (isSelected) c.textPrimary else c.textSecondary,
                    style = filmlyTextStyle(
                        12.5,
                        if (isSelected) FontWeight.Bold else FontWeight.Medium,
                        letterSpacing = -0.1
                    ),
                    maxLines = 1,
                    softWrap = false,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false)
                )
            }
        }
    }
}

/** 旧签名（`值 to 文案` 列表 + `tagPrefix_序号` 测试标签），外观同上。 */
@Composable
fun <T> FilmlySegmentedControl(
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
    tagPrefix: String? = null
) {
    FilmlySegmentedControl(
        options = options.mapIndexed { idx, (value, label) ->
            FilmlySegmentOption(value = value, label = label, tag = tagPrefix?.let { "${it}_$idx" })
        },
        value = selected,
        onChanged = onSelect,
        modifier = modifier
    )
}

// ───────────────────────────── 图标槽 / 徽标 / 胶囊 ─────────────────────────────

/**
 * 单色图标槽（Flutter `FilmlyListTile` / `FilmlySwitchTile` 里的 32×32、圆角 9、图标 17 的图标方块），
 * 其它尺寸按比例缩放。
 */
@Composable
fun FilmlyIconPlate(
    icon: ImageVector,
    modifier: Modifier = Modifier,
    size: Dp = 32.dp,
    accentTinted: Boolean = false,
    cornerRadius: Dp? = null,
    iconSize: Dp? = null
) {
    val c = FilmlyTheme.colors
    Box(
        modifier = modifier
            .size(size)
            .background(
                if (accentTinted) c.iconPlateAccentBg else c.iconPlateBg,
                RoundedCornerShape(cornerRadius ?: (size * 9 / 32))
            ),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = if (accentTinted) c.iconPlateAccentFg else c.iconPlateFg,
            modifier = Modifier.size(iconSize ?: (size * 17 / 32))
        )
    }
}

/** Flutter `FilmlyBadge`：状态徽标（PRO 标识、当前激活态与轻量标注），10.5 w700 字距 0.4、圆角 6。 */
@Composable
fun FilmlyBadge(
    label: String,
    modifier: Modifier = Modifier,
    accent: Boolean = false,
    icon: ImageVector? = null,
    padding: PaddingValues = PaddingValues(horizontal = 7.dp, vertical = 3.dp)
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(6.dp)
    val fg = if (accent) c.accent else c.textSecondary
    Row(
        modifier = modifier
            .background(if (accent) c.accentSoft else c.surface2, shape)
            .border(
                FilmlyColors.borderWidth,
                if (accent) c.accent.copy(alpha = 0.30f) else c.borderSubtle,
                shape
            )
            .padding(padding),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (icon != null) {
            Icon(icon, contentDescription = null, tint = fg, modifier = Modifier.size(11.dp))
            Spacer(Modifier.width(4.dp))
        }
        Text(
            text = label,
            color = fg,
            style = filmlyTextStyle(10.5, FontWeight.Bold, letterSpacing = 0.4),
            maxLines = 1,
            softWrap = false,
            overflow = TextOverflow.Ellipsis
        )
    }
}

/** 旧名，等同 [FilmlyBadge]。 */
@Composable
fun FilmlyStatusBadge(
    text: String,
    modifier: Modifier = Modifier,
    accent: Boolean = false
) {
    FilmlyBadge(label = text, modifier = modifier, accent = accent)
}

/**
 * Flutter `FilmlyChip`：单色胶囊标签（支持数字徽标与选中态），选中为主色实心；按压缩放 0.95。
 * [onClick] 传 null 时为纯展示。
 */
@Composable
fun FilmlyChip(
    label: String,
    icon: ImageVector? = null,
    selected: Boolean = false,
    tag: String? = null,
    modifier: Modifier = Modifier,
    count: Int? = null,
    padding: PaddingValues = PaddingValues(horizontal = 13.dp, vertical = 9.dp),
    onClick: (() -> Unit)?
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(999.dp)
    val bg by animateColorAsState(if (selected) c.primary else c.surface1, tween(160), label = "chipBg")
    val fg = if (selected) c.onPrimary else c.textPrimary
    val sub = if (selected) c.onPrimary.copy(alpha = 0.72f) else c.textMuted
    Row(
        modifier = modifier
            .filmlyTag(tag)
            .filmlyTapScale(onClick = onClick, pressedScale = 0.95f)
            .filmlyShadow(c.cardShadow, shape)
            .background(bg, shape)
            .border(FilmlyColors.borderWidth, if (selected) c.primary else c.borderSubtle, shape)
            .padding(padding),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (icon != null) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = if (selected) c.onPrimary else c.textSecondary,
                modifier = Modifier.size(15.dp)
            )
            Spacer(Modifier.width(6.dp))
        }
        Text(
            text = label,
            color = fg,
            style = filmlyTextStyle(
                13,
                if (selected) FontWeight.Bold else FontWeight.SemiBold,
                letterSpacing = -0.1
            ),
            maxLines = 1,
            softWrap = false,
            overflow = TextOverflow.Ellipsis
        )
        if (count != null && count > 0) {
            Spacer(Modifier.width(5.dp))
            Text(
                text = count.toString(),
                color = sub,
                style = filmlyTextStyle(11.5, FontWeight.Medium, tabularFigures = true),
                maxLines = 1,
                softWrap = false
            )
        }
    }
}

// ───────────────────────────── 分组 / 列表行 ─────────────────────────────

/**
 * Flutter `FilmlySectionHeader`：简洁低饱和索引标题（12 w600 字距 0.35，内边距 4/0/4/8）+ 可选右侧操作。
 *
 * 旧用法（带 [subtitle]）仍然支持：此时显示为货架式标题（18 bold + 12.5 副标题）。
 */
@Composable
fun FilmlySectionHeader(
    title: String,
    subtitle: String? = null,
    modifier: Modifier = Modifier,
    padding: PaddingValues? = null,
    trailing: (@Composable BoxScope.() -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    if (subtitle.isNullOrBlank()) {
        Row(
            modifier = modifier
                .fillMaxWidth()
                .padding(padding ?: PaddingValues(start = 4.dp, top = 0.dp, end = 4.dp, bottom = 8.dp)),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = title,
                color = c.textMuted,
                style = filmlyTextStyle(12, FontWeight.SemiBold, letterSpacing = 0.35),
                modifier = Modifier.weight(1f)
            )
            if (trailing != null) Box(content = trailing)
        }
    } else {
        Row(
            modifier = modifier
                .fillMaxWidth()
                .padding(padding ?: PaddingValues(0.dp)),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = title,
                    color = c.textPrimary,
                    style = filmlyTextStyle(18, FontWeight.Bold, lineHeight = 1.27, letterSpacing = -0.4)
                )
                Spacer(Modifier.height(2.dp))
                Text(text = subtitle, color = c.textSecondary, style = filmlyTextStyle(12.5))
            }
            if (trailing != null) Box(content = trailing)
        }
    }
}

/** Flutter `Divider(height: 1, thickness: 0.5, indent:)`：分组内的语义分隔线。 */
@Composable
fun FilmlySectionDivider(
    modifier: Modifier = Modifier,
    indent: Dp = 58.dp
) {
    val color = FilmlyTheme.colors.divider
    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(1.dp)
            .drawBehind {
                val y = size.height / 2f
                drawLine(
                    color = color,
                    start = Offset(indent.toPx(), y),
                    end = Offset(size.width, y),
                    strokeWidth = 0.5.dp.toPx()
                )
            }
    )
}

/**
 * Flutter `FilmlySection`：圆角分组容器（`surface1` + 0.6 微描边，内容按圆角裁剪）。
 * 这个重载照搬 Flutter 的 `children` 语义：自动在相邻两项之间插入缩进 [dividerIndent] 的 0.5 分隔线。
 */
@Composable
fun FilmlySection(
    children: List<@Composable () -> Unit>,
    modifier: Modifier = Modifier,
    radius: Dp = 16.dp,
    dividerIndent: Dp = 58.dp
) {
    FilmlySection(modifier = modifier, radius = radius) {
        children.forEachIndexed { index, child ->
            if (index > 0) FilmlySectionDivider(indent = dividerIndent)
            child()
        }
    }
}

/**
 * 分组容器的插槽形式：内容自行排布，行间分隔线用 [FilmlySectionDivider] 手动插入。
 * [title] 非空时在容器上方显示 [FilmlySectionHeader]。
 */
@Composable
fun FilmlySection(
    title: String? = null,
    modifier: Modifier = Modifier,
    radius: Dp = 16.dp,
    content: @Composable ColumnScope.() -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(radius)
    Column(modifier = modifier.fillMaxWidth()) {
        if (!title.isNullOrBlank()) {
            FilmlySectionHeader(title = title)
        }
        // Flutter 在 DecoratedBox 外套了 ClipRRect，卡片浮影被裁掉，因此这里不画阴影。
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(shape)
                .background(c.surface1, shape)
                .border(FilmlyColors.borderWidth, c.borderSubtle, shape),
            content = content
        )
    }
}

/**
 * Flutter `FilmlyListTile`：极简单色列表行——32dp 图标槽 + 标题 15 w500 / 副标题 12 + 右侧文本或箭头。
 *
 * @param emphasized 图标槽用强调色（Flutter `accentIcon`）
 * @param badgeText 标题后的强调徽标文案；需要自定义徽标时用 [badge]
 * @param trailing 自定义右侧内容；提供时不再显示 [trailingText] 与箭头
 * @param showDividerAfter 旧参数：在行下方补一条缩进 58 的分隔线（新代码请用 [FilmlySectionDivider] 或 children 版 [FilmlySection]）
 */
@Composable
fun FilmlyListTile(
    icon: ImageVector,
    title: String,
    subtitle: String? = null,
    trailingText: String? = null,
    badgeText: String? = null,
    emphasized: Boolean = false,
    showDividerAfter: Boolean = false,
    tag: String? = null,
    modifier: Modifier = Modifier,
    showChevron: Boolean = true,
    badge: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null,
    onClick: (() -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    Column(modifier = modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .filmlyTag(tag)
                .then(
                    if (onClick != null) Modifier.filmlyClickable(role = Role.Button, onClick = onClick)
                    else Modifier
                )
                .padding(horizontal = 14.dp, vertical = 13.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            FilmlyIconPlate(icon = icon, size = 32.dp, accentTinted = emphasized)
            Spacer(Modifier.width(12.dp))
            Column(modifier = Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = title,
                        color = c.textPrimary,
                        style = filmlyTextStyle(15, FontWeight.Medium, letterSpacing = -0.2),
                        modifier = Modifier.weight(1f, fill = false)
                    )
                    if (badge != null) {
                        Spacer(Modifier.width(7.dp))
                        badge()
                    } else if (!badgeText.isNullOrBlank()) {
                        Spacer(Modifier.width(7.dp))
                        FilmlyBadge(label = badgeText, accent = true)
                    }
                }
                if (subtitle != null) {
                    Spacer(Modifier.height(2.dp))
                    Text(text = subtitle, color = c.textMuted, style = filmlyTextStyle(12))
                }
            }
            if (trailing != null) {
                trailing()
            } else {
                if (trailingText != null) {
                    Text(
                        text = trailingText,
                        color = c.textMuted,
                        style = filmlyTextStyle(13.5, tabularFigures = true),
                        maxLines = 1,
                        modifier = Modifier.padding(end = 6.dp)
                    )
                }
                if (showChevron && onClick != null) {
                    Icon(
                        imageVector = Icons.Rounded.ChevronRight,
                        contentDescription = null,
                        tint = c.textMuted,
                        modifier = Modifier.size(18.dp)
                    )
                }
            }
        }
        if (showDividerAfter) FilmlySectionDivider()
    }
}

// ───────────────────────────── 品牌图标 ─────────────────────────────

/** Flutter `FilmlyBrandIcon`：应用图标，圆角默认为边长的 24%。 */
@Composable
fun FilmlyBrandIcon(
    size: Dp = 28.dp,
    modifier: Modifier = Modifier,
    cornerRadius: Dp? = null
) {
    Image(
        painter = painterResource(R.mipmap.ic_launcher),
        contentDescription = "Open Filmly",
        contentScale = ContentScale.Crop,
        modifier = modifier
            .size(size)
            .clip(RoundedCornerShape(cornerRadius ?: (size * 0.24f)))
    )
}

// ───────────────────────────── 错误态 / 空态 ─────────────────────────────

/**
 * Flutter `FilmlyErrorState`：一致的错误态，可选重试动作。
 * [compact] 为 true 时是用于小区域（货架）的行内布局。
 */
@Composable
fun FilmlyErrorState(
    message: String,
    modifier: Modifier = Modifier,
    icon: ImageVector = Icons.Rounded.ErrorOutline,
    compact: Boolean = false,
    onRetry: (() -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    if (compact) {
        Row(
            modifier = modifier
                .fillMaxWidth()
                .padding(vertical = 16.dp, horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(icon, contentDescription = null, tint = c.textMuted, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(10.dp))
            Text(
                text = message,
                color = c.textSecondary,
                style = filmlyTextStyle(13),
                modifier = Modifier.weight(1f)
            )
            if (onRetry != null) {
                FilmlyButton(
                    text = "重试",
                    onClick = onRetry,
                    variant = FilmlyButtonVariant.GHOST,
                    height = 34.dp,
                    contentPadding = PaddingValues(horizontal = 12.dp)
                )
            }
        }
        return
    }

    Column(
        modifier = modifier.padding(vertical = 48.dp, horizontal = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        FilmlyStateIconPlate(icon)
        Spacer(Modifier.height(18.dp))
        Text(
            text = "出错了",
            color = c.textPrimary,
            style = filmlyTextStyle(18, FontWeight.Bold, letterSpacing = -0.3)
        )
        Spacer(Modifier.height(8.dp))
        Text(
            text = message,
            color = c.textSecondary,
            style = filmlyTextStyle(14, lineHeight = 1.5),
            textAlign = TextAlign.Center,
            maxLines = 4,
            overflow = TextOverflow.Ellipsis
        )
        if (onRetry != null) {
            Spacer(Modifier.height(20.dp))
            FilmlyButton(
                text = "重试",
                onClick = onRetry,
                icon = Icons.Rounded.Refresh,
                variant = FilmlyButtonVariant.ACCENT
            )
        }
    }
}

/** 通用空态：与 [FilmlyErrorState] 同一套度量（72 图标槽 / 18 标题 / 14 正文）。 */
@Composable
fun FilmlyEmptyState(
    icon: ImageVector,
    title: String,
    modifier: Modifier = Modifier,
    message: String = "",
    actionTitle: String? = null,
    onAction: (() -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    Column(
        modifier = modifier.padding(vertical = 48.dp, horizontal = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        FilmlyStateIconPlate(icon)
        Spacer(Modifier.height(18.dp))
        Text(
            text = title,
            color = c.textPrimary,
            style = filmlyTextStyle(18, FontWeight.Bold, letterSpacing = -0.3),
            textAlign = TextAlign.Center
        )
        if (message.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            Text(
                text = message,
                color = c.textSecondary,
                style = filmlyTextStyle(14, lineHeight = 1.5),
                textAlign = TextAlign.Center
            )
        }
        if (actionTitle != null && onAction != null) {
            Spacer(Modifier.height(20.dp))
            FilmlyButton(text = actionTitle, onClick = onAction, variant = FilmlyButtonVariant.ACCENT)
        }
    }
}

@Composable
private fun FilmlyStateIconPlate(icon: ImageVector) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(24.dp)
    Box(
        modifier = Modifier
            .size(72.dp)
            .background(c.surface2, shape)
            .border(FilmlyColors.borderWidth, c.borderSubtle, shape),
        contentAlignment = Alignment.Center
    ) {
        Icon(icon, contentDescription = null, tint = c.textMuted, modifier = Modifier.size(32.dp))
    }
}

// ───────────────────────────── 页头 ─────────────────────────────

/**
 * Flutter `FilmlyPageHeader`：页面大标题头栏（26 w800 字距 -0.7 行高 1.12），支持返回圆键与右侧操作组。
 */
@Composable
fun FilmlyPageHeader(
    title: String,
    modifier: Modifier = Modifier,
    subtitle: String = "",
    onBack: (() -> Unit)? = null,
    backTag: String? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    Row(modifier = modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        if (onBack != null) {
            FilmlyCircleButton(
                icon = Icons.Rounded.ChevronLeft,
                contentDescription = "返回",
                tag = backTag,
                size = 38.dp,
                iconSize = 22.dp,
                onClick = onBack
            )
            Spacer(Modifier.width(12.dp))
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                color = c.textPrimary,
                style = filmlyTextStyle(26, FontWeight.ExtraBold, lineHeight = 1.12, letterSpacing = -0.7)
            )
            if (subtitle.isNotEmpty()) {
                Spacer(Modifier.height(4.dp))
                Text(
                    text = subtitle,
                    color = c.textSecondary,
                    style = filmlyTextStyle(12.5, lineHeight = 1.35)
                )
            }
        }
        if (trailing != null) {
            Spacer(Modifier.width(12.dp))
            trailing()
        }
    }
}

/** Flutter `FilmlyInlineHeader`：内联标题（24 w700 字距 -0.5 行高 1.15）+ 可选前后插槽。 */
@Composable
fun FilmlyInlineHeader(
    title: String,
    modifier: Modifier = Modifier,
    subtitle: String = "",
    leading: (@Composable () -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    Row(modifier = modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        if (leading != null) {
            leading()
            Spacer(Modifier.width(12.dp))
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                color = c.textPrimary,
                style = filmlyTextStyle(24, FontWeight.Bold, lineHeight = 1.15, letterSpacing = -0.5)
            )
            if (subtitle.isNotEmpty()) {
                Spacer(Modifier.height(3.dp))
                Text(
                    text = subtitle,
                    color = c.textSecondary,
                    style = filmlyTextStyle(12.5, FontWeight.Normal, lineHeight = 1.35)
                )
            }
        }
        if (trailing != null) {
            Spacer(Modifier.width(12.dp))
            trailing()
        }
    }
}
