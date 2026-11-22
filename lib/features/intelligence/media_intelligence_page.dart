import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../providers/intelligence_providers.dart';
import '../../services/intelligence/library_intelligence_indexer.dart';
import '../../widgets/filmly_design.dart';

/// Control surface for the Personal Media Intelligence Layer.
/// Indexes local subtitle sidecars into transcripts, scenes, and offline
/// embeddings so Ask Filmly / Companion can understand the library without a
/// cloud ASR worker.
class MediaIntelligencePage extends ConsumerStatefulWidget {
  const MediaIntelligencePage({super.key});

  @override
  ConsumerState<MediaIntelligencePage> createState() =>
      _MediaIntelligencePageState();
}

class _MediaIntelligencePageState extends ConsumerState<MediaIntelligencePage> {
  Map<String, int>? _counts;
  LibraryIndexProgress? _lastRun;
  bool _loading = true;
  bool _indexing = false;
  String? _error;
  String _progressLabel = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final counts = await ref
          .read(libraryIntelligenceIndexerProvider)
          .statusCounts();
      if (!mounted) return;
      setState(() {
        _counts = counts;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _indexLibrary() async {
    if (_indexing) return;
    setState(() {
      _indexing = true;
      _error = null;
      _progressLabel = '准备索引…';
    });
    try {
      final progress = await ref
          .read(libraryIntelligenceIndexerProvider)
          .indexLibrary(
            limit: 500,
            onProgress: (done, total) {
              if (!mounted) return;
              setState(() {
                _progressLabel = total == 0
                    ? '没有可索引媒体'
                    : '正在索引 $done / $total';
              });
            },
          );
      if (!mounted) return;
      setState(() {
        _lastRun = progress;
        _indexing = false;
        _progressLabel = '';
      });
      await _refresh();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _indexing = false;
        _progressLabel = '';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final counts = _counts;
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    return Scaffold(
      backgroundColor: FilmlyPalette.background,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: ListView(
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.fromLTRB(hPad, isMobile ? 14 : 28, hPad, 40),
              children: [
                Row(
                  children: [
                    FilmlyIconButton(
                      icon: Icons.chevron_left_rounded,
                      onTap: () =>
                          context.canPop() ? context.pop() : context.go('/'),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        '媒体智能引擎',
                        style: TextStyle(
                          color: FilmlyPalette.textPrimary,
                          fontSize: isMobile ? 24 : 28,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.4,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _loading || _indexing ? null : _refresh,
                      child: const Text('刷新'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  '把本地影视库升级成可搜索的私人媒体图谱：导入字幕旁车、建立场景分段和离线语义索引。不需要云端，也不会改动你的媒体文件。',
                  style: TextStyle(
                    color: FilmlyPalette.textSecondary,
                    height: 1.5,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 20),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 40),
                    child: Center(child: FilmlyLoadingIndicator()),
                  )
                else ...[
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final cols = constraints.maxWidth >= 640 ? 4 : 2;
                      const gap = 12.0;
                      final cardWidth =
                          (constraints.maxWidth - gap * (cols - 1)) / cols;
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          _statCard(
                            '媒体库条目',
                            '${counts?['libraryItems'] ?? 0}',
                            width: cardWidth,
                          ),
                          _statCard(
                            '智能资产',
                            '${counts?['intelligenceAssets'] ?? 0}',
                            width: cardWidth,
                          ),
                          _statCard(
                            '已有字幕',
                            '${counts?['assetsWithTranscripts'] ?? 0}',
                            width: cardWidth,
                          ),
                          _statCard(
                            '已关联媒体',
                            '${counts?['linkedAssets'] ?? 0}',
                            width: cardWidth,
                          ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 20),
                  FilmlyGlassPanel(
                    borderRadius: BorderRadius.circular(16),
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '构建本地语义理解层',
                          style: TextStyle(
                            color: FilmlyPalette.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          '1. 扫描本地媒体并注册稳定资产身份\n'
                          '2. 自动导入同目录 .srt / .vtt 字幕旁车\n'
                          '3. 生成场景分段（含片头/片尾启发式）\n'
                          '4. 写入离线语义向量，供「问 Filmly」与观影伴侣使用',
                          style: TextStyle(
                            color: FilmlyPalette.textSecondary,
                            height: 1.55,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            FilmlyGlassButton(
                              key: const Key('intelligence_index_library'),
                              label: _indexing ? '正在索引…' : '开始索引',
                              icon: Icons.auto_awesome_motion_rounded,
                              accent: true,
                              onTap: _indexing ? null : _indexLibrary,
                            ),
                            TextButton(
                              onPressed: () => context.push('/ask'),
                              child: const Text('问 Filmly'),
                            ),
                            TextButton(
                              onPressed: () => context.push('/agent'),
                              child: const Text('影音助手'),
                            ),
                            TextButton(
                              onPressed: () => context.push('/collections'),
                              child: const Text('智能合集'),
                            ),
                          ],
                        ),
                        if (_progressLabel.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Text(
                            _progressLabel,
                            style: const TextStyle(
                              color: FilmlyPalette.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                        if (_lastRun != null) ...[
                          const SizedBox(height: 14),
                          Text(
                            '上次运行：扫描 ${_lastRun!.scanned}，'
                            '已索引 ${_lastRun!.indexed}，'
                            '含字幕 ${_lastRun!.withTranscripts}，'
                            '跳过 ${_lastRun!.skipped}'
                            '${_lastRun!.errors.isEmpty ? '' : '，错误 ${_lastRun!.errors.length}'}',
                            style: const TextStyle(
                              color: FilmlyPalette.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                          if (_lastRun!.errors.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                _lastRun!.errors.take(3).join('\n'),
                                style: const TextStyle(
                                  color: Color(0xFF9A3D21),
                                  fontSize: 11,
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      _error!,
                      style: const TextStyle(color: Color(0xFF9A3D21)),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _statCard(String label, String value, {required double width}) {
    return SizedBox(
      width: width,
      child: FilmlyGlassPanel(
        borderRadius: BorderRadius.circular(14),
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              style: const TextStyle(
                color: FilmlyPalette.textPrimary,
                fontSize: 24,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.4,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: const TextStyle(
                color: FilmlyPalette.textMuted,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
