package com.openfilmly.desktop.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircleOutline
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.input.pointer.pointerHoverIcon
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.desktop.state.DesktopAppState

/** 桌面端语义色彩令牌（与 Apple / Android Cinema Dark & Editorial Light 严格对齐）。 */
data class DesktopColors(
    val isDark: Boolean,
    val canvas: Color,
    val surface1: Color,
    val surface2: Color,
    val surface3: Color,
    val sidebarBg: Color,
    val sidebarActiveBg: Color,
    val divider: Color,
    val borderSubtle: Color,
    val borderStrong: Color,
    val accent: Color,
    val accentSoft: Color,
    val onAccent: Color,
    val textPrimary: Color,
    val textSecondary: Color,
    val textMuted: Color,
    val success: Color,
    val danger: Color,
    val dangerSoft: Color,
    val toastBg: Color,
    val ratingGold: Color
)

object DesktopPalettes {
    val CinemaDark = DesktopColors(
        isDark = true,
        canvas = Color(0xFF0A0B0E),
        surface1 = Color(0xFF14161D),
        surface2 = Color(0xFF1B1E27),
        surface3 = Color(0xFF252936),
        sidebarBg = Color(0xFF111319),
        sidebarActiveBg = Color(0x28E89B3C),
        divider = Color(0x18FFFFFF),
        borderSubtle = Color(0x1EFFFFFF),
        borderStrong = Color(0x2EFFFFFF),
        accent = Color(0xFFE89B3C),
        accentSoft = Color(0x24E89B3C),
        onAccent = Color(0xFF140E06),
        textPrimary = Color(0xFFF3EFE8),
        textSecondary = Color(0xFFA09C94),
        textMuted = Color(0xFF68655F),
        success = Color(0xFF5FB88C),
        danger = Color(0xFFE25D52),
        dangerSoft = Color(0x20E25D52),
        toastBg = Color(0xEB1B1E27),
        ratingGold = Color(0xFFF0A84B)
    )

    val EditorialLight = DesktopColors(
        isDark = false,
        canvas = Color(0xFFF5F0E7),
        surface1 = Color(0xFFFCF9F3),
        surface2 = Color(0xFFEBE4D7),
        surface3 = Color(0xFFE0D7C7),
        sidebarBg = Color(0xFFF3ECE0),
        sidebarActiveBg = Color(0x20C45B33),
        divider = Color(0x1A1C1814),
        borderSubtle = Color(0x161C1814),
        borderStrong = Color(0x281C1814),
        accent = Color(0xFFC45B33),
        accentSoft = Color(0x1BC45B33),
        onAccent = Color(0xFFFFFDF9),
        textPrimary = Color(0xFF1A1714),
        textSecondary = Color(0xFF635B52),
        textMuted = Color(0xFF948B80),
        success = Color(0xFF3E8C69),
        danger = Color(0xFFC94A3D),
        dangerSoft = Color(0x1AC94A3D),
        toastBg = Color(0xF0FCF9F3),
        ratingGold = Color(0xFFC78626)
    )

    fun resolve(themeMode: String): DesktopColors =
        if (themeMode.equals("light", ignoreCase = true)) EditorialLight else CinemaDark
}

val LocalDesktopColors = staticCompositionLocalOf { DesktopPalettes.CinemaDark }

@Composable
fun DesktopTheme(colors: DesktopColors, content: @Composable () -> Unit) {
    CompositionLocalProvider(LocalDesktopColors provides colors, content = content)
}

@Composable
fun DesktopCard(
    modifier: Modifier = Modifier,
    radius: Dp = 14.dp,
    padding: PaddingValues = PaddingValues(16.dp),
    content: @Composable ColumnScope.() -> Unit
) {
    val c = LocalDesktopColors.current
    val shape = RoundedCornerShape(radius)
    Column(
        modifier = modifier
            .clip(shape)
            .background(c.surface1, shape)
            .border(0.7.dp, c.borderSubtle, shape)
            .padding(padding),
        content = content
    )
}

enum class DesktopButtonStyle { PRIMARY, SECONDARY, GHOST, DANGER }

@Composable
fun DesktopButton(
    text: String,
    icon: ImageVector? = null,
    style: DesktopButtonStyle = DesktopButtonStyle.SECONDARY,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val c = LocalDesktopColors.current
    val bg = when (style) {
        DesktopButtonStyle.PRIMARY -> if (enabled) c.accent else c.surface3
        DesktopButtonStyle.SECONDARY -> c.surface2
        DesktopButtonStyle.GHOST -> Color.Transparent
        DesktopButtonStyle.DANGER -> c.dangerSoft
    }
    val fg = when (style) {
        DesktopButtonStyle.PRIMARY -> if (enabled) c.onAccent else c.textMuted
        DesktopButtonStyle.SECONDARY -> if (enabled) c.textPrimary else c.textMuted
        DesktopButtonStyle.GHOST -> if (enabled) c.textSecondary else c.textMuted
        DesktopButtonStyle.DANGER -> c.danger
    }
    val shape = RoundedCornerShape(10.dp)
    Row(
        modifier = modifier
            .height(36.dp)
            .clip(shape)
            .background(bg, shape)
            .then(
                if (style == DesktopButtonStyle.SECONDARY) Modifier.border(0.6.dp, c.borderSubtle, shape) else Modifier
            )
            .pointerHoverIcon(PointerIcon.Hand)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        if (icon != null) {
            Icon(icon, contentDescription = null, tint = fg, modifier = Modifier.size(16.dp))
        }
        Text(
            text = text,
            color = fg,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1
        )
    }
}

@Composable
fun DesktopTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    label: String? = null,
    singleLine: Boolean = true,
    modifier: Modifier = Modifier
) {
    val c = LocalDesktopColors.current
    val shape = RoundedCornerShape(10.dp)
    Column(modifier = modifier.fillMaxWidth()) {
        if (label != null) {
            Text(
                text = label,
                color = c.textSecondary,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(bottom = 5.dp)
            )
        }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .clip(shape)
                .background(c.surface2, shape)
                .border(0.7.dp, c.borderSubtle, shape)
                .padding(horizontal = 12.dp, vertical = 9.dp)
        ) {
            if (value.isEmpty()) {
                Text(placeholder, color = c.textMuted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            BasicTextField(
                value = value,
                onValueChange = onValueChange,
                singleLine = singleLine,
                textStyle = TextStyle(color = c.textPrimary, fontSize = 13.sp),
                cursorBrush = SolidColor(c.accent),
                modifier = Modifier.fillMaxWidth()
            )
        }
    }
}

@Composable
fun DesktopArtworkBox(
    state: DesktopAppState,
    artworkPath: String?,
    fallbackTitle: String,
    modifier: Modifier = Modifier
) {
    val c = LocalDesktopColors.current
    var bitmap by remember(artworkPath) { mutableStateOf<ImageBitmap?>(null) }

    LaunchedEffect(artworkPath) {
        bitmap = state.loadArtworkBitmap(artworkPath, state.ui.value.config.tmdbImageBaseUrl.ifBlank { "https://image.tmdb.org/t/p" })
    }

    Box(
        modifier = modifier.background(
            Brush.linearGradient(
                listOf(c.surface2, c.surface3)
            )
        ),
        contentAlignment = Alignment.Center
    ) {
        val loaded = bitmap
        if (loaded != null) {
            Image(
                bitmap = loaded,
                contentDescription = fallbackTitle,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize()
            )
        } else {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center,
                modifier = Modifier.padding(12.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Movie,
                    contentDescription = null,
                    tint = c.textMuted.copy(alpha = 0.65f),
                    modifier = Modifier.size(28.dp)
                )
                Spacer(Modifier.height(6.dp))
                Text(
                    text = fallbackTitle,
                    color = c.textSecondary,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 2,
                    textAlign = TextAlign.Center,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

@Composable
fun DesktopToastHost(message: String?) {
    if (message.isNullOrBlank()) return
    val c = LocalDesktopColors.current
    val shape = RoundedCornerShape(999.dp)
    Box(
        modifier = Modifier
            .fillMaxSize()
            .padding(bottom = 24.dp),
        contentAlignment = Alignment.BottomCenter
    ) {
        Row(
            modifier = Modifier
                .widthIn(max = 440.dp)
                .clip(shape)
                .background(c.toastBg, shape)
                .border(0.8.dp, c.borderStrong, shape)
                .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Icon(Icons.Rounded.CheckCircleOutline, contentDescription = null, tint = c.accent, modifier = Modifier.size(16.dp))
            Text(
                text = message,
                color = c.textPrimary,
                fontSize = 13.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
fun DesktopBrandMark(size: Dp = 26.dp) {
    val c = LocalDesktopColors.current
    val shape = RoundedCornerShape(7.dp)
    Box(
        modifier = Modifier
            .size(size)
            .clip(shape)
            .background(
                Brush.linearGradient(listOf(c.accent, Color(0xFFD96F2B)))
            ),
        contentAlignment = Alignment.Center
    ) {
        Box(
            modifier = Modifier
                .size(10.dp)
                .clip(CircleShape)
                .background(Color(0xFF140E06).copy(alpha = 0.72f))
        )
    }
}
