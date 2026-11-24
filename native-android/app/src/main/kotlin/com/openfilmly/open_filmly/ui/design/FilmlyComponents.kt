package com.openfilmly.open_filmly.ui.design

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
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
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.ui.graphics.Brush
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * 统一电影杂志风发丝线边框卡片容器。
 */
@Composable
fun FilmlyCard(
    modifier: Modifier = Modifier,
    elevated: Boolean = false,
    padding: PaddingValues = PaddingValues(16.dp),
    onClick: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(FilmlyDimens.radiusCard)
    val bg = if (elevated) c.surfaceElevated else c.surface
    val clickableModifier = if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier

    Column(
        modifier = modifier
            .clip(shape)
            .background(bg)
            .border(1.dp, c.hairline, shape)
            .then(clickableModifier)
            .padding(padding),
        content = content
    )
}

/**
 * 定制扁平开关组件，彻底替换 Android Material 绿/蓝默认 Switch。
 */
@Composable
fun FilmlySwitch(
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    tag: String? = null
) {
    val c = FilmlyTheme.colors
    val trackColor by animateColorAsState(
        targetValue = if (checked) c.accent else c.switchTrackOff,
        label = "switchTrack"
    )
    val thumbColor by animateColorAsState(
        targetValue = if (checked) c.onAccent else c.switchThumbOff,
        label = "switchThumb"
    )
    val thumbOffset by animateDpAsState(
        targetValue = if (checked) 22.dp else 2.dp,
        label = "switchOffset"
    )

    Box(
        modifier = modifier
            .width(46.dp)
            .height(26.dp)
            .clip(RoundedCornerShape(999.dp))
            .background(trackColor)
            .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
            .then(if (tag != null) Modifier.semantics { testTag = tag } else Modifier)
            .clickable(
                role = Role.Switch,
                interactionSource = remember { MutableInteractionSource() },
                indication = null
            ) { onCheckedChange(!checked) },
        contentAlignment = Alignment.CenterStart
    ) {
        Box(
            modifier = Modifier
                .offset(x = thumbOffset)
                .size(20.dp)
                .clip(CircleShape)
                .background(thumbColor)
        )
    }
}

enum class FilmlyButtonVariant {
    PRIMARY,
    SECONDARY,
    GHOST,
    DESTRUCTIVE
}

/**
 * 定制按钮组件（暖金琥珀 / 陶土红主色、半透明柔色与微边按钮）。
 */
@Composable
fun FilmlyButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    variant: FilmlyButtonVariant = FilmlyButtonVariant.PRIMARY,
    icon: ImageVector? = null,
    enabled: Boolean = true,
    tag: String? = null
) {
    val c = FilmlyTheme.colors
    val baseBg = when (variant) {
        FilmlyButtonVariant.PRIMARY -> c.accent
        FilmlyButtonVariant.SECONDARY -> c.accentSoft
        FilmlyButtonVariant.GHOST -> c.surfaceMuted.copy(alpha = 0.7f)
        FilmlyButtonVariant.DESTRUCTIVE -> c.destructive.copy(alpha = 0.16f)
    }
    val bg = if (enabled) baseBg else baseBg.copy(alpha = baseBg.alpha * 0.45f)

    val fg = when (variant) {
        FilmlyButtonVariant.PRIMARY -> c.onAccent
        FilmlyButtonVariant.SECONDARY -> c.accent
        FilmlyButtonVariant.GHOST -> c.inkPrimary
        FilmlyButtonVariant.DESTRUCTIVE -> c.destructive
    }

    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier = modifier
            .clip(shape)
            .background(bg)
            .border(1.dp, if (variant == FilmlyButtonVariant.PRIMARY) Color.Transparent else c.hairline, shape)
            .then(if (tag != null) Modifier.semantics { testTag = tag } else Modifier)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 11.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (icon != null) {
            Icon(icon, contentDescription = null, tint = fg, modifier = Modifier.size(17.dp))
            Spacer(modifier = Modifier.width(6.dp))
        }
        Text(
            text = text,
            color = fg,
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

/**
 * 定制分段控制器（如主题模式切换 Dark / Light、播放内核切换 ExoPlayer / LibVLC）。
 */
@Composable
fun <T> FilmlySegmentedControl(
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
    tagPrefix: String? = null
) {
    val c = FilmlyTheme.colors
    val outerShape = RoundedCornerShape(12.dp)
    Row(
        modifier = modifier
            .clip(outerShape)
            .background(c.surfaceMuted)
            .border(1.dp, c.hairline, outerShape)
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(3.dp)
    ) {
        options.forEachIndexed { idx, (value, label) ->
            val isSelected = value == selected
            val pillShape = RoundedCornerShape(9.dp)
            Box(
                modifier = Modifier
                    .weight(1f)
                    .clip(pillShape)
                    .background(if (isSelected) c.accent else Color.Transparent)
                    .then(
                        if (tagPrefix != null) Modifier.semantics { testTag = "${tagPrefix}_$idx" } else Modifier
                    )
                    .clickable { onSelect(value) }
                    .padding(vertical = 8.dp, horizontal = 8.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = label,
                    color = if (isSelected) c.onAccent else c.inkSecondary,
                    fontSize = 13.sp,
                    fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

/**
 * 微型圆角图标徽章底座。
 */
@Composable
fun FilmlyIconPlate(
    icon: ImageVector,
    modifier: Modifier = Modifier,
    size: Dp = 36.dp,
    accentTinted: Boolean = true
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(10.dp)
    Box(
        modifier = modifier
            .size(size)
            .clip(shape)
            .background(if (accentTinted) c.accentSoft else c.surfaceMuted)
            .border(1.dp, c.hairline, shape),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = if (accentTinted) c.accent else c.inkSecondary,
            modifier = Modifier.size(size * 0.52f)
        )
    }
}

/**
 * 状态胶囊标签。
 */
@Composable
fun FilmlyStatusBadge(
    text: String,
    modifier: Modifier = Modifier,
    accent: Boolean = false
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(999.dp)
    Box(
        modifier = modifier
            .clip(shape)
            .background(if (accent) c.accentSoft else c.surfaceMuted)
            .border(1.dp, if (accent) c.accent.copy(alpha = 0.35f) else c.hairline, shape)
            .padding(horizontal = 10.dp, vertical = 4.dp)
    ) {
        Text(
            text = text,
            color = if (accent) c.accent else c.inkSecondary,
            style = FilmlyTypography.micro
        )
    }
}

/**
 * 栏目眉题行。
 */
@Composable
fun FilmlySectionHeader(
    title: String,
    subtitle: String? = null,
    trailing: (@Composable BoxScope.() -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 2.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(text = title, color = c.inkPrimary, style = FilmlyTypography.sectionHeading)
            if (!subtitle.isNullOrBlank()) {
                Spacer(modifier = Modifier.height(2.dp))
                Text(text = subtitle, color = c.inkSecondary, style = FilmlyTypography.caption)
            }
        }
        if (trailing != null) {
            Box(content = trailing)
        }
    }
}

/**
 * 定制无压迫感扁平输入框（发丝边框 + 暖色调光标）。
 */
@Composable
fun FilmlyTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    leadingIcon: ImageVector? = null,
    singleLine: Boolean = true,
    tag: String? = null
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(c.surfaceMuted)
            .border(1.dp, c.hairline, shape)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (leadingIcon != null) {
            Icon(
                imageVector = leadingIcon,
                contentDescription = null,
                tint = c.inkMuted,
                modifier = Modifier.size(18.dp)
            )
            Spacer(modifier = Modifier.width(10.dp))
        }
        Box(modifier = Modifier.weight(1f)) {
            if (value.isEmpty()) {
                Text(text = placeholder, color = c.inkMuted, style = FilmlyTypography.body)
            }
            BasicTextField(
                value = value,
                onValueChange = onValueChange,
                singleLine = singleLine,
                textStyle = FilmlyTypography.body.copy(color = c.inkPrimary),
                cursorBrush = SolidColor(c.accent),
                modifier = Modifier
                    .fillMaxWidth()
                    .then(if (tag != null) Modifier.semantics { testTag = tag } else Modifier)
            )
        }
    }
}

/**
 * 原版 `FilmlyBrandIcon`：胶片金属圆角徽标。
 */
@Composable
fun FilmlyBrandIcon(
    size: Dp = 32.dp,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(size * 0.28f)
    Box(
        modifier = modifier
            .size(size)
            .clip(shape)
            .background(
                Brush.linearGradient(
                    colors = listOf(Color(0xFF232530), Color(0xFF12141A))
                )
            )
            .border(0.8.dp, c.accent.copy(alpha = 0.45f), shape),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = Icons.Rounded.Movie,
            contentDescription = "Open Filmly",
            tint = c.accent,
            modifier = Modifier.size(size * 0.54f)
        )
    }
}

/**
 * 原版 `FilmlySection`：圆角分组卡片（0.8dp 描边 + 可选组眉题）。
 */
@Composable
fun FilmlySection(
    title: String? = null,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(16.dp)
    Column(modifier = modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (!title.isNullOrBlank()) {
            Text(
                text = title,
                color = c.inkMuted,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(horizontal = 4.dp)
            )
        }
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(shape)
                .background(c.surface)
                .border(0.8.dp, c.hairline, shape),
            content = content
        )
    }
}

/**
 * 原版 `FilmlyListTile`：32dp 图标底座 + 标题/副标题 + 右侧文本/箭头。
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
    onClick: (() -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    Column(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .then(if (tag != null) Modifier.semantics { testTag = tag } else Modifier)
                .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            FilmlyIconPlate(icon = icon, size = 32.dp, accentTinted = emphasized)
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        text = title,
                        color = c.inkPrimary,
                        fontSize = 14.5.sp,
                        fontWeight = FontWeight.Medium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    if (!badgeText.isNullOrBlank()) {
                        FilmlyStatusBadge(text = badgeText, accent = true)
                    }
                }
                if (!subtitle.isNullOrBlank()) {
                    Text(
                        text = subtitle,
                        color = c.inkSecondary,
                        fontSize = 12.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
            if (!trailingText.isNullOrBlank()) {
                Text(text = trailingText, color = c.inkMuted, fontSize = 12.5.sp, maxLines = 1)
            }
            if (onClick != null) {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                    contentDescription = null,
                    tint = c.inkMuted,
                    modifier = Modifier.size(18.dp)
                )
            }
        }
        if (showDividerAfter) {
            HorizontalDivider(
                thickness = 0.6.dp,
                color = c.hairline,
                modifier = Modifier.padding(start = 58.dp)
            )
        }
    }
}

/**
 * 顶栏圆形功能按钮（36dp）。
 */
@Composable
fun FilmlyCircleButton(
    icon: ImageVector,
    contentDescription: String,
    tag: String? = null,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    Box(
        modifier = Modifier
            .size(36.dp)
            .clip(CircleShape)
            .background(c.surface)
            .border(0.8.dp, c.hairline, CircleShape)
            .then(if (tag != null) Modifier.semantics { testTag = tag } else Modifier)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(imageVector = icon, contentDescription = contentDescription, tint = c.inkPrimary, modifier = Modifier.size(18.dp))
    }
}

/**
 * 原版 `FilmlyChip` 胶囊过滤按钮。
 */
@Composable
fun FilmlyChip(
    label: String,
    icon: ImageVector? = null,
    selected: Boolean = false,
    tag: String? = null,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(999.dp)
    Row(
        modifier = Modifier
            .clip(shape)
            .background(if (selected) c.accentSoft else c.surface)
            .border(0.8.dp, if (selected) c.accent.copy(alpha = 0.45f) else c.hairline, shape)
            .then(if (tag != null) Modifier.semantics { testTag = tag } else Modifier)
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        if (icon != null) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = if (selected) c.accent else c.inkSecondary,
                modifier = Modifier.size(14.dp)
            )
        }
        Text(
            text = label,
            color = if (selected) c.accent else c.inkSecondary,
            fontSize = 12.5.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
            maxLines = 1
        )
    }
}
