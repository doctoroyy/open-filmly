package com.openfilmly.core.playback

import com.openfilmly.core.models.ContentSegment
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.PlaybackProgress
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.util.Base64
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// 播放器页的纯逻辑部分（1:1 对齐 Flutter `player_page.dart` / `subtitle_preference.dart` /
// `external_subtitle_finder.dart` / `subtitle_text_normalizer.dart` / `smart_skip_service.dart`，
// 并与 Swift `PlayerSupport.swift` 的最终实现保持一致），放在 Core 里以便 JVM 单测。

// ───────────────────────────── 外挂字幕发现 ─────────────────────────────

/** 视频旁边发现的一条外挂字幕。 */
data class ExternalSubtitleFile(
    /** 字幕文件路径（本地绝对路径，或 SMB / WebDAV 上的服务器路径）。 */
    val path: String,
    /** 字幕面板里显示的标签。 */
    val label: String,
    /** 从文件名推断的语言标记（`chs`、`en`…）。 */
    val languageHint: String? = null
) {
    /** 可直接交给播放内核的地址：已有 scheme 的原样返回，本地路径转成 `file://`。 */
    val uri: String
        get() = if (PlaybackUriClassifier.hasScheme(path)) path else PlaybackUrlBuilder.fileUri(path)
}

/**
 * 查找与视频同名的外挂字幕：`Movie.srt`、`Movie.chs.ass`、`Movie.zh-CN.srt`…
 * 简体中文排最前，其次繁体、英文、其它带语言标记的、最后是无标记的。
 */
object ExternalSubtitleFinder {
    val supportedExtensions: Set<String> = setOf(".srt", ".ass", ".ssa", ".vtt", ".sub")

    private val langTag = Regex(
        """\.(chs|cht|zh|zh-cn|zh-tw|zh-hk|chi|cn|tc|sc|en|eng|ja|jp|jpn|ko|kor|fr|de|es|ru)(?:\.|$)""",
        RegexOption.IGNORE_CASE
    )

    /** 本地视频同目录下的外挂字幕；网络地址返回空（由片源解析器按目录列表另行匹配）。 */
    fun findFor(mediaUri: String): List<ExternalSubtitleFile> {
        val localPath = PlaybackUriClassifier.localFilePath(mediaUri) ?: return emptyList()
        val video = File(localPath)
        if (!video.isFile) return emptyList()
        val siblings = runCatching { video.parentFile?.listFiles() }.getOrNull() ?: return emptyList()
        return findAmongSiblings(video.path, siblings.filter { it.isFile }.map { it.path })
    }

    /**
     * 在已经拿到的同目录文件列表里匹配字幕（本地或网络目录通用）。
     * 返回项的 [ExternalSubtitleFile.path] 保持原值，调用方可再换成代理 / WebDAV 地址。
     */
    fun findAmongSiblings(mediaPath: String, siblingPaths: Iterable<String>): List<ExternalSubtitleFile> {
        val stem = stem(mediaPath).lowercase(Locale.ROOT)
        if (stem.isEmpty()) return emptyList()

        val results = mutableListOf<ExternalSubtitleFile>()
        for (siblingPath in siblingPaths) {
            val name = basename(siblingPath)
            if (dottedExtension(name) !in supportedExtensions) continue
            val lower = name.lowercase(Locale.ROOT)
            val nameStem = stem(name).lowercase(Locale.ROOT)
            // 完全同名，或「同名 + 语言 / 其它标记」（Movie.chs、Movie.zh-CN）。
            if (nameStem != stem && !lower.startsWith("$stem.")) continue
            val lang = languageFromName(name)
            results += ExternalSubtitleFile(path = siblingPath, label = playerLabel(name, lang), languageHint = lang)
        }
        return results.sortedWith(
            compareBy<ExternalSubtitleFile> { langRank(it.languageHint) }.thenBy { it.label.lowercase(Locale.ROOT) }
        )
    }

    /** 字幕面板里的外挂字幕标签，例如 `外挂 · 简体中文 (Movie.chs.srt)`。 */
    fun playerLabel(fileName: String, language: String?): String {
        val langLabel = when (language?.lowercase(Locale.ROOT)) {
            "chs", "zh", "zh-cn", "chi", "cn", "sc" -> "简体中文"
            "cht", "zh-tw", "zh-hk", "tc" -> "繁体中文"
            "en", "eng" -> "English"
            "ja", "jp", "jpn" -> "日本語"
            "ko", "kor" -> "한국어"
            null -> null
            else -> language
        }
        return if (langLabel == null) "外挂 · $fileName" else "外挂 · $langLabel ($fileName)"
    }

    /** [hint] 是否像中文语言标记。 */
    fun isChineseHint(hint: String?): Boolean {
        val h = hint?.lowercase(Locale.ROOT) ?: return false
        return h.contains("zh") || h.contains("chi") || h == "chs" || h == "cht" || h == "cn" || h == "sc" || h == "tc"
    }

    internal fun languageFromName(name: String): String? =
        langTag.find(name)?.groupValues?.getOrNull(1)?.lowercase(Locale.ROOT)

    private fun langRank(lang: String?): Int = when (lang) {
        "chs", "zh", "zh-cn", "chi", "cn", "sc" -> 0
        "cht", "zh-tw", "zh-hk", "tc" -> 1
        "en", "eng" -> 2
        null -> 50
        else -> 10
    }

    internal fun basename(path: String): String =
        path.trimEnd('/', '\\').substringAfterLast('/').substringAfterLast('\\')

    /** 含前导点的小写扩展名（对应 Dart `p.extension`）。 */
    internal fun dottedExtension(pathOrName: String): String {
        val name = basename(pathOrName)
        val dot = name.lastIndexOf('.')
        if (dot <= 0) return ""
        return name.substring(dot).lowercase(Locale.ROOT)
    }

    /** 去掉最后一个扩展名的文件名（对应 Dart `p.basenameWithoutExtension`）。 */
    internal fun stem(pathOrName: String): String {
        val name = basename(pathOrName)
        val dot = name.lastIndexOf('.')
        return if (dot <= 0) name else name.substring(0, dot)
    }

    /** 父目录（POSIX 语义，对应 Dart `p.posix.dirname`）。 */
    fun posixDirname(path: String): String {
        val trimmed = if (path.length > 1) path.trimEnd('/') else path
        val index = trimmed.lastIndexOf('/')
        return when {
            index < 0 -> "."
            index == 0 -> "/"
            else -> trimmed.substring(0, index)
        }
    }
}

// ───────────────────────────── 字幕编码归一化 ─────────────────────────────

/**
 * 把常见中文字幕编码（GBK / GB18030 / UTF-16）转成 UTF-8 再交给 libVLC。
 *
 * libVLC 被固定为 `subsdec-encoding=UTF-8`；直接喂 GBK 文件会渲染成乱码方块。合法的 UTF-8 内容保持不变。
 */
object SubtitleTextNormalizer {
    private val gb18030: Charset = Charset.forName("GB18030")
    private val cjk = Regex("[\\u4e00-\\u9fff]")
    private val highLatin = Regex("[\\u00a0-\\u00ff\\u0400-\\u04ff]")
    private val asciiLetters = Regex("[A-Za-z]")

    fun toUtf8(input: ByteArray): ByteArray {
        if (input.isEmpty()) return ByteArray(0)
        return decode(input).toByteArray(Charsets.UTF_8)
    }

    /** 解码成字符串（供字幕索引等直接使用文本的场景）。 */
    fun decode(bytes: ByteArray): String {
        if (bytes.isEmpty()) return ""
        if (startsWith(bytes, 0xEF, 0xBB, 0xBF)) {
            strictDecode(bytes, 3, bytes.size - 3, Charsets.UTF_8)?.let { return it }
        }
        if (startsWith(bytes, 0xFF, 0xFE)) return decodeUtf16(bytes, 2, ByteOrder.LITTLE_ENDIAN)
        if (startsWith(bytes, 0xFE, 0xFF)) return decodeUtf16(bytes, 2, ByteOrder.BIG_ENDIAN)

        // 优先严格 UTF-8。中文 sidecar 常见 GBK / GB18030，严格解码会失败，再落到中文多字节编码。
        strictDecode(bytes, 0, bytes.size, Charsets.UTF_8)?.let { asUtf8 ->
            if (!looksLikeMojibake(asUtf8)) return asUtf8
        }
        strictDecode(bytes, 0, bytes.size, gb18030)?.let { asGbk ->
            if (asGbk.isNotEmpty()) return asGbk
        }
        return String(bytes, gb18030)
    }

    private fun strictDecode(bytes: ByteArray, offset: Int, length: Int, charset: Charset): String? = try {
        charset.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes, offset, length))
            .toString()
    } catch (_: CharacterCodingException) {
        null
    }

    /** 「能按 UTF-8 解出来但其实是别的编码」的启发式判断。 */
    private fun looksLikeMojibake(text: String): Boolean {
        if (text.isEmpty()) return false
        if (text.contains('\uFFFD')) return true
        if (cjk.containsMatchIn(text)) return false
        val high = highLatin.findAll(text).count()
        val letters = asciiLetters.findAll(text).count()
        return high >= 8 && high > letters
    }

    private fun decodeUtf16(bytes: ByteArray, offset: Int, order: ByteOrder): String {
        val usable = (bytes.size - offset) and 1.inv()
        val buffer = ByteBuffer.wrap(bytes, offset, usable).order(order).asCharBuffer()
        return buffer.toString()
    }

    private fun startsWith(bytes: ByteArray, vararg prefix: Int): Boolean {
        if (bytes.size < prefix.size) return false
        for (i in prefix.indices) {
            if ((bytes[i].toInt() and 0xFF) != prefix[i]) return false
        }
        return true
    }
}

/**
 * 把本地外挂字幕转成 UTF-8 临时文件再交给播放内核（同一源文件只转码一次）。
 *
 * libVLC 的 `sub-autodetect-file` 自动加载会绕过这一步把 GBK 原文件直接读进来，
 * 所以播放内核必须同时关掉自动加载（`--no-sub-autodetect-file`）。
 */
class SubtitleFileNormalizer(private val directory: File) {
    private val lock = Any()
    private val cache = HashMap<String, File>()

    /** 返回 [source] 的 UTF-8 副本。 */
    fun normalizedCopy(source: File): File {
        val key = source.absoluteFile.normalize().path
        synchronized(lock) {
            cache[key]?.takeIf { it.isFile }?.let { return it }
        }
        val normalized = SubtitleTextNormalizer.toUtf8(source.readBytes())
        directory.mkdirs()
        val name = source.name.ifEmpty { "subtitle.srt" }
        val target = File(directory, "${stableHash(key)}-$name")
        val staging = File(directory, "${target.name}.tmp")
        staging.writeBytes(normalized)
        if (!staging.renameTo(target)) {
            target.writeBytes(normalized)
            staging.delete()
        }
        synchronized(lock) { cache[key] = target }
        return target
    }

    /** 删除本次会话生成的全部临时字幕。 */
    fun cleanup() {
        val files = synchronized(lock) {
            val all = cache.values.toList()
            cache.clear()
            all
        }
        files.forEach { runCatching { it.delete() } }
    }

    private fun stableHash(text: String): String {
        // FNV-1a 64 位：只为生成稳定且不冲突的临时文件名。
        var hash = -0x340d631b7bdddcdbL
        for (byte in text.toByteArray(Charsets.UTF_8)) {
            hash = hash xor (byte.toLong() and 0xFF)
            hash *= 0x100000001b3L
        }
        return java.lang.Long.toUnsignedString(hash, 16)
    }
}

// ───────────────────────────── 字幕自动选择 ─────────────────────────────

/** 新打开一个媒体时自动选中的字幕（内嵌轨或外挂文件）。 */
sealed class PreferredSubtitleSelection {
    data class Embedded(val track: MediaTrackInfo) : PreferredSubtitleSelection()
    data class External(val source: PlaybackSubtitleSource) : PreferredSubtitleSelection()

    /** 用于避免对同一条字幕重复应用。 */
    val key: String
        get() = when (this) {
            is Embedded -> "embedded:${track.id}"
            is External -> "external:${source.uri}"
        }
}

object SubtitlePreference {
    private val separators = Regex("[\\s_.\\-]+")
    private val simplifiedHints = listOf("chs", "zhcn", "zhhans", "hans", "sc", "simplified", "简体", "简中")
    private val chineseHints = listOf(
        "cht", "zhtw", "zhhant", "hant", "tc", "traditional", "繁体", "繁中", "中文", "chinese", "chi", "zho", "zh"
    )

    /**
     * 综合语言与标题给内嵌 / 外挂字幕打分并选出最优项：
     * 简体中文 > 其他中文 > 任意外挂；没有中文内嵌轨时不去替换播放器默认选择。
     */
    fun choose(
        embedded: List<MediaTrackInfo>,
        external: List<PlaybackSubtitleSource>
    ): PreferredSubtitleSelection? {
        var best: PreferredSubtitleSelection? = null
        var bestScore = 0
        fun consider(selection: PreferredSubtitleSelection, score: Int) {
            // 严格大于：同分时保留先出现的候选（外挂优先于内嵌，且各自保持原有顺序）。
            if (score > 0 && score > bestScore) {
                best = selection
                bestScore = score
            }
        }
        for (file in external) {
            consider(PreferredSubtitleSelection.External(file), score(file.language, file.title, external = true))
        }
        for (track in embedded) {
            if (track.isExternal || track.id == "-1" || track.id == "no" || track.id == "auto") continue
            consider(
                PreferredSubtitleSelection.Embedded(track),
                score(track.language.takeUnless { it == "und" }, track.title, external = false)
            )
        }
        return best
    }

    internal fun score(language: String?, title: String?, external: Boolean): Int {
        val metadata = "${language.orEmpty()} ${title.orEmpty()}".lowercase(Locale.ROOT)
        val compact = metadata.replace(separators, "")
        if (simplifiedHints.any(compact::contains)) return if (external) 420 else 400
        if (chineseHints.any(compact::contains)) return if (external) 320 else 300
        // 没有中文可选时仍然加载同目录外挂字幕，但不要用任意语言的内嵌轨替换播放器默认值。
        return if (external) 100 else 0
    }
}

// ───────────────────────────── 播放地址 ─────────────────────────────

object PlaybackUriClassifier {
    private val schemePattern = Regex("^[A-Za-z][A-Za-z0-9+.\\-]*://")

    fun hasScheme(uri: String): Boolean = schemePattern.containsMatchIn(uri) || uri.startsWith("content:")

    /** 是否为网络地址（决定是否显示传输速率等）。 */
    fun isNetworkUri(uri: String): Boolean {
        val lower = uri.lowercase(Locale.ROOT)
        return lower.startsWith("http://") || lower.startsWith("https://") || lower.startsWith("smb://") ||
            lower.startsWith("webdav://") || lower.startsWith("webdavs://")
    }

    /** 本地媒体返回文件系统路径；网络地址与 `content://` 返回 `null`。 */
    fun localFilePath(uri: String): String? {
        val trimmed = uri.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.lowercase(Locale.ROOT).startsWith("file:")) {
            val rest = trimmed.substring("file:".length)
            val pathPart = when {
                rest.startsWith("///") -> rest.substring(2)
                rest.startsWith("//") -> rest.substring(2).let { it.substring(it.indexOf('/').coerceAtLeast(0)) }
                else -> rest
            }
            val decoded = PlaybackUrlBuilder.percentDecode(pathPart.substringBefore('?').substringBefore('#'))
            // Windows 盘符 URI（file:///C:/...）剥掉前导斜杠，还原为 C:/...。
            return if (decoded.length >= 3 && decoded[0] == '/' && decoded[1].isLetter() && decoded[2] == ':') {
                decoded.substring(1)
            } else {
                decoded
            }
        }
        if (trimmed.startsWith("/")) return trimmed
        if (trimmed.length >= 3 && trimmed[0].isLetter() && trimmed[1] == ':' && (trimmed[2] == '\\' || trimmed[2] == '/')) {
            return trimmed
        }
        if (hasScheme(trimmed)) return null
        return trimmed
    }
}

object PlaybackUrlBuilder {
    private const val HEX = "0123456789ABCDEF"

    /**
     * 把 `Authorization: Basic …` 头改写进 URL 的 userinfo（`https://user:pass@host/…`）。
     *
     * libVLC 的 HTTP 模块没有通用的自定义请求头选项，但会读取 URL 自带的凭据做 Basic 鉴权。
     * （Flutter 版把凭据塞进 `:http-user-pwd=` 这个并不存在的选项里，带鉴权的 WebDAV 实际播不了。）
     */
    fun embeddingBasicCredentials(url: String, headers: Map<String, String>): String {
        val credentials = basicCredentials(headers) ?: return url
        val schemeEnd = url.indexOf("://")
        if (schemeEnd <= 0) return url
        val scheme = url.substring(0, schemeEnd).lowercase(Locale.ROOT)
        if (scheme != "http" && scheme != "https") return url
        val rest = url.substring(schemeEnd + 3)
        val authorityEnd = rest.indexOfFirst { it == '/' || it == '?' || it == '#' }.let { if (it < 0) rest.length else it }
        val authority = rest.substring(0, authorityEnd)
        val hostPart = authority.substringAfterLast('@')
        val (user, password) = credentials
        if (user.isEmpty()) return url
        // 只保留 unreserved 字符，其余全部编码，避免 `@` `:` `/` 破坏 URL 结构。
        val userinfo = "${percentEncode(user)}:${percentEncode(password)}"
        return url.substring(0, schemeEnd + 3) + userinfo + "@" + hostPart + rest.substring(authorityEnd)
    }

    /** 从请求头里取出 Basic 凭据（用户名, 密码）。 */
    fun basicCredentials(headers: Map<String, String>): Pair<String, String>? {
        val authorization = headers.entries.firstOrNull { it.key.equals("authorization", ignoreCase = true) }?.value
            ?: return null
        if (!authorization.startsWith("basic ", ignoreCase = true)) return null
        val decoded = runCatching {
            String(Base64.getDecoder().decode(authorization.substring(6).trim()), Charsets.UTF_8)
        }.getOrNull() ?: return null
        val colon = decoded.indexOf(':')
        if (colon < 0) return null
        return decoded.substring(0, colon) to decoded.substring(colon + 1)
    }

    /** 本地绝对路径 → `file:///…`（逐段百分号编码，保留 Windows 盘符冒号，中文 / 空格 / `#` / `?` 都安全）。 */
    fun fileUri(path: String): String {
        val normalized = path.replace('\\', '/')
        val segments = normalized.split('/')
        val encoded = segments.mapIndexed { idx, seg ->
            if (idx == 0 && seg.length == 2 && seg[0].isLetter() && seg[1] == ':') {
                seg
            } else {
                percentEncode(seg)
            }
        }.joinToString("/")
        return if (encoded.startsWith("/")) "file://$encoded" else "file:///$encoded"
    }

    fun percentEncode(raw: String): String {
        val out = StringBuilder(raw.length * 3)
        for (byte in raw.toByteArray(Charsets.UTF_8)) {
            val c = byte.toInt() and 0xFF
            val ch = c.toChar()
            if (ch in 'a'..'z' || ch in 'A'..'Z' || ch in '0'..'9' || ch == '-' || ch == '.' || ch == '_' || ch == '~') {
                out.append(ch)
            } else {
                out.append('%').append(HEX[c shr 4]).append(HEX[c and 0x0F])
            }
        }
        return out.toString()
    }

    /** 解码 `%XX`（`+` 保持原样）；非法转义原样保留。 */
    fun percentDecode(text: String): String {
        if (!text.contains('%')) return text
        val out = java.io.ByteArrayOutputStream(text.length)
        val bytes = text.toByteArray(Charsets.UTF_8)
        var i = 0
        while (i < bytes.size) {
            val b = bytes[i].toInt()
            if (b == '%'.code && i + 2 < bytes.size) {
                val hi = Character.digit(bytes[i + 1].toInt().toChar(), 16)
                val lo = Character.digit(bytes[i + 2].toInt().toChar(), 16)
                if (hi >= 0 && lo >= 0) {
                    out.write((hi shl 4) or lo)
                    i += 3
                    continue
                }
            }
            out.write(b)
            i += 1
        }
        return String(out.toByteArray(), Charsets.UTF_8)
    }
}

// ───────────────────────────── 文案格式化 ─────────────────────────────

object PlayerFormatting {
    val speedPresets: List<Double> = listOf(0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0)
    const val MIN_RATE = 0.25
    const val MAX_RATE = 4.0
    const val RATE_STEP = 0.1

    private val releaseNoise = Regex("(rovers|amzn|ntb|web-?dl|bluray|x264|x265|1080p|720p)", RegexOption.IGNORE_CASE)

    /** 把倍速限制到 0.25–4.0 并保留两位小数。 */
    fun clampRate(rate: Double): Double {
        val clamped = min(MAX_RATE, max(MIN_RATE, rate))
        return Math.round(clamped * 100.0) / 100.0
    }

    /** `1x` / `1.25x` / `0.50x`（对齐 Flutter `_formatRate`：整数不带小数，其余固定两位）。 */
    fun formatRate(rate: Double): String =
        if (rate == Math.rint(rate)) "${rate.toInt()}x" else String.format(Locale.ROOT, "%.2fx", rate)

    /** `mm:ss`，超过一小时为 `h:mm:ss`。 */
    fun formatDuration(milliseconds: Long): String =
        PlaybackProgress.formatClock(max(0L, milliseconds).coerceAtMost(Int.MAX_VALUE.toLong()).toInt())

    /** 伴看面板里的 `hh:mm:ss`（始终带小时）。 */
    fun formatLongClock(milliseconds: Long): String {
        val total = max(0L, milliseconds / 1000)
        return String.format(Locale.ROOT, "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    /** 顶栏 / 加载浮层的传输速率文案。`bps <= 0` 且 [showZero] 为假时返回空串。 */
    fun formatTransferRate(bytesPerSecond: Double, showZero: Boolean): String {
        val bps = bytesPerSecond
        return when {
            bps >= 1024 * 1024 -> String.format(Locale.ROOT, "%.1f MB/s", bps / (1024 * 1024))
            bps >= 1024 -> String.format(Locale.ROOT, "%.0f KB/s", bps / 1024)
            // 不足 1KB 也用 KB 作单位，避免单位来回跳。
            bps > 0 -> String.format(Locale.ROOT, "%.1f KB/s", bps / 1024)
            showZero -> "0 KB/s"
            else -> ""
        }
    }

    /** `S01E03 - 标题`（与 Flutter `Episode.displayLabel` 一致，用连字符而非间隔号）。 */
    fun episodeLabel(episode: Episode): String {
        val code = String.format(Locale.ROOT, "S%02dE%02d", episode.seasonNumber, episode.episodeNumber)
        return if (episode.title.isEmpty()) code else "$code - ${episode.title}"
    }

    /** 选集面板里的分集标题：优先 TMDB 中文名；文件名里带压制组噪声时回退为「第N集」。 */
    fun displayEpisodeTitle(episode: Episode, tmdbName: String?): String {
        if (!tmdbName.isNullOrEmpty()) return tmdbName
        val raw = episode.title.trim()
        if (raw.isEmpty()) return "第${episode.episodeNumber}集"
        if (releaseNoise.containsMatchIn(raw)) return "第${episode.episodeNumber}集"
        return raw
    }

    /** 音轨 / 字幕轨标签（对齐 Flutter `_audioTrackLabel` / `_subtitleTrackLabel`）。 */
    fun trackLabel(track: MediaTrackInfo, fallbackPrefix: String): String {
        if (track.id == "-1" || track.id == "no") return "关闭"
        if (track.id == "auto") return "自动"
        val parts = mutableListOf<String>()
        if (track.title.isNotEmpty()) parts += track.title
        if (track.language.isNotEmpty() && track.language != "und") parts += "(${track.language})"
        return if (parts.isEmpty()) "$fallbackPrefix ${track.id}" else parts.joinToString(" ")
    }
}

// ───────────────────────────── 传输速率估算 ─────────────────────────────

/**
 * 顶栏传输速率的估算器（对齐 Flutter `_sampleTransferRate`）。
 * 播放内核不暴露真实下载字节数，这里按「缓冲 / 播放时长增量 × 8 Mbps 名义码率」估算并做指数平滑。
 */
class TransferRateEstimator {
    var bytesPerSecond: Double = 0.0
        private set
    private var lastSampleAtMs: Long? = null
    private var lastBufferMs = 0L
    private var lastPositionMs = 0L

    fun reset() {
        bytesPerSecond = 0.0
        lastSampleAtMs = null
        lastBufferMs = 0L
        lastPositionMs = 0L
    }

    fun sample(
        nowMs: Long,
        bufferMs: Long,
        positionMs: Long,
        isPlaying: Boolean,
        isBuffering: Boolean,
        isOpening: Boolean
    ) {
        val previousAt = lastSampleAtMs
        val previousBuffer = lastBufferMs
        val previousPosition = lastPositionMs
        lastSampleAtMs = nowMs
        lastBufferMs = bufferMs
        lastPositionMs = positionMs
        if (previousAt == null) return
        val dtMs = (nowMs - previousAt).toDouble()
        if (dtMs <= 0) return

        // 优先用缓冲前沿的增长（打开 / seek 时的真实下载进度），平稳播放时退回播放时长增长。
        val deltaBuffer = bufferMs - previousBuffer
        val deltaPosition = positionMs - previousPosition
        val advanceMs = when {
            deltaBuffer > 0 -> deltaBuffer
            isPlaying && !isBuffering && deltaPosition > 0 -> deltaPosition
            else -> 0L
        }
        if (advanceMs <= 0) {
            // 加载中短暂保留上一次采样，卡顿超过 1.5s 才归零，避免在两个数据包之间闪成 0。
            if ((isBuffering || isOpening) && dtMs > 1500 && bytesPerSecond != 0.0) bytesPerSecond = 0.0
            return
        }
        val assumedBitsPerSecond = 8.0 * 1000 * 1000
        val bytes = (advanceMs / 1000.0) * (assumedBitsPerSecond / 8.0)
        val bps = bytes / (dtMs / 1000.0)
        val smoothed = if (bytesPerSecond <= 0) bps else bytesPerSecond * 0.55 + bps * 0.45
        bytesPerSecond = min(max(0.0, smoothed), 200.0 * 1024 * 1024)
    }
}

// ───────────────────────────── 选集面板分页 ─────────────────────────────

/** 选集面板的季 / 页计算（按 **集号** 每 10 集一页，而不是按列表下标）。 */
class PlayerEpisodePanelLayout(episodes: List<Episode>, requestedSeason: Int, requestedPage: Int) {
    val seasonNumbers: List<Int>
    val panelSeason: Int
    val seasonEpisodes: List<Episode>
    val maxEpisodeNumber: Int
    val pageCount: Int
    val page: Int
    val pageEpisodes: List<Episode>

    init {
        val bySeason = LinkedHashMap<Int, MutableList<Episode>>()
        for (episode in episodes) bySeason.getOrPut(episode.seasonNumber) { mutableListOf() } += episode
        seasonNumbers = bySeason.keys.sorted()
        panelSeason = if (requestedSeason in bySeason) requestedSeason else (seasonNumbers.firstOrNull() ?: requestedSeason)
        seasonEpisodes = bySeason[panelSeason].orEmpty().sortedBy { it.episodeNumber }
        maxEpisodeNumber = seasonEpisodes.maxOfOrNull { it.episodeNumber } ?: 0
        pageCount = if (maxEpisodeNumber <= 0) 1 else ((maxEpisodeNumber + 9) / 10).coerceIn(1, 99)
        page = requestedPage.coerceIn(0, pageCount - 1)
        val start = page * 10 + 1
        val end = (page + 1) * 10
        pageEpisodes = seasonEpisodes.filter { it.episodeNumber in start..end }
    }

    /** 第 [index] 页的标签，例如 `1-10`、`21-24`。 */
    fun pageLabel(index: Int): String {
        val start = index * 10 + 1
        val end = min((index + 1) * 10, maxEpisodeNumber)
        return "$start-$end"
    }

    companion object {
        /** 某一集所在的页下标。 */
        fun pageIndex(episodeNumber: Int): Int = if (episodeNumber > 0) min(99, (episodeNumber - 1) / 10) else 0
    }
}

// ───────────────────────────── 上一集 / 下一集 / 自动连播 ─────────────────────────────

/** 播放列表里的相邻集与自动连播判定（对应 Flutter `_hasNextEpisode` / `_completedSub`）。 */
object PlayerPlaylistLogic {
    const val AUTO_NEXT_DELAY_SECONDS = 5

    fun hasNext(episodeIndex: Int, episodeCount: Int): Boolean = episodeIndex >= 0 && episodeIndex < episodeCount - 1

    fun hasPrevious(episodeIndex: Int): Boolean = episodeIndex > 0

    /** 播完之后该做什么。 */
    enum class CompletionAction { START_AUTO_NEXT_COUNTDOWN, SHOW_FINISHED_TOAST }

    fun onCompleted(episodeIndex: Int, episodeCount: Int): CompletionAction =
        if (hasNext(episodeIndex, episodeCount)) CompletionAction.START_AUTO_NEXT_COUNTDOWN
        else CompletionAction.SHOW_FINISHED_TOAST

    /**
     * 倒计时走一秒。返回新的剩余秒数；返回 0 表示倒计时结束、应当立即播放下一集。
     * （Flutter：剩余 ≤ 1 时触发播放，否则减一。）
     */
    fun tickCountdown(remainingSeconds: Int): Int = if (remainingSeconds <= 1) 0 else remainingSeconds - 1

    /** 快进 / 快退后的目标位置（夹在 0 与已知时长之间）。 */
    fun skipTarget(positionMs: Long, deltaMs: Long, durationMs: Long): Long {
        val target = positionMs + deltaMs
        return when {
            target < 0 -> 0L
            durationMs > 0 && target > durationMs -> durationMs
            else -> target
        }
    }

    /** 水平拖动 seek：划过整屏宽约对应 90 秒。 */
    fun dragSeekTarget(originMs: Long, accumulatedDx: Float, screenWidth: Float, durationMs: Long): Long {
        val width = screenWidth.coerceIn(320f, 1200f)
        val deltaSeconds = (accumulatedDx / width * 90f).roundToInt()
        return (originMs + deltaSeconds * 1000L).coerceIn(0L, max(0L, durationMs))
    }
}

// ───────────────────────────── 智能跳过片头片尾 ─────────────────────────────

/** 片头 / 片尾跳过区间。 */
data class PlayerSmartSkipMarker(
    val kind: String,
    val startMs: Int,
    val endMs: Int,
    val label: String
) {
    companion object {
        /** 从结构片段推导可跳过区间（对齐 Flutter `SmartSkipService`，并兼容原生索引写入的 `kind`）。 */
        fun markers(segments: List<ContentSegment>): List<PlayerSmartSkipMarker> = segments.mapNotNull { segment ->
            val title = segment.title.lowercase(Locale.ROOT)
            val kind = segment.kind.lowercase(Locale.ROOT)
            when {
                kind == "intro" || kind == "recap" || kind == "opening" ||
                    title.contains("intro") || title.contains("opening") || title.contains("recap") ->
                    PlayerSmartSkipMarker("intro", segment.startMs, segment.endMs, "跳过片头")
                kind == "credits" || kind == "outro" ||
                    title.contains("end credits") || title.contains("closing") ->
                    PlayerSmartSkipMarker("outro", segment.startMs, segment.endMs, "跳过片尾")
                else -> null
            }
        }

        /** 当前位置命中的跳过区间（区间末尾留 1.5s，避免按钮一闪而过）。 */
        fun active(markers: List<PlayerSmartSkipMarker>, positionMs: Long): PlayerSmartSkipMarker? =
            markers.firstOrNull { positionMs >= it.startMs && positionMs < it.endMs - 1500 }
    }
}

// ───────────────────────────── 起播分集选择 ─────────────────────────────

object PlayerEpisodeSelection {
    data class Pick(val episode: Episode, val resumeMs: Int?)

    /** 在剧集条目上直接「播放」时该打开哪一集：有进度则取最近观看的一集，否则取排序后的第一集。 */
    fun episodeToOpen(episodes: List<Episode>, progressByMediaId: Map<String, PlaybackProgress>): Pick? {
        var target = episodes.firstOrNull() ?: return null
        var resume: Int? = null
        var latest: Long? = null
        for (episode in episodes) {
            val progress = progressByMediaId[episode.id] ?: continue
            if (latest == null || progress.updatedAtEpochMs > latest) {
                latest = progress.updatedAtEpochMs
                target = episode
                resume = if (progress.hasResumePoint) progress.positionMs else null
            }
        }
        return Pick(target, resume)
    }
}

/** 进度是否已经偏离上次落盘位置足够远（Flutter `_persistInterval` = 5 秒）。 */
fun playerShouldPersistProgress(positionMs: Long, lastPersistedMs: Long, intervalMs: Long = 5_000L): Boolean =
    abs(positionMs - lastPersistedMs) >= intervalMs
