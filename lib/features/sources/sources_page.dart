import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../data/models/app_config.dart';
import '../../data/models/resource_source.dart';
import '../../providers/data_providers.dart';
import '../../widgets/filmly_design.dart';

/// 资源库页面：管理本地目录与网络存储文件源，全部采用自研单色组件与双主题语义色。
class SourcesPage extends ConsumerStatefulWidget {
  const SourcesPage({super.key});

  @override
  ConsumerState<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends ConsumerState<SourcesPage> {
  static const _localSource = ResourceSource(
    id: 'local-downloads',
    name: '本地下载',
    type: ResourceSourceType.local,
    endpoint: '设备存储',
  );

  Future<void> _openSource(ResourceSource source) async {
    switch (source.type) {
      case ResourceSourceType.local:
        context.push('/sources/local');
      case ResourceSourceType.webdav:
        context.push(_sourceLocation('/webdav', source.id));
      case ResourceSourceType.smb:
        context.push(_sourceLocation('/smb', source.id));
      case ResourceSourceType.emby || ResourceSourceType.jellyfin:
        context.push(_sourceLocation('/emby', source.id));
      case ResourceSourceType.cloud:
        _showMessage('该云盘类型暂未开放');
    }
  }

  Future<void> _showSourceActions(ResourceSource source) async {
    final action = await showModalBottomSheet<_SourceAction>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => _SourceActionSheet(source: source),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _SourceAction.browse:
        await _openSource(source);
      case _SourceAction.importNew:
        await _openSource(source);
      case _SourceAction.edit:
        context.push(_editorLocation(source.type, source.id));
      case _SourceAction.delete:
        await _deleteSource(source);
    }
  }

  Future<void> _deleteSource(ResourceSource source) async {
    final t = context.filmly;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: t.surface1,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: t.borderSubtle,
            width: FilmlyThemeTokens.borderWidth,
          ),
        ),
        title: Text(
          '删除「${source.name}」？',
          style: TextStyle(
            color: t.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: Text(
          '只会移除保存的连接信息，不会删除远端文件。',
          style: TextStyle(color: t.textSecondary, fontSize: 13.5),
        ),
        actions: [
          FilmlyButton(
            label: '取消',
            variant: FilmlyButtonVariant.ghost,
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            onTap: () => Navigator.pop(dialogContext, false),
          ),
          FilmlyButton(
            label: '删除',
            variant: FilmlyButtonVariant.danger,
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            onTap: () => Navigator.pop(dialogContext, true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final config = ref.read(configProvider).asData?.value;
    if (config == null) return;
    final sources = config.resourceSources
        .where((item) => item.id != source.id)
        .toList(growable: false);
    await ref
        .read(configProvider.notifier)
        .save(config.copyWith(resourceSources: sources));
    _showMessage('已删除资源源「${source.name}」');
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final configAsync = ref.watch(configProvider);
    return Scaffold(
      backgroundColor: t.canvas,
      body: SafeArea(
        bottom: !PlatformCapabilities.isIOS,
        child: configAsync.when(
          loading: () => const Center(child: FilmlyLoadingIndicator()),
          error: (error, _) => Center(
            child: Text(
              '加载资源库失败：$error',
              style: TextStyle(color: t.textSecondary),
            ),
          ),
          data: (config) => _body(context, config),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, AppConfig config) {
    final sources = config.resourceSources
        .where((source) => source.enabled)
        .toList(growable: false);
    final webdav = sources
        .where((source) => source.type == ResourceSourceType.webdav)
        .toList(growable: false);
    final smb = sources
        .where((source) => source.type == ResourceSourceType.smb)
        .toList(growable: false);
    final servers = sources
        .where(
          (source) =>
              source.type == ResourceSourceType.emby ||
              source.type == ResourceSourceType.jellyfin,
        )
        .toList(growable: false);
    final isMobile = PlatformCapabilities.isMobile;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1120),
        child: ListView(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            isMobile ? 16 : 36,
            isMobile ? 12 : 28,
            isMobile ? 16 : 36,
            FilmlyMetrics.bottomScrollClearance(isMobile),
          ),
          children: [
            _ResourceHeader(
              onBack: () => context.canPop() ? context.pop() : context.go('/'),
              onRefresh: () {
                if (PlatformCapabilities.isMobile) {
                  HapticFeedback.lightImpact();
                }
                ref.invalidate(configProvider);
                _showMessage('已刷新资源源列表');
              },
              onAdd: () => context.push('/sources/add'),
            ),
            SizedBox(height: isMobile ? 22 : 28),
            const FilmlySectionHeader(title: '本地存储'),
            FilmlySection(
              dividerIndent: 62,
              children: [
                _ResourceTile(
                  key: const Key('source_card_local'),
                  source: _localSource,
                  subtitle: '浏览设备上的本地文件，选择后导入媒体库',
                  onTap: () => _openSource(_localSource),
                ),
              ],
            ),
            if (webdav.isEmpty || smb.isEmpty) ...[
              const SizedBox(height: 22),
              const FilmlySectionHeader(title: '快速添加'),
              FilmlySection(
                dividerIndent: 62,
                children: [
                  if (webdav.isEmpty)
                    _ResourceTile(
                      key: const Key('source_card_webdav'),
                      source: const ResourceSource(
                        id: 'quick-webdav',
                        name: 'WebDAV',
                        type: ResourceSourceType.webdav,
                      ),
                      subtitle: '添加 WebDAV 文件源',
                      onTap: () => _openSource(
                        const ResourceSource(
                          id: 'quick-webdav',
                          name: 'WebDAV',
                          type: ResourceSourceType.webdav,
                        ),
                      ),
                    ),
                  if (smb.isEmpty)
                    _ResourceTile(
                      key: const Key('source_card_smb'),
                      source: const ResourceSource(
                        id: 'quick-smb',
                        name: 'SMB / NAS',
                        type: ResourceSourceType.smb,
                      ),
                      subtitle: '添加局域网共享文件夹',
                      onTap: () => _openSource(
                        const ResourceSource(
                          id: 'quick-smb',
                          name: 'SMB / NAS',
                          type: ResourceSourceType.smb,
                        ),
                      ),
                    ),
                ],
              ),
            ],
            if (webdav.isNotEmpty) ...[
              const SizedBox(height: 22),
              const FilmlySectionHeader(title: 'WebDAV'),
              FilmlySection(
                dividerIndent: 62,
                children: [
                  for (final source in webdav)
                    _ResourceTile(
                      key: Key('resource_source_${source.id}'),
                      source: source,
                      onTap: () => _openSource(source),
                      onMore: () => _showSourceActions(source),
                    ),
                ],
              ),
            ],
            if (smb.isNotEmpty) ...[
              const SizedBox(height: 22),
              const FilmlySectionHeader(title: 'SMB / NAS'),
              FilmlySection(
                dividerIndent: 62,
                children: [
                  for (final source in smb)
                    _ResourceTile(
                      key: Key('resource_source_${source.id}'),
                      source: source,
                      onTap: () => _openSource(source),
                      onMore: () => _showSourceActions(source),
                    ),
                ],
              ),
            ],
            if (servers.isNotEmpty) ...[
              const SizedBox(height: 22),
              const FilmlySectionHeader(title: '媒体服务器'),
              FilmlySection(
                dividerIndent: 62,
                children: [
                  for (final source in servers)
                    _ResourceTile(
                      key: Key('resource_source_${source.id}'),
                      source: source,
                      onTap: () => _openSource(source),
                      onMore: () => _showSourceActions(source),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 22),
            _AddSourcePrompt(onTap: () => context.push('/sources/add')),
          ],
        ),
      ),
    );
  }

  static String _sourceLocation(String route, String sourceId) =>
      Uri(path: route, queryParameters: {'sourceId': sourceId}).toString();

  static String _editorLocation(ResourceSourceType type, String sourceId) =>
      Uri(
        path: '/sources/edit',
        queryParameters: {'type': type.name, 'sourceId': sourceId},
      ).toString();
}

class _ResourceHeader extends StatelessWidget {
  const _ResourceHeader({
    required this.onBack,
    required this.onRefresh,
    required this.onAdd,
  });

  final VoidCallback onBack;
  final VoidCallback onRefresh;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final isMobile = PlatformCapabilities.isMobile;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (isMobile && Navigator.of(context).canPop()) ...[
          FilmlyCircleButton(
            key: const Key('sources_back_button'),
            icon: Icons.chevron_left_rounded,
            size: 40,
            iconSize: 22,
            onTap: onBack,
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '资源库',
                style: TextStyle(
                  color: t.textPrimary,
                  fontSize: isMobile ? 30 : 26,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.9,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                isMobile ? '管理你的本地与网络文件源' : '连接、浏览并导入你的网络资源',
                style: TextStyle(
                  color: t.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
        FilmlyCircleButton(
          key: const Key('sources_refresh_button'),
          icon: Icons.refresh_rounded,
          size: 38,
          circle: isMobile,
          onTap: onRefresh,
        ),
        const SizedBox(width: 10),
        FilmlyCircleButton(
          key: const Key('sources_add_button'),
          icon: Icons.add_rounded,
          size: 38,
          circle: isMobile,
          accent: true,
          onTap: onAdd,
        ),
      ],
    );
  }
}

class _ResourceTile extends StatelessWidget {
  const _ResourceTile({
    super.key,
    required this.source,
    required this.onTap,
    this.onMore,
    this.subtitle,
  });

  final ResourceSource source;
  final VoidCallback onTap;
  final VoidCallback? onMore;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final imported = source.importedPaths.isNotEmpty;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: t.iconPlateBg,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(source.type.icon, color: t.iconPlateFg, size: 19),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    source.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: t.textPrimary,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle ?? source.displayEndpoint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: t.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            if (imported)
              Container(
                margin: const EdgeInsets.only(right: 8),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: t.successSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '已导入',
                  style: TextStyle(
                    color: t.success,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            if (onMore != null)
              IconButton(
                tooltip: '更多操作',
                icon: const Icon(Icons.more_horiz_rounded),
                color: t.textSecondary,
                onPressed: onMore,
              )
            else
              Icon(
                Icons.chevron_right_rounded,
                color: t.textMuted,
                size: 19,
              ),
          ],
        ),
      ),
    );
  }
}

class _AddSourcePrompt extends StatelessWidget {
  const _AddSourcePrompt({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    return FilmlyCard(
      glowAccent: true,
      radius: 16,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: t.iconPlateAccentBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.add_rounded,
              color: t.iconPlateAccentFg,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '添加新的文件源',
              style: TextStyle(
                color: t.accent,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            color: t.textMuted,
            size: 19,
          ),
        ],
      ),
    );
  }
}

enum _SourceAction { browse, importNew, edit, delete }

class _SourceActionSheet extends StatelessWidget {
  const _SourceActionSheet({required this.source});

  final ResourceSource source;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    return SafeArea(
      child: Container(
        margin: const EdgeInsets.all(10),
        decoration: t.floatingDecoration(radius: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: t.surface3,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
              child: Text(
                source.name,
                style: TextStyle(
                  color: t.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            _action(
              context,
              Icons.folder_open_rounded,
              '管理已导入资源',
              _SourceAction.browse,
            ),
            _action(
              context,
              Icons.download_rounded,
              '导入新资源',
              _SourceAction.importNew,
            ),
            _action(context, Icons.edit_rounded, '编辑文件源', _SourceAction.edit),
            _action(
              context,
              Icons.delete_outline_rounded,
              '删除文件源',
              _SourceAction.delete,
            ),
            Divider(height: 1, thickness: 0.5, color: t.divider),
            _action(context, Icons.close_rounded, '取消', null),
          ],
        ),
      ),
    );
  }

  Widget _action(
    BuildContext context,
    IconData icon,
    String label,
    _SourceAction? action,
  ) {
    final t = context.filmly;
    final isDelete = action == _SourceAction.delete;
    final fg = isDelete ? t.danger : t.textPrimary;
    return ListTile(
      leading: Icon(icon, color: isDelete ? t.danger : t.textSecondary),
      title: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 14.5,
          fontWeight: isDelete ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
      onTap: () => Navigator.pop(context, action),
    );
  }
}
