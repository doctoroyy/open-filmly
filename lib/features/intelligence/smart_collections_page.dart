import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../core/router/app_router.dart';
import '../../data/intelligence/agent_models.dart';
import '../../data/models/media.dart';
import '../../providers/data_providers.dart';
import '../../providers/intelligence_providers.dart';
import '../../widgets/filmly_design.dart';

/// 浏览由影音助手创建的智能合集。
class SmartCollectionsPage extends ConsumerWidget {
  const SmartCollectionsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    return Scaffold(
      backgroundColor: FilmlyPalette.background,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: FutureBuilder<List<SmartCollection>>(
              future: ref.watch(smartCollectionRepositoryProvider).list(),
              builder: (context, snapshot) {
                final collections = snapshot.data ?? const <SmartCollection>[];
                return ListView(
                  physics: const BouncingScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(hPad, isMobile ? 14 : 28, hPad, 40),
                  children: [
                    Row(
                      children: [
                        FilmlyIconButton(
                          icon: Icons.chevron_left_rounded,
                          onTap: () => context.canPop()
                              ? context.pop()
                              : context.go('/'),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            '智能合集',
                            style: TextStyle(
                              color: FilmlyPalette.textPrimary,
                              fontSize: isMobile ? 24 : 28,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.4,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => context.push('/agent'),
                          child: const Text('AI 创建'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      '由影音助手生成的可编辑合集。它们只保存媒体引用，不会复制或移动文件。',
                      style: TextStyle(
                        color: FilmlyPalette.textSecondary,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 20),
                    if (snapshot.connectionState == ConnectionState.waiting)
                      const Padding(
                        padding: EdgeInsets.only(top: 40),
                        child: Center(child: FilmlyLoadingIndicator()),
                      )
                    else if (collections.isEmpty)
                      FilmlyGlassPanel(
                        borderRadius: BorderRadius.circular(16),
                        padding: const EdgeInsets.all(20),
                        child: const Text(
                          '还没有智能合集。打开影音助手，试着说：\n“建一个轻松的科幻片合集”。',
                          style: TextStyle(
                            color: FilmlyPalette.textPrimary,
                            height: 1.5,
                          ),
                        ),
                      )
                    else
                      for (final collection in collections)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _CollectionCard(collection: collection),
                        ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _CollectionCard extends ConsumerWidget {
  const _CollectionCard({required this.collection});

  final SmartCollection collection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FilmlyGlassPanel(
      borderRadius: BorderRadius.circular(16),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  collection.name,
                  style: const TextStyle(
                    color: FilmlyPalette.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '共 ${collection.mediaIds.length} 部',
                style: const TextStyle(
                  color: FilmlyPalette.textMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          if (collection.query.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              collection.query,
              style: const TextStyle(
                color: FilmlyPalette.textSecondary,
                fontSize: 12,
              ),
            ),
          ],
          const SizedBox(height: 12),
          FutureBuilder<List<Media>>(
            future: () async {
              final repo = ref.read(mediaRepositoryProvider);
              final items = <Media>[];
              for (final id in collection.mediaIds.take(8)) {
                final media = await repo.getById(id);
                if (media != null) items.add(media);
              }
              return items;
            }(),
            builder: (context, snapshot) {
              final media = snapshot.data ?? const <Media>[];
              if (media.isEmpty) {
                return const Text(
                  '合集还没有可解析的媒体项。',
                  style: TextStyle(
                    color: FilmlyPalette.textMuted,
                    fontSize: 12,
                  ),
                );
              }
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final item in media)
                    ActionChip(
                      label: Text(item.title),
                      onPressed: () =>
                          context.push(mediaDetailLocation(item.id)),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
