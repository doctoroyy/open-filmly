package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.CloudQueue
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Lan
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.MovieFilter
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.open_filmly.state.resolvedEmbyUrl
import com.openfilmly.open_filmly.state.resolvedOpenListUrl
import com.openfilmly.open_filmly.state.resolvedWebDavUrl
import com.openfilmly.open_filmly.ui.design.FilmlyBadge
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyCircleButton
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyIconPlate
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyInputTextStyle
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle

// ─────────────────────────────────────────────────────────────────────────────
// 文件源模块共享 UI 组件（居中二级页头、描边浮动标签输入、来源列表行、底部批量导入浮条等）。
// ─────────────────────────────────────────────────────────────────────────────

fun sourcesTypeIcon(type: ResourceSourceType): ImageVector = when (type) {
    ResourceSourceType.LOCAL -> Icons.Rounded.FolderOpen
    ResourceSourceType.WEBDAV -> Icons.Rounded.CloudQueue
    ResourceSourceType.OPENLIST -> Icons.Rounded.Storage
    ResourceSourceType.SMB -> Icons.Rounded.Dns
    ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN -> Icons.Rounded.MovieFilter
    ResourceSourceType.CLOUD -> Icons.Rounded.Lan
}

fun sourcesTypeLabel(type: ResourceSourceType): String = when (type) {
    ResourceSourceType.LOCAL -> "本地目录"
    ResourceSourceType.WEBDAV -> "WebDAV"
    ResourceSourceType.OPENLIST -> "OpenList"
    ResourceSourceType.SMB -> "SMB / NAS"
    ResourceSourceType.EMBY -> "Emby"
    ResourceSourceType.JELLYFIN -> "Jellyfin"
    ResourceSourceType.CLOUD -> "云盘"
}

fun sourcesSummarySubtitle(source: ResourceSource): String {
    val base = when (source.type) {
        ResourceSourceType.WEBDAV -> source.resolvedWebDavUrl().ifBlank { source.endpoint }
        ResourceSourceType.OPENLIST -> source.resolvedOpenListUrl().ifBlank { source.endpoint }
        ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN -> source.resolvedEmbyUrl().ifBlank { source.endpoint }
        ResourceSourceType.SMB -> buildString {
            append(source.endpoint)
            if (source.port.isNotBlank() && source.port != "445") append(":${source.port}")
            val p = source.path.trim('/')
            if (p.isNotEmpty()) append("/$p")
        }
        ResourceSourceType.LOCAL -> source.path
        ResourceSourceType.CLOUD -> source.endpoint
    }
    return if (source.username.isNotBlank()) "$base · ${source.username}" else base.ifBlank { sourcesTypeLabel(source.type) }
}

/**
 * 居中对齐二级页头（对齐 Flutter `add_page` / `edit_page` 与 Swift `SourcesCenteredHeader`）。
 */
@Composable
fun SourcesCenteredHeader(
    title: String,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    trailing: (@Composable () -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(48.dp)
    ) {
        FilmlyCircleButton(
            icon = Icons.Rounded.ChevronLeft,
            contentDescription = "返回",
            size = 38.dp,
            iconSize = 22.dp,
            onClick = onBack,
            modifier = Modifier.align(Alignment.CenterStart)
        )
        Text(
            text = title,
            color = c.textPrimary,
            style = filmlyTextStyle(17, FontWeight.SemiBold, letterSpacing = -0.3),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.Center,
            modifier = Modifier
                .align(Alignment.Center)
                .padding(horizontal = 56.dp)
        )
        if (trailing != null) {
            Box(modifier = Modifier.align(Alignment.CenterEnd)) {
                trailing()
            }
        }
    }
}

/**
 * 对齐 Flutter `_ResourceField` 的描边浮标签输入框（支持 M3 输入行高 1.5、字距 0.5、错误态、前缀图标、后缀操作与单行/密码）。
 */
@Composable
fun SourcesOutlinedField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String,
    modifier: Modifier = Modifier,
    placeholder: String = "",
    prefixIcon: ImageVector? = null,
    obscureText: Boolean = false,
    errorText: String? = null,
    keyboardType: KeyboardType = KeyboardType.Text,
    imeAction: ImeAction = ImeAction.Next,
    onImeAction: (() -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    var focused by remember { mutableStateOf(false) }
    val borderColor = when {
        !errorText.isNullOrBlank() -> c.danger
        focused -> c.accent
        else -> c.borderSubtle
    }
    val labelColor = when {
        !errorText.isNullOrBlank() -> c.danger
        focused -> c.accent
        else -> c.textSecondary
    }
    val shape = RoundedCornerShape(12.dp)

    Column(modifier = modifier.fillMaxWidth()) {
        Box(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 8.dp)
                    .background(c.surface1, shape)
                    .border(if (focused) 1.4.dp else FilmlyColors.borderWidth, borderColor, shape)
                    .padding(horizontal = 13.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (prefixIcon != null) {
                    Icon(
                        imageVector = prefixIcon,
                        contentDescription = null,
                        tint = if (focused) c.accent else c.textMuted,
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(Modifier.width(10.dp))
                }
                BasicTextField(
                    value = value,
                    onValueChange = onValueChange,
                    singleLine = true,
                    textStyle = filmlyInputTextStyle(14.5, color = c.textPrimary),
                    cursorBrush = SolidColor(c.accent),
                    visualTransformation = if (obscureText) PasswordVisualTransformation() else VisualTransformation.None,
                    keyboardOptions = KeyboardOptions(keyboardType = keyboardType, imeAction = imeAction),
                    keyboardActions = KeyboardActions(
                        onDone = { onImeAction?.invoke() },
                        onGo = { onImeAction?.invoke() },
                        onNext = { onImeAction?.invoke() }
                    ),
                    modifier = Modifier
                        .weight(1f)
                        .onFocusChanged { focused = it.isFocused },
                    decorationBox = { innerTextField ->
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 13.dp),
                            contentAlignment = Alignment.CenterStart
                        ) {
                            if (value.isEmpty() && placeholder.isNotEmpty()) {
                                Text(
                                    text = placeholder,
                                    color = c.textMuted,
                                    style = filmlyInputTextStyle(14, color = c.textMuted),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            innerTextField()
                        }
                    }
                )
                if (trailing != null) {
                    Spacer(Modifier.width(6.dp))
                    trailing()
                }
            }

            // 浮动标签槽
            Box(
                modifier = Modifier
                    .padding(start = 12.dp)
                    .offset(y = 0.dp)
                    .background(c.canvas, RoundedCornerShape(4.dp))
                    .padding(horizontal = 5.dp)
            ) {
                Text(
                    text = label,
                    color = labelColor,
                    style = filmlyTextStyle(11.5, FontWeight.SemiBold, lineHeight = 1.2, letterSpacing = 0.2),
                    maxLines = 1
                )
            }
        }
        if (!errorText.isNullOrBlank()) {
            Spacer(Modifier.height(4.dp))
            Text(
                text = errorText,
                color = c.danger,
                style = filmlyTextStyle(11.5, lineHeight = 1.3),
                modifier = Modifier.padding(start = 6.dp)
            )
        }
    }
}

/**
 * 浏览器连接表单内使用的紧凑型输入框。
 */
@Composable
fun SourcesInsetField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String,
    placeholder: String,
    modifier: Modifier = Modifier,
    obscureText: Boolean = false,
    keyboardType: KeyboardType = KeyboardType.Text,
    imeAction: ImeAction = ImeAction.Next,
    onImeAction: (() -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(11.dp)
    Column(modifier = modifier.fillMaxWidth()) {
        Text(
            text = label,
            color = c.textSecondary,
            style = filmlyTextStyle(12, FontWeight.SemiBold, letterSpacing = 0.2)
        )
        Spacer(Modifier.height(5.dp))
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            textStyle = filmlyInputTextStyle(14, color = c.textPrimary),
            cursorBrush = SolidColor(c.accent),
            visualTransformation = if (obscureText) PasswordVisualTransformation() else VisualTransformation.None,
            keyboardOptions = KeyboardOptions(keyboardType = keyboardType, imeAction = imeAction),
            keyboardActions = KeyboardActions(
                onDone = { onImeAction?.invoke() },
                onGo = { onImeAction?.invoke() },
                onNext = { onImeAction?.invoke() }
            ),
            modifier = Modifier
                .fillMaxWidth()
                .background(c.surface2, shape)
                .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
                .padding(horizontal = 12.dp, vertical = 11.dp),
            decorationBox = { innerTextField ->
                Box(contentAlignment = Alignment.CenterStart) {
                    if (value.isEmpty()) {
                        Text(
                            text = placeholder,
                            color = c.textMuted,
                            style = filmlyInputTextStyle(13.5, color = c.textMuted),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    innerTextField()
                }
            }
        )
    }
}

/**
 * 已保存文件源列表行：支持点击浏览、长按/更多图标触发操作菜单，并高亮「已导入」徽标。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun SourcesEntryTile(
    source: ResourceSource,
    onTap: () -> Unit,
    onMore: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    Row(
        modifier = modifier
            .fillMaxWidth()
            .combinedClickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                role = Role.Button,
                onClick = onTap,
                onLongClick = onMore
            )
            .padding(start = 14.dp, top = 12.dp, bottom = 12.dp, end = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        FilmlyIconPlate(
            icon = sourcesTypeIcon(source.type),
            size = 32.dp,
            accentTinted = source.importedPaths.isNotEmpty()
        )
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = source.name.ifBlank { sourcesTypeLabel(source.type) },
                    color = c.textPrimary,
                    style = filmlyTextStyle(15, FontWeight.Medium, letterSpacing = -0.2),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false)
                )
                if (source.importedPaths.isNotEmpty()) {
                    Spacer(Modifier.width(7.dp))
                    FilmlyBadge(label = "已导入", accent = true)
                }
            }
            Spacer(Modifier.height(2.dp))
            Text(
                text = sourcesSummarySubtitle(source),
                color = c.textMuted,
                style = filmlyTextStyle(12),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
        Box(
            modifier = Modifier
                .size(36.dp)
                .filmlyClickable(role = Role.Button, onClick = onMore),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = Icons.Rounded.MoreHoriz,
                contentDescription = "更多操作",
                tint = c.textMuted,
                modifier = Modifier.size(19.dp)
            )
        }
        Icon(
            imageVector = Icons.Rounded.ChevronRight,
            contentDescription = null,
            tint = c.textMuted,
            modifier = Modifier.size(18.dp)
        )
    }
}

/**
 * 浏览器底部多选导入控制条。
 */
@Composable
fun SourcesSelectionImportPanel(
    selectedCount: Int,
    importing: Boolean,
    progressText: String,
    onImport: () -> Unit,
    onClear: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    FilmlyCard(
        modifier = modifier.fillMaxWidth(),
        elevated = true,
        padding = PaddingValues(14.dp),
        radius = 16.dp
    ) {
        if (importing) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                FilmlyLoadingIndicator(radius = 10.dp, strokeWidth = 2.dp)
                Spacer(Modifier.width(10.dp))
                Text(
                    text = progressText.ifBlank { "正在扫描并导入…" },
                    color = c.textPrimary,
                    style = filmlyTextStyle(13.5, FontWeight.Medium),
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Text(
                    text = "已选择 $selectedCount 项",
                    color = c.textPrimary,
                    style = filmlyTextStyle(14, FontWeight.SemiBold, tabularFigures = true),
                    modifier = Modifier.weight(1f)
                )
                FilmlyButton(
                    text = "清空",
                    onClick = onClear,
                    variant = FilmlyButtonVariant.GHOST,
                    height = 38.dp,
                    contentPadding = PaddingValues(horizontal = 12.dp)
                )
                FilmlyButton(
                    text = "导入所选",
                    onClick = onImport,
                    variant = FilmlyButtonVariant.ACCENT,
                    height = 38.dp,
                    contentPadding = PaddingValues(horizontal = 16.dp)
                )
            }
        }
    }
}

/**
 * 小图标圆角方块（支持自定义色彩背景，用于锁定状态行或操作表）。
 */
@Composable
fun SourcesBadgeNote(text: String, modifier: Modifier = Modifier) {
    val c = FilmlyTheme.colors
    Box(
        modifier = modifier
            .background(c.surface2, RoundedCornerShape(6.dp))
            .border(FilmlyColors.borderWidth, c.borderSubtle, RoundedCornerShape(6.dp))
            .padding(horizontal = 8.dp, vertical = 3.dp)
    ) {
        Text(
            text = text,
            color = c.textMuted,
            style = filmlyTextStyle(11, FontWeight.Medium),
            maxLines = 1
        )
    }
}
