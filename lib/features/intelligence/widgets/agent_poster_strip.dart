import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/image/filmly_image_cache.dart';
import '../../../data/intelligence/agent_models.dart';
import '../../../providers/data_providers.dart';
import '../../../widgets/filmly_design.dart';

/// 内联影片结果横条：当工具返回影片列表时，直接内嵌可横向滑动的紧凑海报卡，
/// 点击后跳转详情页或从对应时间点播放。
class AgentPosterStrip extends ConsumerWidget {
  const AgentPosterStrip({
    super.key,
    required this.messageId,
    required this.items,
    required this.expanded,
    required this.loadingKeys,
    required this.errorMessages,
    required this.onTapItem,
    required this.onToggleExpand,
    this.collapseLimit = 12,
  });

  final String messageId;
  final List<AgentResultItem> items;
  final bool expanded;
  final Set<String> loadingKeys;
  final Map<String, String> errorMessages;
  final void Function(AgentResultItem item, int index) onTapItem;
  final VoidCallback onToggleExpand;
  final int collapseLimit;

  String _actionKey(int index) => '$messageId:$index';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (items.isEmpty) return const SizedBox.shrink();
    final total = items.length;
    final visibleCount = expanded || total <= collapseLimit
        ? total
        : collapseLimit;
    final hiddenCount = total - visibleCount;

    return Column(
      key: Key('agent_result_list_$messageId'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 186,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: visibleCount,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final item = items[index];
              final actionKey = _actionKey(index);
              return _AgentPosterCard(
                messageId: messageId,
                index: index,
                item: item,
                loading: loadingKeys.contains(actionKey),
                error: errorMessages[actionKey],
                onTap: () => onTapItem(item, index),
              );
            },
          ),
        ),
        if (total > collapseLimit) ...[
          const SizedBox(height: 6),
          TextButton(
            key: Key('agent_result_expand_$messageId'),
            onPressed: onToggleExpand,
            style: TextButton.styleFrom(
              foregroundColor: FilmlyPalette.accent,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              expanded
                  ? '收起结果列表（共 $total 项）'
                  : '展开其余 $hiddenCount 项（共 $total 项）',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ],
    );
  }
}

class _AgentPosterCard extends ConsumerWidget {
  const _AgentPosterCard({
    required this.messageId,
    required this.index,
    required this.item,
    required this.loading,
    required this.error,
    required this.onTap,
  });

  final String messageId;
  final int index;
  final AgentResultItem item;
  final bool loading;
  final String? error;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final directPoster = item.posterPath?.trim();
    final media = (directPoster != null && directPoster.isNotEmpty)
        ? null
        : ref.watch(
            mediaByIdProvider(item.mediaId)
                .select((value) => value.asData?.value),
          );
    final posterPath = (directPoster != null && directPoster.isNotEmpty)
        ? directPoster
        : media?.posterPath;
    final playable = item.isPlayable;

    return SizedBox(
      width: 104,
      child: FilmlyTapScale(
        onTap: loading ? null : onTap,
        child: GestureDetector(
          key: Key('agent_result_${messageId}_$index'),
          behavior: HitTestBehavior.opaque,
          onTap: loading ? null : onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 2:3 紧凑海报区
              SizedBox(
                width: 104,
                height: 136,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _PosterArtwork(
                        posterPath: posterPath,
                        title: item.title,
                      ),
                      if (playable)
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '播放 ${_formatTime(item.startMs!)}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      if (item.evidence != AgentResultEvidence.info)
                        Positioned(
                          left: 6,
                          top: 6,
                          child: _EvidenceTag(
                            key: Key('agent_result_evidence_${messageId}_$index'),
                            evidence: item.evidence,
                          ),
                        ),
                      if (loading)
                        Container(
                          color: Colors.black.withValues(alpha: 0.35),
                          alignment: Alignment.center,
                          child: const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
              const SizedBox(height: 2),
              if (error != null)
                Text(
                  key: Key('agent_result_error_${messageId}_$index'),
                  error!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF9A3D21),
                    fontSize: 10.5,
                  ),
                )
              else
                Text(
                  item.subtitle.isNotEmpty
                      ? item.subtitle
                      : (playable ? '点击续播' : '查看'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: FilmlyPalette.textMuted,
                    fontSize: 10.5,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static String _formatTime(int milliseconds) {
    final duration = Duration(milliseconds: milliseconds);
    String two(int value) => value.toString().padLeft(2, '0');
    if (duration.inHours > 0) {
      return '${duration.inHours}:'
          '${two(duration.inMinutes.remainder(60))}:'
          '${two(duration.inSeconds.remainder(60))}';
    }
    return '${two(duration.inMinutes)}:'
        '${two(duration.inSeconds.remainder(60))}';
  }
}

class _PosterArtwork extends StatelessWidget {
  const _PosterArtwork({required this.posterPath, required this.title});

  final String? posterPath;
  final String title;

  @override
  Widget build(BuildContext context) {
    final networkUrl = FilmlyImageCache.posterNetworkUrl(posterPath);
    if (networkUrl != null) {
      return FilmlyNetworkImage(
        imageUrl: networkUrl,
        width: 104,
        height: 136,
        memCacheWidth: FilmlyImageCache.posterSharedCacheWidth,
        fit: BoxFit.cover,
        placeholder: (_, _) => _placeholder(),
        errorWidget: (_, _, _) => _placeholder(),
      );
    }
    final localPath = posterPath?.trim() ?? '';
    if (localPath.isNotEmpty) {
      final file = File(localPath);
      if (file.existsSync()) {
        return Image.file(
          file,
          width: 104,
          height: 136,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _placeholder(),
        );
      }
    }
    return _placeholder();
  }

  Widget _placeholder() {
    final trimmed = title.trim();
    final initial = trimmed.isEmpty ? '片' : trimmed.substring(0, 1);
    return Container(
      color: FilmlyPalette.surface,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(8),
      child: Text(
        initial,
        style: const TextStyle(
          color: FilmlyPalette.textMuted,
          fontSize: 22,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _EvidenceTag extends StatelessWidget {
  const _EvidenceTag({super.key, required this.evidence});

  final AgentResultEvidence evidence;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (evidence) {
      AgentResultEvidence.confirmed => (
        const Color(0xE6FFFFFF),
        const Color(0xFF9B4517),
      ),
      AgentResultEvidence.candidate => (
        const Color(0xE6FFFFFF),
        const Color(0xFF866016),
      ),
      AgentResultEvidence.unavailable => (
        const Color(0xE6FFFFFF),
        FilmlyPalette.textSecondary,
      ),
      AgentResultEvidence.info => (
        const Color(0xE6FFFFFF),
        FilmlyPalette.accent,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        evidence.label,
        style: TextStyle(
          color: fg,
          fontSize: 9,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
