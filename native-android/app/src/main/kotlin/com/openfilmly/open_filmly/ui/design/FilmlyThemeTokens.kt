package com.openfilmly.open_filmly.ui.design

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Open Filmly 专属双主题设计系统令牌：
 * - cinemaDark: 暗影银幕美学（深夜煤炭黑 + 暖金珀聚焦）
 * - editorialLight: 纸本映象美学（温润米纸底 + 陶土红朱印 + 浓缩黑咖悬浮坞站）
 * 全程彻底摒弃原生默认绿/蓝控件与标准 BottomNavigation 样式。
 */
@Immutable
data class FilmlyColors(
    val isDark: Boolean,
    val canvas: Color,
    val surface: Color,
    val surfaceElevated: Color,
    val surfaceMuted: Color,
    val inkPrimary: Color,
    val inkSecondary: Color,
    val inkMuted: Color,
    val accent: Color,
    val onAccent: Color,
    val accentSoft: Color,
    val hairline: Color,
    val dockBackground: Color,
    val dockBorder: Color,
    val dockInactiveInk: Color,
    val destructive: Color,
    val success: Color,
    val switchTrackOff: Color,
    val switchThumbOff: Color,
)

object FilmlyPalettes {
    val CinemaDark = FilmlyColors(
        isDark = true,
        canvas = Color(0xFF0A0B0E),
        surface = Color(0xFF13151B),
        surfaceElevated = Color(0xFF1A1D25),
        surfaceMuted = Color(0xFF212530),
        inkPrimary = Color(0xFFF4EFE6),
        inkSecondary = Color(0xFFA8A39A),
        inkMuted = Color(0xFF6F6C65),
        accent = Color(0xFFE89B3C),
        onAccent = Color(0xFF140D05),
        accentSoft = Color(0x24E89B3C),
        hairline = Color(0x16FFFFFF),
        dockBackground = Color(0xEB15181F),
        dockBorder = Color(0x24FFFFFF),
        dockInactiveInk = Color(0x99F4EFE6),
        destructive = Color(0xFFE06458),
        success = Color(0xFF53B888),
        switchTrackOff = Color(0xFF272B36),
        switchThumbOff = Color(0xFFB8B3AA),
    )

    val EditorialLight = FilmlyColors(
        isDark = false,
        canvas = Color(0xFFF5F0E7),
        surface = Color(0xFFFCF9F3),
        surfaceElevated = Color(0xFFFDFBF6),
        surfaceMuted = Color(0xFFEAE3D5),
        inkPrimary = Color(0xFF191714),
        inkSecondary = Color(0xFF625B51),
        inkMuted = Color(0xFF8F8679),
        accent = Color(0xFFC45B33),
        onAccent = Color(0xFFFCF9F3),
        accentSoft = Color(0x1EC45B33),
        hairline = Color(0x1A191714),
        dockBackground = Color(0xEB1A1714),
        dockBorder = Color(0x29FFFFFF),
        dockInactiveInk = Color(0x99FCF9F3),
        destructive = Color(0xFFB84336),
        success = Color(0xFF3E8C66),
        switchTrackOff = Color(0xFFE0D7C6),
        switchThumbOff = Color(0xFF70685D),
    )

    fun forThemeMode(mode: String): FilmlyColors =
        if (mode.equals("light", ignoreCase = true)) EditorialLight else CinemaDark
}

object FilmlyTypography {
    val displaySerif = FontFamily.Serif
    val bodySans = FontFamily.SansSerif
    val mono = FontFamily.Monospace

    val heroTitle = TextStyle(
        fontFamily = displaySerif,
        fontWeight = FontWeight.Bold,
        fontSize = 28.sp,
        lineHeight = 34.sp,
        letterSpacing = (-0.4).sp
    )

    val screenTitle = TextStyle(
        fontFamily = displaySerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 23.sp,
        lineHeight = 29.sp,
        letterSpacing = (-0.2).sp
    )

    val sectionHeading = TextStyle(
        fontFamily = bodySans,
        fontWeight = FontWeight.SemiBold,
        fontSize = 17.sp,
        lineHeight = 22.sp
    )

    val cardTitle = TextStyle(
        fontFamily = bodySans,
        fontWeight = FontWeight.SemiBold,
        fontSize = 15.sp,
        lineHeight = 20.sp
    )

    val body = TextStyle(
        fontFamily = bodySans,
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 20.sp
    )

    val caption = TextStyle(
        fontFamily = bodySans,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp
    )

    val micro = TextStyle(
        fontFamily = mono,
        fontWeight = FontWeight.Medium,
        fontSize = 11.sp,
        lineHeight = 14.sp
    )
}

object FilmlyDimens {
    val radiusSmall = 10.dp
    val radiusCard = 16.dp
    val radiusHero = 20.dp
    val radiusPill = 999.dp
    val dockBottomClearance = 96.dp
}

val LocalFilmlyColors = staticCompositionLocalOf { FilmlyPalettes.CinemaDark }

object FilmlyTheme {
    val colors: FilmlyColors
        @Composable
        get() = LocalFilmlyColors.current
}

@Composable
fun FilmlyThemeProvider(
    themeMode: String,
    content: @Composable () -> Unit
) {
    val palette = FilmlyPalettes.forThemeMode(themeMode)
    CompositionLocalProvider(LocalFilmlyColors provides palette) {
        content()
    }
}
