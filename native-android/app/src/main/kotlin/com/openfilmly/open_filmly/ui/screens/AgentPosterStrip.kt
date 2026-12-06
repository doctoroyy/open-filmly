package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.core.agent.AgentResultItemEvidence
import com.openfilmly.core.agent.evidenceLevel
import com.openfilmly.core.agent.isPlayable
import com.openfilmly.core.agent.posterPath
import com.openfilmly.core.agent.startMs
import com.openfilmly.core.cache.FilmlyImageCache
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.Media
import com.openfilmly.open_filmly.ui.design.FilmlyImageUrlResolver
import com.openfilmly.open_filmly.ui.design.FilmlyPosterImage
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTapScale
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import java.util.Locale

/**
 * 内联影片结果横条：当工具返回影片列表时，直接内嵌可横向滑动的紧凑海报卡，
 * 点击后跳转详情页或从对应时间点播放。移植自 Flutter `AgentPosterStrip`。
 */
@Composable
fun AgentPosterStrip(
    messageId: String,
    items: List<AgentResultItem>,
    expanded: Boolean,
    loadingKeys: Set<String>,
    errorMessages: Map<String, String>,
    imageCache: FilmlyImageCache?,
    tmdbImageBaseUrl: String,
    mediaLookup: (String) -> Media?,
    onTapItem: (AgentResultItem, Int) -> Unit,
    onToggleExpand: () -> Unit,
    modifier: Modifier = Modifier,
    collapseLimit: Int = 12,
    onPlayItem: ((AgentResultItem) -> Unit)? = null
) {
    if (items.isEmpty()) return
    val c = FilmlyTheme.colors
    val total = items.size
    val visibleCount = if (expanded || total <= collapseLimit) total else collapseLimit
    val hiddenCount = total - visibleCount

    Column(
        modifier = modifier
            .fillMaxWidth()
            .filmlyTag("agent_result_list_$messageId"),
        horizontalAlignment = Alignment.Start
    ) {
        LazyRow(
            modifier = Modifier
                .fillMaxWidth()
                .height(186.dp)
                .filmlyBouncingOverscroll(),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            contentPadding = PaddingValues(0.dp)
        ) {
            items(visibleCount, key = { index -> "${messageId}_$index" }) { index ->
                val item = items[index]
                val actionKey = "$messageId:$index"
                AgentPosterCard(
                    messageId = messageId,
                    index = index,
                    item = item,
                    loading = actionKey in loadingKeys,
                    error = errorMessages[actionKey],
                    imageCache = imageCache,
                    tmdbImageBaseUrl = tmdbImageBaseUrl,
                    mediaLookup = mediaLookup,
                    onTap = { onTapItem(item, index) },
                    onPlay = onPlayItem?.let { handler -> { handler(item) } }
                )
            }
        }

        if (total > collapseLimit) {
            Spacer(Modifier.height(6.dp))
            Text(
                text = if (expanded) "收起结果列表（共 $total 项）" else "展开其余 $hiddenCount 项（共 $total 项）",
                color = c.accent,
                style = filmlyTextStyle(12, FontWeight.SemiBold, letterSpacing = 0.0),
                maxLines = 1,
                softWrap = false,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier
                    .filmlyTag("agent_result_expand_$messageId")
                    .filmlyClickable(onClick = onToggleExpand)
                    .padding(horizontal = 4.dp, vertical = 4.dp)
            )
        }
    }
}

@Composable
private fun AgentPosterCard(
    messageId: String,
    index: Int,
    item: AgentResultItem,
    loading: Boolean,
    error: String?,
    imageCache: FilmlyImageCache?,
    tmdbImageBaseUrl: String,
    mediaLookup: (String) -> Media?,
    onTap: () -> Unit,
    onPlay: (() -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    val resolvedPosterPath = remember(item, mediaLookup) {
        item.posterPath ?: item.mediaId?.let { mediaLookup(it)?.posterPath }
    }
    val hasValidUrl = remember(resolvedPosterPath, tmdbImageBaseUrl) {
        FilmlyImageUrlResolver.resolve(resolvedPosterPath, tmdbImageBaseUrl) != null
    }
    val playable = item.isPlayable
    val startMs = item.startMs

    Column(
        modifier = Modifier
            .width(104.dp)
            .filmlyTag("agent_result_${messageId}_$index")
            .filmlyTapScale(onClick = if (loading) null else onTap)
    ) {
        val posterShape = RoundedCornerShape(10.dp)
        Box(
            modifier = Modifier
                .size(width = 104.dp, height = 136.dp)
                .clip(posterShape)
        ) {
            if (hasValidUrl) {
                FilmlyPosterImage(
                    title = item.title,
                    posterUrl = resolvedPosterPath,
                    imageCache = imageCache,
                    tmdbImageBaseUrl = tmdbImageBaseUrl,
                    cornerRadius = 0.dp,
                    compact = true,
                    modifier = Modifier.fillMaxSize()
                )
            } else {
                val trimmed = item.title.trim()
                val initial = if (trimmed.isEmpty()) "片" else trimmed.take(1)
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(c.surface2)
                        .padding(8.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = initial,
                        color = c.textMuted,
                        style = filmlyTextStyle(22, FontWeight.Bold, letterSpacing = 0.0)
                    )
                }
            }

            if (playable && onPlay != null && !loading) {
                Box(
                    modifier = Modifier
                        .align(Alignment.BottomEnd)
                        .padding(6.dp)
                        .filmlyTag("agent_result_play_${messageId}_$index")
                        .clip(CircleShape)
                        .background(Color.Black.copy(alpha = 0.76f))
                        .filmlyTapScale(onClick = onPlay)
                        .padding(horizontal = if (startMs != null) 7.dp else 6.dp, vertical = if (startMs != null) 4.dp else 6.dp)
                ) {
                    if (startMs != null) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.PlayArrow,
                                contentDescription = "播放 ${item.title}",
                                tint = Color.White,
                                modifier = Modifier.size(11.dp)
                            )
                            Text(
                                text = formatAgentTimestamp(startMs),
                                color = Color.White,
                                style = filmlyTextStyle(9.5, FontWeight.SemiBold, letterSpacing = 0.0),
                                maxLines = 1,
                                softWrap = false
                            )
                        }
                    } else {
                        Icon(
                            imageVector = Icons.Rounded.PlayArrow,
                            contentDescription = "播放 ${item.title}",
                            tint = Color.White,
                            modifier = Modifier.size(14.dp)
                        )
                    }
                }
            } else if (playable && startMs != null) {
                Box(
                    modifier = Modifier
                        .align(Alignment.BottomEnd)
                        .padding(6.dp)
                        .background(Color.Black.copy(alpha = 0.72f), RoundedCornerShape(6.dp))
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                ) {
                    Text(
                        text = "播放 ${formatAgentTimestamp(startMs)}",
                        color = Color.White,
                        style = filmlyTextStyle(9.5, FontWeight.SemiBold, letterSpacing = 0.0),
                        maxLines = 1,
                        softWrap = false
                    )
                }
            }

            if (item.evidenceLevel != AgentResultItemEvidence.INFO) {
                AgentEvidenceTag(
                    evidence = item.evidenceLevel,
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .padding(6.dp)
                        .filmlyTag("agent_result_evidence_${messageId}_$index")
                )
            }

            if (loading) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.35f)),
                    contentAlignment = Alignment.Center
                ) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(18.dp),
                        color = Color.White,
                        strokeWidth = 2.dp
                    )
                }
            }
        }

        Spacer(Modifier.height(6.dp))
        Text(
            text = item.title,
            color = c.textPrimary,
            style = filmlyTextStyle(12, FontWeight.SemiBold, lineHeight = 1.25, letterSpacing = 0.0),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
        Spacer(Modifier.height(2.dp))
        if (error != null) {
            Text(
                text = error,
                color = c.danger,
                style = filmlyTextStyle(10.5, letterSpacing = 0.0),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.filmlyTag("agent_result_error_${messageId}_$index")
            )
        } else {
            Text(
                text = item.subtitle.ifEmpty { if (playable) "点击续播" else "查看" },
                color = c.textMuted,
                style = filmlyTextStyle(10.5, letterSpacing = 0.0),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun AgentEvidenceTag(
    evidence: AgentResultItemEvidence,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val fg = when (evidence) {
        AgentResultItemEvidence.CONFIRMED -> c.ratingGold
        AgentResultItemEvidence.CANDIDATE -> Color(0xFFF3EFE8)
        AgentResultItemEvidence.UNAVAILABLE -> Color(0xFFA09C94)
        AgentResultItemEvidence.INFO -> c.accent
    }
    Box(
        modifier = modifier
            .background(Color.Black.copy(alpha = 0.72f), RoundedCornerShape(5.dp))
            .padding(horizontal = 5.dp, vertical = 2.dp)
    ) {
        Text(
            text = evidence.label,
            color = fg,
            style = filmlyTextStyle(9, FontWeight.Bold, letterSpacing = 0.0)
        )
    }
}

private fun formatAgentTimestamp(milliseconds: Int): String {
    val totalSeconds = maxOf(0, milliseconds / 1000)
    val hours = totalSeconds / 3600
    val minutes = (totalSeconds % 3600) / 60
    val seconds = totalSeconds % 60
    return if (hours > 0) {
        String.format(Locale.US, "%d:%02d:%02d", hours, minutes, seconds)
    } else {
        String.format(Locale.US, "%02d:%02d", totalSeconds / 60, seconds)
    }
}
