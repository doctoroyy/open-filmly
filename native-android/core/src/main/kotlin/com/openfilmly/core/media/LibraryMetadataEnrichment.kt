package com.openfilmly.core.media

import com.openfilmly.core.database.libraryString
import com.openfilmly.core.llm.LlmClient
import com.openfilmly.core.llm.LlmMessage
import com.openfilmly.core.llm.LlmRequest
import com.openfilmly.core.llm.LlmRole
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import java.net.SocketTimeoutException

// ─────────────────────────────────────────────────────────────────────────────
// 带失败记忆与分批回调的 TMDB 元数据补全（对应 Swift `LibraryMetadataEnrichment.swift`）。
// ─────────────────────────────────────────────────────────────────────────────

/** 一轮元数据补全的进度（每处理完一批回调一次，结束时再回调一次）。 */
data class MetadataEnrichProgress(
    /** 已经处理（真正请求过 TMDB）的条目数。 */
    val processed: Int,
    /** 这一轮收到的条目总数（含会被退避跳过的）。 */
    val total: Int,
    val updated: Int,
    val failed: Int,
    val skipped: Int,
)

/** 带失败记忆与分批回调的补全选项。 */
data class MetadataEnrichOptions(
    /** 「匹配失败」记忆；为 `null` 时既不跳过也不记录。 */
    val memory: MetadataMatchMemory? = null,
    val retryPolicy: MetadataMatchRetryPolicy = MetadataMatchRetryPolicy.RESPECT_BACKOFF,
    /** 与库内整理共用的写锁：只在落库时短暂持有，联网期间不占用。 */
    val mutationLock: LibraryMutationLock? = null,
    /** 每处理多少个条目回调一次 `onBatch`。 */
    val batchSize: Int = 10,
    val onBatch: (suspend (MetadataEnrichProgress) -> Unit)? = null,
    /** 相邻两个条目之间的间隔，避开 TMDB 频控与套接字抖动。 */
    val throttleMs: Long = 80L,
    /** 连续这么多个条目都因为网络 / 服务端错误失败，就认为当前连不上 TMDB，提前结束这一轮。 */
    val maxConsecutiveTransientFailures: Int = 5,
    /** 抓取海报后预热磁盘缓存的回调（测试里传 null 避免下载图片）。 */
    val posterPrefetcher: (suspend (String) -> Unit)? = null,
)

private val enrichmentJson = Json { ignoreUnknownKeys = true; isLenient = true }

/** 条目 + 当前 TMDB 配置的指纹（见 [MetadataMatchMemory.fingerprint]）。 */
fun LibraryMetadataSyncService.matchFingerprint(media: Media, apiKey: String): String {
    val service = tmdbService
    return MetadataMatchMemory.fingerprint(
        media = media,
        apiKey = apiKey,
        apiBaseUrl = service?.baseUrl ?: TmdbMetadataService.DEFAULT_API_BASE_URL,
        imageBaseUrl = service?.imageRootUrl ?: TmdbMetadataService.DEFAULT_IMAGE_BASE_URL,
    )
}

/** 从 [mediaIds] 里挑出现在该去匹配的条目；还在退避期内的计入 `second` (`skipped`)。不联网。 */
suspend fun LibraryMetadataSyncService.mediaIdsDueForMatching(
    mediaIds: List<String>,
    apiKey: String,
    memory: MetadataMatchMemory?,
    retryPolicy: MetadataMatchRetryPolicy,
): Pair<List<String>, Int> {
    if (memory == null || retryPolicy != MetadataMatchRetryPolicy.RESPECT_BACKOFF) {
        return mediaIds to 0
    }
    val remembered = memory.loadAll()
    if (remembered.isEmpty()) return mediaIds to 0
    val byId = mediaRepository.fetchAllRaw().associateBy { it.id }
    val due = ArrayList<String>(mediaIds.size)
    var skipped = 0
    for (id in mediaIds) {
        val media = byId[id]
        if (media == null) {
            due += id
            continue
        }
        if (memory.isDue(remembered[id], fingerprint = matchFingerprint(media, apiKey))) {
            due += id
        } else {
            skipped += 1
        }
    }
    return due to skipped
}

/**
 * 为指定条目逐个补全 TMDB 元数据（对齐 Flutter `enrichByIds`，另加失败记忆、分批回调与提前终止）。
 *
 * - 「搜不到」会记进 [options.memory]，自动刷新时按退避间隔重试；网络错误、限流、Key 无效不记。
 * - 抛出的只有取消（[CancellationException]）和数据库错误；TMDB 侧的问题都反映在返回值里。
 */
suspend fun LibraryMetadataSyncService.enrich(
    mediaIds: List<String>,
    apiKey: String,
    llmClient: LlmClient? = null,
    aiEntitled: Boolean = true,
    options: MetadataEnrichOptions = MetadataEnrichOptions(),
): LibraryMetadataSyncResult {
    val ids = mediaIds.distinct()
    val memory = options.memory
    val remembered: Map<String, MetadataMatchAttempt> = if (memory != null) {
        // 记忆只是优化：读写失败时退化成「没有记忆」，不影响补全本身。
        runCatching {
            memory.pruneOrphans()
            memory.loadAll()
        }.getOrDefault(emptyMap())
    } else {
        emptyMap()
    }

    var updated = 0
    var failed = 0
    var skipped = 0
    var processed = 0
    var reportedProcessed = 0
    var consecutiveTransient = 0
    var abortReason: String? = null
    var didRequest = false

    fun progress() = MetadataEnrichProgress(
        processed = processed,
        total = ids.count(),
        updated = updated,
        failed = failed,
        skipped = skipped,
    )

    val batchThreshold = maxOf(1, options.batchSize)
    val maxTransient = maxOf(1, options.maxConsecutiveTransientFailures)

    itemLoop@ for ((index, id) in ids.withIndex()) {
        currentCoroutineContext().ensureActive()
        val media = mediaRepository.findById(id)
        if (media == null) {
            failed += 1
            continue
        }

        val fingerprint = matchFingerprint(media, apiKey)
        if (memory != null &&
            options.retryPolicy == MetadataMatchRetryPolicy.RESPECT_BACKOFF &&
            !memory.isDue(remembered[id], fingerprint = fingerprint)
        ) {
            skipped += 1
            continue
        }

        if (didRequest && options.throttleMs > 0L) {
            delay(options.throttleMs)
            currentCoroutineContext().ensureActive()
        }
        didRequest = true

        // 第一步：已解锁且配置了模型时，先让 AI 识别更准确的搜索片名。
        var aiTitle: String? = null
        var aiYear: String? = null
        if (aiEntitled && llmClient != null) {
            val recognition = recognizeNameWithClient(
                filename = media.title,
                filePath = media.fullPath ?: media.path,
                llmClient = llmClient,
            )
            if (recognition != null && recognition.confidence > 0.6) {
                aiTitle = recognition.cleanTitle
                aiYear = recognition.year
            }
        }

        // 第二步：搜索 TMDB（有 AI 片名就先用它，搜不到再回退到原始标题）。
        val outcome = matchOutcome(
            media = media,
            apiKey = apiKey,
            searchTitle = aiTitle,
            searchYear = aiYear,
        )
        // 取消会让进行中的请求以网络错误结束，不能把它当成任何一种匹配结果。
        currentCoroutineContext().ensureActive()

        when (outcome) {
            is MatchOutcome.Matched -> {
                consecutiveTransient = 0
                val written = withOptionalLock(options.mutationLock) {
                    applyMatchPayload(outcome.payload, toMediaId = id)
                }
                if (written == null) {
                    // 联网期间这一行被整理步骤删掉 / 合并掉了。
                    failed += 1
                } else {
                    updated += 1
                    if (memory != null) {
                        if (written.posterPath.isNullOrEmpty()) {
                            // 匹配上了但 TMDB 没有海报：条目仍然「缺海报」，同样按退避重试，免得每次启动都重抓。
                            runCatching {
                                memory.recordFailure(
                                    mediaId = id,
                                    fingerprint = matchFingerprint(written, apiKey),
                                )
                            }
                        } else if (remembered[id] != null) {
                            runCatching { memory.clear(id) }
                        }
                    }
                    val posterUrl = outcome.payload.posterPath
                    if (!posterUrl.isNullOrEmpty()) {
                        runCatching { options.posterPrefetcher?.invoke(posterUrl) }
                    }
                }
            }

            MatchOutcome.NoMatch -> {
                consecutiveTransient = 0
                failed += 1
                if (memory != null) {
                    runCatching { memory.recordFailure(mediaId = id, fingerprint = fingerprint) }
                }
            }

            is MatchOutcome.Transient -> {
                // 单次 TMDB / 网络抖动不中断整轮，也不记成「匹配失败」。
                failed += 1
                consecutiveTransient += 1
                if (consecutiveTransient >= maxTransient) {
                    abortReason = outcome.message
                    failed += ids.size - index - 1
                    processed += 1
                    break@itemLoop
                }
            }

            is MatchOutcome.InvalidKey -> {
                abortReason = outcome.message
                failed += ids.size - index
                processed += 1
                break@itemLoop
            }
        }

        processed += 1
        val onBatch = options.onBatch
        if (onBatch != null && processed - reportedProcessed >= batchThreshold) {
            reportedProcessed = processed
            onBatch(progress())
        }
    }

    // 元数据就绪后，把扫描期被拆散、但共享同一 TMDB id 的各季重新合并。
    currentCoroutineContext().ensureActive()
    withOptionalLock(options.mutationLock) {
        mediaRepository.consolidateAllTvShows(episodeRepository)
    }

    val onBatch = options.onBatch
    if (onBatch != null && (processed != reportedProcessed || processed == 0)) {
        onBatch(progress())
    }

    return LibraryMetadataSyncResult(
        total = ids.size,
        enriched = updated,
        failed = failed,
        skipped = skipped,
        abortReason = abortReason,
    )
}

// ── 内部 ──

private suspend inline fun <T> withOptionalLock(
    lock: LibraryMutationLock?,
    crossinline body: suspend () -> T,
): T = if (lock != null) lock.withLock { body() } else body()

private sealed interface MatchOutcome {
    data class Matched(val payload: TmdbMetadataPayload) : MatchOutcome
    data object NoMatch : MatchOutcome
    data class Transient(val message: String) : MatchOutcome
    data class InvalidKey(val message: String) : MatchOutcome
}

private data class NameRecognitionResult(
    val cleanTitle: String,
    val year: String?,
    val confidence: Double,
)

/**
 * 把 TMDB 详情写回条目。落库前重新读一次这一行：联网期间它可能已被整理步骤改写或删除。
 * 写回时保留条目原有的播放来源 `source`、路径、收藏标记与入库时间。
 */
private suspend fun LibraryMetadataSyncService.applyMatchPayload(
    payload: TmdbMetadataPayload,
    toMediaId: String,
): Media? {
    val current = mediaRepository.findById(toMediaId) ?: return null
    val next = Media.fromStored(
        id = current.id,
        title = payload.title.ifBlank { current.title },
        year = payload.year.ifEmpty { current.year },
        type = payload.type.rawValue,
        path = current.path,
        fullPath = current.fullPath,
        posterPath = payload.posterPath ?: current.posterPath,
        rating = payload.rating ?: current.rating,
        details = LibraryConsolidation.preservingSource(current.detailsJson, payload.detailsJson),
        fileHash = current.fileHash,
        dateAdded = current.dateAdded,
        lastUpdated = FilmlyDateCoding.libraryString(),
        isFavorite = current.isFavorite,
    )
    mediaRepository.upsert(next)
    return next
}

/**
 * 对齐 Flutter `TmdbMetadataService.fetchMetadata`：按类型与候选片名逐一搜索，取首个命中再拉详情；
 * 同时区分「确实搜不到」与「这次没问成」。
 */
private suspend fun LibraryMetadataSyncService.matchOutcome(
    media: Media,
    apiKey: String,
    searchTitle: String?,
    searchYear: String?,
): MatchOutcome {
    val service = tmdbService ?: return MatchOutcome.Transient("TMDB 服务未配置")
    val searchTypes = when (media.type) {
        MediaType.MOVIE -> listOf(MediaType.MOVIE)
        MediaType.TV -> listOf(MediaType.TV)
        MediaType.UNKNOWN -> listOf(MediaType.MOVIE, MediaType.TV)
    }

    val searchTitles = mutableListOf<String>()
    for (candidate in listOf(searchTitle, media.title)) {
        val normalized = candidate?.trim().orEmpty()
        if (normalized.isEmpty()) continue
        if (searchTitles.none { it.equals(normalized, ignoreCase = true) }) {
            searchTitles += normalized
        }
    }

    val year = (searchYear ?: media.year).trim()
    val cleanKey = apiKey.trim()

    // 0. 优先检索本地离线 SQLite 元数据库（0 费用、毫秒级、断网可用）。
    val catalog = offlineCatalog
    if (catalog != null) {
        for (type in searchTypes) {
            for (title in searchTitles) {
                val hit = runCatching {
                    catalog.searchBestMatch(
                        query = title,
                        type = type,
                        year = year.ifEmpty { null },
                        imageBaseUrl = service.imageRootUrl,
                    )
                }.getOrNull()
                if (hit != null) {
                    val detailsObj = JsonObject(
                        buildMap {
                            if (hit.tmdbId > 0) put("tmdbId", JsonPrimitive(hit.tmdbId))
                            put("overview", JsonPrimitive(hit.overview))
                            put("backdropPath", JsonPrimitive(hit.backdropPath.orEmpty()))
                            put("releaseDate", JsonPrimitive(hit.releaseDate ?: hit.year))
                            put("genres", JsonArray(hit.genres.map { JsonPrimitive(it) }))
                            put("metadataSource", JsonPrimitive("offline_catalog"))
                        }
                    )
                    return MatchOutcome.Matched(
                        TmdbMetadataPayload(
                            title = hit.title.ifBlank { media.title },
                            year = hit.year.ifBlank { media.year },
                            type = if (hit.type != MediaType.UNKNOWN) hit.type else media.type,
                            posterPath = hit.posterPath,
                            rating = hit.rating,
                            detailsJson = detailsObj.toString(),
                        )
                    )
                }
            }
        }
    }

    if (cleanKey.isEmpty()) {
        return MatchOutcome.NoMatch
    }

    var transientMessage: String? = null

    for (type in searchTypes) {
        val searchEndpoint = if (type == MediaType.TV) "/search/tv" else "/search/movie"
        val yearParamKey = if (type == MediaType.TV) "first_air_date_year" else "year"

        for (title in searchTitles) {
            val hasNonAscii = title.any { it.code > 127 }
            val languages = if (hasNonAscii) listOf("zh-CN") else listOf("en-US", "zh-CN")
            var hitId: Int? = null

            for (language in languages) {
                val queryParams = buildList {
                    add("api_key" to apiKey)
                    add("query" to title)
                    add("language" to language)
                    if (year.isNotEmpty()) add(yearParamKey to year)
                }
                val response = try {
                    service.detailGet(searchEndpoint, queryParams)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (timeout: SocketTimeoutException) {
                    transientMessage = timeout.message ?: "连接 TMDB 超时"
                    continue
                } catch (error: Exception) {
                    transientMessage = error.message ?: error.toString()
                    continue
                }

                when (response.statusCode) {
                    401, 403 -> return MatchOutcome.InvalidKey("TMDB API Key 无效（HTTP ${response.statusCode}）")
                    400, 422 -> continue
                    in 200..299 -> {
                        val root = runCatching {
                            enrichmentJson.parseToJsonElement(response.bodyText()) as? JsonObject
                        }.getOrNull()
                        val results = root?.get("results") as? JsonArray
                        val first = results?.firstOrNull() as? JsonObject
                        val id = (first?.get("id") as? JsonPrimitive)?.intOrNull
                        if (id != null) {
                            hitId = id
                            break
                        }
                    }
                    else -> {
                        transientMessage = "TMDB 搜索返回 HTTP ${response.statusCode}"
                    }
                }
            }

            val resolvedId = hitId ?: continue
            val detailEndpoint = if (type == MediaType.TV) "/tv/$resolvedId" else "/movie/$resolvedId"
            val detailResp = try {
                service.detailGet(detailEndpoint, listOf("api_key" to apiKey, "language" to "zh-CN"))
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (timeout: SocketTimeoutException) {
                transientMessage = timeout.message ?: "连接 TMDB 超时"
                continue
            } catch (error: Exception) {
                transientMessage = error.message ?: error.toString()
                continue
            }

            when (detailResp.statusCode) {
                401, 403 -> return MatchOutcome.InvalidKey("TMDB API Key 无效（HTTP ${detailResp.statusCode}）")
                400, 404, 422 -> continue
                in 200..299 -> {
                    val details = runCatching {
                        enrichmentJson.parseToJsonElement(detailResp.bodyText()) as? JsonObject
                    }.getOrNull()
                    if (details != null) {
                        return MatchOutcome.Matched(
                            TmdbDetailParsing.manualMatchPayload(
                                media = media,
                                tmdbId = resolvedId,
                                type = type,
                                details = details,
                                imageRootUrl = service.imageRootUrl,
                            )
                        )
                    }
                }
                else -> {
                    transientMessage = "TMDB 详情返回 HTTP ${detailResp.statusCode}"
                }
            }
        }
    }

    return if (transientMessage != null) MatchOutcome.Transient(transientMessage) else MatchOutcome.NoMatch
}

private suspend fun recognizeNameWithClient(
    filename: String,
    filePath: String?,
    llmClient: LlmClient,
): NameRecognitionResult? {
    val pathLine = filePath?.let { "文件路径：$it" }.orEmpty()
    val prompt = """
        你是一个专业的电影和电视剧识别专家。请分析以下信息并识别真实的媒体内容：

        原始文件名：$filename
        $pathLine

        任务：
        1. 识别文件名/路径中的真实电影或电视剧名称
        2. 判断是电影（movie）还是电视剧（tv）
        3. 提取发行年份（如果有）
        4. 提供用于 TMDB 搜索的最佳标题（优先英文原名）

        判断规则：
        - 包含 S01E01、Season、Episode、季、集 等格式通常是电视剧
        - 只有年份但无季集信息通常是电影
        - 如果能识别出这是某部知名影视作品，直接给出其官方标题

        请以JSON格式回复（不要包含markdown代码块标记）：
        {
          "cleanTitle": "用于TMDB搜索的标题（优先英文原名，如 Stranger Things）",
          "mediaType": "movie|tv|unknown",
          "year": "首播/上映年份（可选，字符串）",
          "confidence": 0.85
        }

        重要：
        - 移除技术信息：720p、1080p、4K、x264、x265、HEVC、DTS、AAC、BluRay、WEB-DL等
        - 移除发布组信息
        - "怪奇物语" = "Stranger Things"，优先返回英文原名以提高 TMDB 搜索准确度
        - 保持标题完整性，不要截断
    """.trimIndent()

    return try {
        val response = llmClient.complete(
            LlmRequest(
                messages = listOf(LlmMessage(LlmRole.USER, prompt)),
                temperature = 0.1,
                maxOutputTokens = 256,
                jsonMode = true,
            )
        )
        val rawText = response.text.trim()
        if (rawText.isEmpty()) return null
        val cleanText = rawText
            .replace(Regex("""```json\s*"""), "")
            .replace(Regex("""```\s*"""), "")
            .trim()
        val parsed = enrichmentJson.parseToJsonElement(cleanText) as? JsonObject ?: return null
        val cleanTitle = (parsed["cleanTitle"] as? JsonPrimitive)?.contentOrNull?.trim()
            ?.takeIf { it.isNotEmpty() } ?: filename
        val year = (parsed["year"] as? JsonPrimitive)?.contentOrNull?.trim()?.takeIf { it.isNotEmpty() }
        val confidence = (parsed["confidence"] as? JsonPrimitive)?.doubleOrNull ?: 0.5
        NameRecognitionResult(cleanTitle = cleanTitle, year = year, confidence = confidence)
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Throwable) {
        null
    }
}
