package com.openfilmly.open_filmly.ui.design

import android.graphics.BlurMaskFilter
import android.os.Build
import androidx.compose.foundation.IndicationNodeFactory
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.TextSelectionColors
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.LocalMinimumInteractiveComponentSize
import androidx.compose.material3.LocalRippleConfiguration
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.drawOutline
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.node.DelegatableNode
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp

/**
 * Flutter `BoxShadow`：颜色 + 模糊半径 + 偏移（逻辑像素）。
 */
@Immutable
data class FilmlyShadow(
    val color: Color,
    val blurRadius: Dp,
    val offsetX: Dp = 0.dp,
    val offsetY: Dp = 0.dp
)

/**
 * Open Filmly 自研双主题语义 Token，字段与 Flutter `lib/design/filmly_tokens.dart` 的 `FilmlyThemeTokens` 一一对应：
 * - 暗夜影院 · 胶片琥珀（[FilmlyPalettes.CinemaDark]，默认）
 * - 暖纸杂志 · 焦糖墨色（[FilmlyPalettes.EditorialLight]）
 */
@Immutable
data class FilmlyColors(
    val isDark: Boolean,
    val canvas: Color,
    val surface1: Color,
    val surface2: Color,
    val surface3: Color,
    val dockBackground: Color,
    val dockBorder: Color,
    val dockActiveFill: Color,
    val dockActiveForeground: Color,
    val dockInactiveForeground: Color,
    val divider: Color,
    val borderSubtle: Color,
    val accent: Color,
    val accentSoft: Color,
    val onAccent: Color,
    val primary: Color,
    val onPrimary: Color,
    val textPrimary: Color,
    val textSecondary: Color,
    val textMuted: Color,
    val iconPlateBg: Color,
    val iconPlateFg: Color,
    val iconPlateAccentBg: Color,
    val iconPlateAccentFg: Color,
    val success: Color,
    val successSoft: Color,
    val danger: Color,
    val dangerSoft: Color,
    val ratingGold: Color,
) {
    /** Flutter `cardShadow`。 */
    val cardShadow: List<FilmlyShadow>
        get() = if (isDark) CARD_SHADOW_DARK else CARD_SHADOW_LIGHT

    /** Flutter `floatingShadow`。 */
    val floatingShadow: List<FilmlyShadow>
        get() = if (isDark) FLOATING_SHADOW_DARK else FLOATING_SHADOW_LIGHT

    // ── 旧字段名（上一版 Kotlin 壳自拟的命名）：保留为到 Flutter Token 的别名，新代码请用上面的同名 Token ──
    val surface: Color get() = surface1
    val surfaceElevated: Color get() = surface2
    val surfaceMuted: Color get() = surface2
    val inkPrimary: Color get() = textPrimary
    val inkSecondary: Color get() = textSecondary
    val inkMuted: Color get() = textMuted
    val hairline: Color get() = borderSubtle
    val dockInactiveInk: Color get() = dockInactiveForeground
    val destructive: Color get() = danger
    val switchTrackOff: Color get() = surface3
    val switchThumbOff: Color get() = if (isDark) textPrimary else Color.White
    val borderStrong: Color get() = if (isDark) Color.White.copy(alpha = 0.18f) else Color(0x281C1814)

    companion object {
        /** Flutter `FilmlyThemeTokens.borderWidth`。 */
        val borderWidth: Dp = 0.6.dp

        private val CARD_SHADOW_DARK = listOf(FilmlyShadow(Color(0x3D000000), 16.dp, offsetY = 6.dp))
        private val CARD_SHADOW_LIGHT = listOf(FilmlyShadow(Color(0x0D1A1714), 12.dp, offsetY = 3.dp))
        private val FLOATING_SHADOW_DARK = listOf(FilmlyShadow(Color(0x66000000), 28.dp, offsetY = 10.dp))
        private val FLOATING_SHADOW_LIGHT = listOf(FilmlyShadow(Color(0x281A1714), 24.dp, offsetY = 10.dp))
    }
}

object FilmlyPalettes {
    /** 默认主题：暗夜影院 · 胶片琥珀（Cinema Obsidian & Warm Amber）。 */
    val CinemaDark = FilmlyColors(
        isDark = true,
        canvas = Color(0xFF0A0B0E),
        surface1 = Color(0xFF13151B),
        surface2 = Color(0xFF1B1E26),
        surface3 = Color(0xFF252934),
        dockBackground = Color(0xDF14161D),
        dockBorder = Color(0x28FFFFFF),
        dockActiveFill = Color(0x26E89B3C),
        dockActiveForeground = Color(0xFFF0A84B),
        dockInactiveForeground = Color(0xFF8A8780),
        divider = Color(0x18FFFFFF),
        borderSubtle = Color(0x1EFFFFFF),
        accent = Color(0xFFE89B3C),
        accentSoft = Color(0x24E89B3C),
        onAccent = Color(0xFF140E06),
        primary = Color(0xFFE89B3C),
        onPrimary = Color(0xFF140E06),
        textPrimary = Color(0xFFF3EFE8),
        textSecondary = Color(0xFFA09C94),
        textMuted = Color(0xFF68655F),
        iconPlateBg = Color(0xFF1E212B),
        iconPlateFg = Color(0xFFE6E1D7),
        iconPlateAccentBg = Color(0x24E89B3C),
        iconPlateAccentFg = Color(0xFFF0A84B),
        success = Color(0xFF5FB88C),
        successSoft = Color(0x205FB88C),
        danger = Color(0xFFE25D52),
        dangerSoft = Color(0x20E25D52),
        ratingGold = Color(0xFFF0A84B),
    )

    /** 浅色主题：暖纸杂志 · 焦糖墨色（Warm Editorial Ivory & Espresso）。 */
    val EditorialLight = FilmlyColors(
        isDark = false,
        canvas = Color(0xFFF5F0E7),
        surface1 = Color(0xFFFCF9F3),
        surface2 = Color(0xFFEBE4D7),
        surface3 = Color(0xFFE0D7C7),
        dockBackground = Color(0xF0FCF9F3),
        dockBorder = Color(0x221C1814),
        dockActiveFill = Color(0x20C45B33),
        dockActiveForeground = Color(0xFFC45B33),
        dockInactiveForeground = Color(0xFF635B52),
        divider = Color(0x1A1C1814),
        borderSubtle = Color(0x161C1814),
        accent = Color(0xFFC45B33),
        accentSoft = Color(0x1BC45B33),
        onAccent = Color(0xFFFFFDF9),
        primary = Color(0xFF1A1714),
        onPrimary = Color(0xFFFCF9F3),
        textPrimary = Color(0xFF1A1714),
        textSecondary = Color(0xFF635B52),
        textMuted = Color(0xFF948B80),
        iconPlateBg = Color(0xFFEFE9DD),
        iconPlateFg = Color(0xFF2B2621),
        iconPlateAccentBg = Color(0x1FC45B33),
        iconPlateAccentFg = Color(0xFFC45B33),
        success = Color(0xFF3E8C69),
        successSoft = Color(0x1A3E8C69),
        danger = Color(0xFFC94A3D),
        dangerSoft = Color(0x1AC94A3D),
        ratingGold = Color(0xFFC78626),
    )

    /** `light` → 暖纸浅色；其余（含 `dark` 与未解析的 `system`）→ 暗夜影院。 */
    fun forThemeMode(mode: String): FilmlyColors =
        if (mode.trim().equals("light", ignoreCase = true)) EditorialLight else CinemaDark
}

/** Flutter `FilmlyThemePreference`：外观主题偏好。 */
enum class FilmlyThemePreference(val storageValue: String, val label: String) {
    DARK("dark", "暗夜影院"),
    LIGHT("light", "暖纸浅色"),
    SYSTEM("system", "跟随系统");

    companion object {
        fun fromStorage(raw: String?): FilmlyThemePreference = when (raw?.trim()?.lowercase()) {
            "light" -> LIGHT
            "system" -> SYSTEM
            else -> DARK
        }
    }
}

// ───────────────────────────── 排版 ─────────────────────────────

/**
 * Flutter 版是 Material 3：`filmly_theme.dart` 的 textTheme 只覆盖了字号 / 字重 / 个别字距，
 * 因此没有显式写 `height` / `letterSpacing` 的 `Text` 继承 M3 `bodyMedium` 的默认值（行高 = 字号 × 1.43、字距 0.25）；
 * `TextField` 内的文字继承 `bodyLarge`（行高 1.5、字距 0.5）。
 */
object FilmlyTextDefaults {
    const val LINE_HEIGHT = 1.43f
    const val LETTER_SPACING = 0.25f
    const val INPUT_LINE_HEIGHT = 1.5f
    const val INPUT_LETTER_SPACING = 0.5f

    /** Flutter M3 文本的行距分配方式（`TextLeadingDistribution.even`）：多出来的行高上下均分，不裁首尾行。 */
    val lineHeightStyle = LineHeightStyle(
        alignment = LineHeightStyle.Alignment.Center,
        trim = LineHeightStyle.Trim.None
    )

    /** 关闭 Android 额外的字体内边距，行盒高度严格等于 字号 × 行高。 */
    val platformStyle = PlatformTextStyle(includeFontPadding = false)
}

/**
 * 统一的文本样式入口：把 Flutter 的 `TextStyle(fontSize:, fontWeight:, height:, letterSpacing:)` 原样搬过来。
 *
 * - Flutter `Text` **没有**显式写 `height` / `letterSpacing` 时用默认值（1.43 / 0.25）；
 * - 显式写了的照抄，例如 `TextStyle(fontSize: 15, letterSpacing: -0.2)` → `filmlyTextStyle(15, letterSpacing = -0.2)`，
 *   `TextStyle(fontSize: 12, height: 1.35)` → `filmlyTextStyle(12, lineHeight = 1.35)`。
 *
 * @param size 字号（Flutter 逻辑像素 = sp）
 * @param lineHeight 行高倍数（Flutter `height`）
 * @param letterSpacing 字距（Flutter 逻辑像素 = sp）
 * @param tabularFigures 等宽数字（Flutter `FontFeature.tabularFigures()`）
 */
fun filmlyTextStyle(
    size: Number,
    weight: FontWeight = FontWeight.Normal,
    lineHeight: Number = FilmlyTextDefaults.LINE_HEIGHT,
    letterSpacing: Number = FilmlyTextDefaults.LETTER_SPACING,
    color: Color = Color.Unspecified,
    tabularFigures: Boolean = false,
    fontFamily: FontFamily? = null
): TextStyle = TextStyle(
    color = color,
    fontSize = size.toFloat().sp,
    fontWeight = weight,
    fontFamily = fontFamily,
    fontFeatureSettings = if (tabularFigures) "tnum" else null,
    lineHeight = lineHeight.toFloat().em,
    letterSpacing = letterSpacing.toFloat().sp,
    lineHeightStyle = FilmlyTextDefaults.lineHeightStyle,
    platformStyle = FilmlyTextDefaults.platformStyle
)

/** `TextField` 内文字的样式入口：默认行高 1.5、字距 0.5（M3 `bodyLarge`）。 */
fun filmlyInputTextStyle(
    size: Number,
    weight: FontWeight = FontWeight.Normal,
    lineHeight: Number = FilmlyTextDefaults.INPUT_LINE_HEIGHT,
    letterSpacing: Number = FilmlyTextDefaults.INPUT_LETTER_SPACING,
    color: Color = Color.Unspecified
): TextStyle = filmlyTextStyle(size, weight, lineHeight, letterSpacing, color)

/**
 * 语义排版档位。前 6 个对应 Flutter `buildFilmlyTheme` 的 textTheme；
 * 其余为上一版 Kotlin 壳自拟的档位，保留给尚未迁移的页面使用。
 */
object FilmlyTypography {
    val displaySerif = FontFamily.Serif
    val bodySans = FontFamily.SansSerif
    val mono = FontFamily.Monospace

    val headlineLarge = filmlyTextStyle(32, FontWeight.ExtraBold, lineHeight = 1.25, letterSpacing = -0.8)
    val headlineMedium = filmlyTextStyle(24, FontWeight.Bold, lineHeight = 1.29, letterSpacing = -0.5)
    val titleLarge = filmlyTextStyle(18, FontWeight.Bold, lineHeight = 1.27, letterSpacing = -0.4)
    val bodyLarge = filmlyTextStyle(14, FontWeight.Normal, lineHeight = 1.5, letterSpacing = 0.5)
    val bodyMedium = filmlyTextStyle(13, FontWeight.Normal)
    val labelLarge = filmlyTextStyle(14, FontWeight.SemiBold, lineHeight = 1.43, letterSpacing = -0.2)

    val heroTitle = filmlyTextStyle(28, FontWeight.Bold, lineHeight = 1.21, letterSpacing = -0.4)
    val screenTitle = filmlyTextStyle(26, FontWeight.ExtraBold, lineHeight = 1.12, letterSpacing = -0.7)
    val sectionHeading = filmlyTextStyle(17, FontWeight.SemiBold, lineHeight = 1.3, letterSpacing = -0.2)
    val cardTitle = filmlyTextStyle(15, FontWeight.SemiBold, letterSpacing = -0.2)
    val body = filmlyTextStyle(14)
    val caption = filmlyTextStyle(12, FontWeight.Medium)
    val micro = filmlyTextStyle(10.5, FontWeight.Bold, letterSpacing = 0.4)
}

object FilmlyDimens {
    val radiusSmall = 10.dp
    val radiusCard = 16.dp
    val radiusHero = 20.dp
    val radiusPill = 999.dp

    /** 坞站占位高度（旧值）；新代码请用 [FilmlyMetrics.bottomScrollClearance]。 */
    val dockBottomClearance = 112.dp
}

/** 跨端间距与安全区域度量（Flutter `FilmlyMetrics`），确保悬浮坞站不遮挡页面底部内容。 */
object FilmlyMetrics {
    fun pageHorizontalPadding(isMobile: Boolean): Dp = if (isMobile) 16.dp else 28.dp

    fun bottomScrollClearance(isMobile: Boolean): Dp = if (isMobile) 112.dp else 36.dp
}

// ───────────────────────────── 主题注入 ─────────────────────────────

val LocalFilmlyColors = staticCompositionLocalOf { FilmlyPalettes.CinemaDark }

/**
 * 当前是否为宽屏侧边栏布局（Flutter 的桌面分支：最短边 ≥ 600 且宽 ≥ 840）。
 * 由壳层注入；页面用它在 `isMobile` / 桌面两套度量之间选择。
 */
val LocalFilmlyUsesSidebarLayout = staticCompositionLocalOf { false }

object FilmlyTheme {
    val colors: FilmlyColors
        @Composable
        get() = LocalFilmlyColors.current

    /** Flutter `PlatformCapabilities.isMobile` 且宽度 < 840 的移动端布局分支。 */
    val isMobileLayout: Boolean
        @Composable
        get() = !LocalFilmlyUsesSidebarLayout.current
}

/** 无任何视觉反馈的 Indication：等价 Flutter 主题里的 `NoSplash` + 透明 highlight。 */
private object FilmlyNoIndication : IndicationNodeFactory {
    private class NoIndicationNode : Modifier.Node()

    override fun create(interactionSource: InteractionSource): DelegatableNode = NoIndicationNode()
    override fun hashCode(): Int = -1
    override fun equals(other: Any?): Boolean = other === this
}

/** 把主题偏好（`dark` / `light` / `system`）解析成一套 Token。 */
@Composable
fun resolveFilmlyColors(themeMode: String): FilmlyColors =
    when (FilmlyThemePreference.fromStorage(themeMode)) {
        FilmlyThemePreference.DARK -> FilmlyPalettes.CinemaDark
        FilmlyThemePreference.LIGHT -> FilmlyPalettes.EditorialLight
        FilmlyThemePreference.SYSTEM ->
            if (isSystemInDarkTheme()) FilmlyPalettes.CinemaDark else FilmlyPalettes.EditorialLight
    }

/**
 * 应用主题根：注入语义 Token，并把 Compose Material 3 的默认行为对齐到 Flutter 自绘组件：
 * - 关闭水波纹与按压高亮（Flutter `NoSplash` + 透明 highlight）；
 * - 取消 48dp 最小触控尺寸强制（Flutter 组件按自己的尺寸布局）；
 * - 默认文本样式 = Flutter `bodyMedium`（13sp、行高 1.43、字距 0.25、次级文本色），行高用 em 表示，
 *   所以只改字号的 `Text` 也会像 Flutter 一样按比例继承行高；
 * - Material 3 的 ColorScheme 映射自 Token（弹窗、菜单等系统组件不会冒出默认紫色）。
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FilmlyThemeProvider(
    themeMode: String,
    content: @Composable () -> Unit
) {
    FilmlyThemeProvider(colors = resolveFilmlyColors(themeMode), content = content)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FilmlyThemeProvider(
    colors: FilmlyColors,
    content: @Composable () -> Unit
) {
    val scheme = if (colors.isDark) {
        darkColorScheme(
            primary = colors.primary,
            onPrimary = colors.onPrimary,
            primaryContainer = colors.accentSoft,
            onPrimaryContainer = colors.accent,
            secondary = colors.accent,
            onSecondary = colors.onAccent,
            tertiary = colors.accent,
            onTertiary = colors.onAccent,
            background = colors.canvas,
            onBackground = colors.textPrimary,
            surface = colors.surface1,
            onSurface = colors.textPrimary,
            surfaceVariant = colors.surface2,
            onSurfaceVariant = colors.textSecondary,
            surfaceContainerLowest = colors.canvas,
            surfaceContainerLow = colors.surface1,
            surfaceContainer = colors.surface1,
            surfaceContainerHigh = colors.surface2,
            surfaceContainerHighest = colors.surface3,
            surfaceTint = Color.Transparent,
            inverseSurface = colors.textPrimary,
            inverseOnSurface = colors.surface1,
            outline = colors.borderSubtle,
            outlineVariant = colors.divider,
            error = colors.danger,
            onError = colors.onAccent,
            scrim = Color.Black
        )
    } else {
        lightColorScheme(
            primary = colors.primary,
            onPrimary = colors.onPrimary,
            primaryContainer = colors.accentSoft,
            onPrimaryContainer = colors.accent,
            secondary = colors.accent,
            onSecondary = colors.onAccent,
            tertiary = colors.accent,
            onTertiary = colors.onAccent,
            background = colors.canvas,
            onBackground = colors.textPrimary,
            surface = colors.surface1,
            onSurface = colors.textPrimary,
            surfaceVariant = colors.surface2,
            onSurfaceVariant = colors.textSecondary,
            surfaceContainerLowest = colors.canvas,
            surfaceContainerLow = colors.surface1,
            surfaceContainer = colors.surface1,
            surfaceContainerHigh = colors.surface2,
            surfaceContainerHighest = colors.surface3,
            surfaceTint = Color.Transparent,
            inverseSurface = colors.textPrimary,
            inverseOnSurface = colors.surface1,
            outline = colors.borderSubtle,
            outlineVariant = colors.divider,
            error = colors.danger,
            onError = colors.onAccent,
            scrim = Color.Black
        )
    }

    MaterialTheme(colorScheme = scheme) {
        CompositionLocalProvider(
            LocalFilmlyColors provides colors,
            LocalIndication provides FilmlyNoIndication,
            LocalRippleConfiguration provides null,
            LocalMinimumInteractiveComponentSize provides 0.dp,
            LocalContentColor provides colors.textPrimary,
            LocalTextStyle provides FilmlyTypography.bodyMedium.copy(color = colors.textSecondary),
            LocalTextSelectionColors provides TextSelectionColors(
                handleColor = colors.accent,
                backgroundColor = colors.accentSoft
            ),
            content = content
        )
    }
}

// ───────────────────────────── 装饰（BoxDecoration 等价物） ─────────────────────────────

/**
 * 按 Flutter `BoxShadow` 的语义在内容下方绘制柔和投影（模糊半径 → sigma 的换算与 Flutter / Skia 相同）。
 * 需要放在 `background` / `clip` 之前。
 */
fun Modifier.filmlyShadow(shadows: List<FilmlyShadow>, shape: Shape): Modifier {
    // Android 8.x 的硬件加速画布不支持模糊遮罩（会画成一块生硬的色块），宁可不画阴影。
    if (shadows.isEmpty() || Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return this
    return drawWithCache {
        val outline = shape.createOutline(size, layoutDirection, this)
        val paints = shadows.map { shadow ->
            Paint().also { paint ->
                val frameworkPaint = paint.asFrameworkPaint()
                frameworkPaint.isAntiAlias = true
                frameworkPaint.color = shadow.color.toArgb()
                val blurPx = shadow.blurRadius.toPx()
                if (blurPx > 0f) {
                    frameworkPaint.maskFilter = BlurMaskFilter(blurPx, BlurMaskFilter.Blur.NORMAL)
                }
            }
        }
        onDrawBehind {
            shadows.forEachIndexed { index, shadow ->
                translate(shadow.offsetX.toPx(), shadow.offsetY.toPx()) {
                    drawIntoCanvas { canvas -> canvas.drawOutline(outline, paints[index]) }
                }
            }
        }
    }
}

fun Modifier.filmlyShadow(shadows: List<FilmlyShadow>, radius: Dp): Modifier =
    filmlyShadow(shadows, RoundedCornerShape(radius))

/**
 * Flutter `FilmlyThemeTokens.cardDecoration`：卡片容器装饰——表面色 + 0.6 微描边 + 卡片浮影。
 * 不裁剪内容；需要裁剪时另加 `clip`。
 */
@Composable
fun Modifier.filmlyCardDecoration(
    radius: Dp = 16.dp,
    color: Color? = null,
    withBorder: Boolean = true,
    withShadow: Boolean = true
): Modifier {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(radius)
    return this
        .then(if (withShadow) Modifier.filmlyShadow(c.cardShadow, shape) else Modifier)
        .background(color ?: c.surface1, shape)
        .then(if (withBorder) Modifier.border(FilmlyColors.borderWidth, c.borderSubtle, shape) else Modifier)
}

/** Flutter `floatingDecoration`：悬浮输入栏、弹窗与独立浮层装饰。 */
@Composable
fun Modifier.filmlyFloatingDecoration(
    radius: Dp = 18.dp,
    color: Color? = null
): Modifier {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(radius)
    return this
        .filmlyShadow(c.floatingShadow, shape)
        .background(color ?: c.surface1, shape)
        .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
}

/** Flutter `insetDecoration`：内嵌输入框或卡片内子区块装饰。 */
@Composable
fun Modifier.filmlyInsetDecoration(
    radius: Dp = 12.dp,
    color: Color? = null
): Modifier {
    val c = FilmlyTheme.colors
    return this.background(color ?: c.surface2, RoundedCornerShape(radius))
}
