import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/image/filmly_image_cache.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../data/models/app_config.dart';
import '../../providers/data_providers.dart';
import '../../services/data/database_transfer_service.dart';
import '../../data/intelligence/intelligence_models.dart';
import '../../providers/intelligence_providers.dart';
import '../../services/llm/llm_provider_presets.dart';
import '../../services/purchase/pro_entitlement_service.dart';
import '../../widgets/filmly_design.dart';
import '../purchase/ai_pro_paywall.dart';

/// Apple-styled settings page grouped into: library scan, metadata APIs,
/// network sources, and cache management. Persisted via [configProvider].
class ConfigPage extends ConsumerStatefulWidget {
  const ConfigPage({super.key});

  @override
  ConsumerState<ConfigPage> createState() => _ConfigPageState();
}

class _ConfigPageState extends ConsumerState<ConfigPage> {
  final _host = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _domain = TextEditingController();
  final _share = TextEditingController();
  final _tmdb = TextEditingController();
  final _tmdbApiBaseUrl = TextEditingController();
  final _tmdbImageBaseUrl = TextEditingController();
  final _folders = TextEditingController();
  final _aiWorker = TextEditingController();
  final _aiModelDirectory = TextEditingController();
  final _aiIndexDirectory = TextEditingController();
  final _aiModel = TextEditingController();
  final _aiTargetLanguage = TextEditingController();

  bool _filled = false;
  bool _obscurePass = true;
  bool _obscureTmdb = true;
  bool _saving = false;
  bool _scanning = false;
  bool _clearingCache = false;
  bool _transferring = false;
  bool _aiWorking = false;
  bool _autoScan = true;
  bool _aiAllowRemoteText = false;
  bool _aiMemoryEnabled = true;

  @override
  void dispose() {
    for (final c in [
      _host,
      _username,
      _password,
      _domain,
      _share,
      _tmdb,
      _tmdbApiBaseUrl,
      _tmdbImageBaseUrl,
      _folders,
      _aiWorker,
      _aiModelDirectory,
      _aiIndexDirectory,
      _aiModel,
      _aiTargetLanguage,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _fill(AppConfig c) {
    if (_filled) return;
    _host.text = c.smbHost;
    _username.text = c.smbUsername;
    _password.text = c.smbPassword;
    _domain.text = c.smbDomain;
    _share.text = c.smbShare;
    _tmdb.text = c.tmdbApiKey;
    _tmdbApiBaseUrl.text = c.tmdbApiBaseUrl;
    _tmdbImageBaseUrl.text = c.tmdbImageBaseUrl;
    _folders.text = c.selectedFolders.join('\n');
    _aiWorker.text = c.aiWorkerPath;
    _aiModelDirectory.text = c.aiModelDirectory;
    _aiIndexDirectory.text = c.aiIndexDirectory;
    _aiModel.text = c.aiModel;
    _aiTargetLanguage.text = c.aiTargetLanguage;
    _aiAllowRemoteText = c.aiAllowRemoteText;
    _aiMemoryEnabled = c.aiMemoryEnabled;
    _autoScan = c.autoScanOnStartup;
    _filled = true;
  }

  AppConfig _buildConfig(AppConfig base) {
    final username = _username.text.trim();
    final folders = _folders.text
        .split('\n')
        .map((path) => path.trim())
        .where((path) => path.isNotEmpty)
        .toList(growable: false);

    return base.copyWith(
      smbHost: _host.text.trim(),
      smbUsername: username.isEmpty ? 'guest' : username,
      smbPassword: _password.text,
      smbDomain: _domain.text.trim(),
      smbShare: _share.text.trim(),
      selectedFolders: folders,
      tmdbApiKey: _tmdb.text.trim(),
      tmdbApiBaseUrl: _tmdbApiBaseUrl.text.trim(),
      tmdbImageBaseUrl: _tmdbImageBaseUrl.text.trim(),
      aiWorkerPath: _aiWorker.text.trim(),
      aiModelDirectory: _aiModelDirectory.text.trim(),
      aiIndexDirectory: _aiIndexDirectory.text.trim(),
      aiModel: _aiModel.text.trim().isEmpty ? 'tiny' : _aiModel.text.trim(),
      aiTargetLanguage: _aiTargetLanguage.text.trim().isEmpty
          ? 'zh-CN'
          : _aiTargetLanguage.text.trim(),
      aiAllowRemoteText: _aiAllowRemoteText,
      aiMemoryEnabled: _aiMemoryEnabled,
      autoScanOnStartup: _autoScan,
    );
  }

  Future<void> _save() async {
    final base = ref.read(configProvider).asData?.value ?? const AppConfig();
    setState(() => _saving = true);
    try {
      await ref.read(configProvider.notifier).save(_buildConfig(base));
      _showSnack('设置已保存');
    } catch (e) {
      _showSnack('保存失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _scanLibrary() async {
    final base = ref.read(configProvider).asData?.value ?? const AppConfig();
    final config = _buildConfig(base);
    if (config.selectedFolders.isEmpty) {
      _showSnack('请先填写至少一个扫描目录');
      return;
    }

    setState(() => _scanning = true);
    try {
      await ref.read(configProvider.notifier).save(config);
      final result = await ref
          .read(libraryScannerProvider)
          .scanFolders(config.selectedFolders);
      var metadataMessage = '';
      if (config.tmdbApiKey.isNotEmpty && result.mediaIds.isNotEmpty) {
        final metadataSync = ref.read(libraryMetadataSyncProvider);
        final metadataResult = await metadataSync.enrichByIds(
          mediaIds: result.mediaIds,
          apiKey: config.tmdbApiKey,
          llmClient: metadataSync.clientForConfig(config),
          aiEntitled: ref.read(proEntitlementProvider).isUnlocked,
        );
        metadataMessage =
            '，元数据更新 ${metadataResult.updatedItems}/${metadataResult.requestedItems}';
      }

      invalidateLibraryViews(ref);

      final folderNote = result.missingFolders == 0
          ? ''
          : '，${result.missingFolders} 个目录不存在';
      _showSnack(
        '扫描完成：导入 ${result.importedItems} 个媒体'
        '（电影 ${result.movieCount} / 剧集 ${result.tvCount}）'
        '$folderNote$metadataMessage',
      );
    } catch (e) {
      _showSnack('扫描失败：$e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _clearImageCache() async {
    setState(() => _clearingCache = true);
    try {
      await FilmlyImageCache.emptyCache();
      _showSnack('海报缓存已清除');
    } catch (e) {
      _showSnack('清除缓存失败：$e');
    } finally {
      if (mounted) setState(() => _clearingCache = false);
    }
  }

  Future<void> _generateAiSubtitle() async {
    if (_aiWorking) return;
    const videoGroup = XTypeGroup(
      label: '视频文件',
      extensions: ['mkv', 'mp4', 'mov', 'm4v', 'avi', 'webm', 'ts', 'm2ts'],
    );
    final selected = await openFile(acceptedTypeGroups: const [videoGroup]);
    if (selected == null || !mounted) return;
    final config = ref.read(configProvider).asData?.value ?? const AppConfig();
    if (config.aiWorkerPath.trim().isEmpty) {
      _showSnack('请先填写本地 Worker 路径');
      return;
    }

    setState(() => _aiWorking = true);
    try {
      final service = await ref.read(mediaIntelligenceServiceProvider.future);
      if (service == null) throw StateError('本地 AI Worker 未配置');
      final result = await service.generateSubtitlesForLocalFile(
        path: selected.path,
        model: config.aiModel,
        sourceLanguage: 'auto',
        targetLanguage: config.aiTargetLanguage,
        outputDirectory: config.aiIndexDirectory.trim().isEmpty
            ? null
            : Directory(p.join(config.aiIndexDirectory.trim(), 'subtitles')),
        force: true,
      );
      _showSnack(
        result.translationJob?.status == AiJobStatus.failed
            ? 'AI 转录完成，翻译不可用，已生成原语言 SRT/VTT 字幕'
            : result.translated
            ? 'AI 字幕已生成（SRT/VTT），可在播放器字幕菜单中选择'
            : 'AI 转录完成，已生成原语言 SRT/VTT 字幕',
      );
    } catch (error) {
      _showSnack('AI 转录失败：$error');
    } finally {
      if (mounted) setState(() => _aiWorking = false);
    }
  }

  Future<void> _exportDatabase() async {
    if (_transferring) return;
    final location = await getSaveLocation(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Open Filmly 数据库', extensions: ['sqlite']),
      ],
      suggestedName: 'open_filmly-backup.sqlite',
      confirmButtonText: '导出',
    );
    final path = location?.path;
    if (path == null || path.isEmpty || !mounted) return;

    setState(() => _transferring = true);
    try {
      final file = await DatabaseTransferService(
        ref.read(databaseProvider),
      ).exportToPath(path);
      _showSnack('已导出数据库：${p.basename(file.path)}');
    } catch (e) {
      _showSnack('导出失败：$e');
    } finally {
      if (mounted) setState(() => _transferring = false);
    }
  }

  Future<void> _importDatabase() async {
    if (_transferring) return;
    final stagedPath = await _stagedMigrationPath();
    final selected = stagedPath == null
        ? await openFile(
            acceptedTypeGroups: const [
              XTypeGroup(
                label: 'Open Filmly 数据库',
                extensions: ['sqlite', 'db'],
              ),
            ],
            confirmButtonText: '选择',
          )
        : null;
    final path = stagedPath ?? selected?.path;
    if (path == null || path.isEmpty || !mounted) return;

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
          '导入媒体库数据？',
          style: TextStyle(color: t.textPrimary, fontWeight: FontWeight.w700),
        ),
        content: Text(
          stagedPath == null
              ? '将把 ${p.basename(path)} 合并到当前设备。当前数据不会被删除，同一媒体的收藏会保留，播放进度取较新的记录。'
              : '检测到从电脑放入的 Open Filmly 数据库，将合并导入当前设备。当前数据不会被删除。',
          style: TextStyle(color: t.textSecondary, fontSize: 13.5),
        ),
        actions: [
          FilmlyButton(
            label: '取消',
            variant: FilmlyButtonVariant.ghost,
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            onTap: () => Navigator.of(dialogContext).pop(false),
          ),
          FilmlyButton(
            label: '开始导入',
            variant: FilmlyButtonVariant.primary,
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            onTap: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _transferring = true);
    try {
      final documents = await getApplicationDocumentsDirectory();
      final backupPath = p.join(
        documents.path,
        'open_filmly-before-import-${DateTime.now().millisecondsSinceEpoch}.sqlite',
      );
      final transfer = DatabaseTransferService(ref.read(databaseProvider));
      await transfer.exportToPath(backupPath);
      final result = await transfer.importFromPath(path);
      if (stagedPath != null) await File(stagedPath).delete();

      _filled = false;
      ref.read(mediaRepositoryProvider).invalidateCache();
      ref.read(episodeRepositoryProvider).invalidateCache();
      ref.read(playbackProgressRepositoryProvider).invalidateCache();
      ref.invalidate(configProvider);
      invalidateLibraryViews(ref);
      _showSnack(
        '导入完成：媒体 ${result.mediaRows} 条，剧集 ${result.episodeRows} 条；当前数据备份已保存在 App 文档目录。',
      );
    } catch (e) {
      _showSnack('导入失败：$e');
    } finally {
      if (mounted) setState(() => _transferring = false);
    }
  }

  Future<String?> _stagedMigrationPath() async {
    final documents = await getApplicationDocumentsDirectory();
    final file = File(p.join(documents.path, 'open_filmly-macos.sqlite'));
    return await file.exists() ? file.path : null;
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final async = ref.watch(configProvider);
    return Scaffold(
      backgroundColor: t.canvas,
      body: SafeArea(
        bottom: !PlatformCapabilities.isIOS,
        child: async.when(
          loading: () => const Center(child: FilmlyLoadingIndicator()),
          error: (e, _) => Center(
            child: Text(
              '加载配置失败：$e',
              style: TextStyle(color: t.textSecondary),
            ),
          ),
          data: (config) {
            _fill(config);
            return _body(context, config);
          },
        ),
      ),
    );
  }

  Widget _body(BuildContext context, AppConfig config) {
    final t = context.filmly;
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    final themePref = ref.watch(filmlyThemePreferenceProvider);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            hPad,
            isMobile ? 12 : 28,
            hPad,
            FilmlyMetrics.bottomScrollClearance(isMobile),
          ),
          children: [
            FilmlyPageHeader(
              title: '设置',
              subtitle: '管理外观主题、媒体库、元数据来源与缓存。',
              onBack: () => context.canPop() ? context.pop() : context.go('/'),
            ),
            SizedBox(height: isMobile ? 20 : 28),
            _section(
              context,
              title: '外观主题',
              children: [
                FilmlySegmentedControl<FilmlyThemePreference>(
                  value: themePref,
                  options: const [
                    FilmlySegmentOption(
                      value: FilmlyThemePreference.dark,
                      label: '暗夜影院',
                      icon: Icons.dark_mode_outlined,
                      itemKey: Key('config_theme_dark'),
                    ),
                    FilmlySegmentOption(
                      value: FilmlyThemePreference.light,
                      label: '暖纸浅色',
                      icon: Icons.light_mode_outlined,
                      itemKey: Key('config_theme_light'),
                    ),
                    FilmlySegmentOption(
                      value: FilmlyThemePreference.system,
                      label: '跟随系统',
                      icon: Icons.brightness_auto_outlined,
                      itemKey: Key('config_theme_system'),
                    ),
                  ],
                  onChanged: (mode) => setFilmlyThemePreference(ref, mode),
                ),
              ],
            ),
            const SizedBox(height: 20),
            _section(
              context,
              title: '媒体库',
              children: [
                if (!isMobile)
                  _field(
                    _folders,
                    '扫描目录（每行一个）',
                    hint: '/Volumes/Media/Movies\n/Volumes/Media/TV',
                    maxLines: 4,
                  ),
                _toggleRow(
                  context,
                  title: '启动时自动扫描',
                  subtitle: '打开应用时增量扫描已配置来源并补全元数据',
                  value: _autoScan,
                  onChanged: (v) => setState(() => _autoScan = v),
                ),
                if (!isMobile) ...[
                  const SizedBox(height: 4),
                  FilmlyButton(
                    label: _scanning ? '扫描中…' : '保存并扫描目录',
                    icon: _scanning ? null : Icons.manage_search_rounded,
                    variant: FilmlyButtonVariant.primary,
                    loading: _scanning,
                    onTap: _scanning ? null : _scanLibrary,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 20),
            _aiServiceSection(context, config),
            const SizedBox(height: 20),
            _section(
              context,
              title: '元数据 API',
              children: [
                _field(
                  _tmdb,
                  'TMDB API Key',
                  hint: '用于抓取海报、评分、简介',
                  obscure: _obscureTmdb,
                  onToggleObscure: () =>
                      setState(() => _obscureTmdb = !_obscureTmdb),
                ),
                _field(
                  _tmdbApiBaseUrl,
                  'TMDB API 镜像地址（可选）',
                  fieldKey: const Key('config_tmdb_api_base_url'),
                  hint: '留空默认 https://api.themoviedb.org/3',
                ),
                _field(
                  _tmdbImageBaseUrl,
                  'TMDB 图片镜像地址（可选）',
                  fieldKey: const Key('config_tmdb_image_base_url'),
                  hint: '留空默认 https://image.tmdb.org/t/p',
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    PlatformCapabilities.isMobile
                        ? '配置完成后点击保存即可立即生效。'
                        : 'API 设置可以单独保存，不需要先填写扫描目录。',
                    style: TextStyle(
                      color: t.textMuted,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ),
                FilmlyButton(
                  label: _saving ? '保存中…' : '保存元数据设置',
                  icon: _saving ? null : Icons.save_outlined,
                  loading: _saving,
                  onTap: _saving ? null : _save,
                ),
              ],
            ),
            const SizedBox(height: 20),
            _section(
              context,
              title: 'NAS / SMB 默认连接',
              children: [
                _field(_host, '主机地址', hint: '192.168.1.100'),
                _field(_username, '用户名'),
                _field(
                  _password,
                  '密码',
                  obscure: _obscurePass,
                  onToggleObscure: () =>
                      setState(() => _obscurePass = !_obscurePass),
                ),
                _field(_domain, '域 / 工作组（可选）', hint: 'WORKGROUP'),
                _field(_share, '默认共享（可选）'),
              ],
            ),
            const SizedBox(height: 20),
            _section(
              context,
              title: 'AI 媒体理解',
              children: [
                if (!isMobile) ...[
                  _field(
                    _aiWorker,
                    '本地 Worker 路径（可选）',
                    hint: '/Applications/Open Filmly.app/.../ai-worker',
                  ),
                  _field(
                    _aiModelDirectory,
                    '本地模型目录（可选）',
                    hint: '/Users/你/Models',
                  ),
                  _field(_aiModel, '默认模型', hint: 'tiny'),
                  _field(_aiTargetLanguage, '字幕目标语言', hint: 'zh-CN'),
                  _field(_aiIndexDirectory, 'AI 索引目录（可选）', hint: '留空使用应用支持目录'),
                ],
                _toggleRow(
                  context,
                  title: '允许云端处理文本片段',
                  subtitle: '默认关闭；不会自动上传视频文件',
                  value: _aiAllowRemoteText,
                  onChanged: (value) =>
                      setState(() => _aiAllowRemoteText = value),
                ),
                _toggleRow(
                  context,
                  title: '记录本地观看记忆',
                  subtitle: '用于观看回顾和本地推荐；关闭后不再写入观看事件',
                  value: _aiMemoryEnabled,
                  onChanged: (value) =>
                      setState(() => _aiMemoryEnabled = value),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 10),
                  child: Text(
                    'AI 索引与媒体库数据库分开保存，删除或重建 AI 索引不会影响媒体、收藏和播放进度。',
                    style: TextStyle(
                      color: t.textMuted,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ),
                FilmlyButton(
                  label: _saving ? '保存中…' : '保存 AI 设置',
                  icon: _saving ? null : Icons.auto_awesome_outlined,
                  loading: _saving,
                  onTap: _saving ? null : _save,
                ),
                if (!isMobile) ...[
                  const SizedBox(height: 10),
                  FilmlyButton(
                    label: _aiWorking ? 'AI 转录中…' : '选择视频生成 AI 字幕',
                    icon: _aiWorking ? null : Icons.subtitles_outlined,
                    loading: _aiWorking,
                    onTap: _aiWorking ? null : _generateAiSubtitle,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 24),
            _section(
              context,
              title: '缓存管理',
              children: [
                _actionRow(
                  context,
                  title: '清除海报缓存',
                  subtitle: '删除本地缓存的海报图片，下次将重新下载',
                  busy: _clearingCache,
                  buttonLabel: '清除',
                  onTap: _clearImageCache,
                ),
              ],
            ),
            const SizedBox(height: 24),
            _section(
              context,
              title: '数据迁移',
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(
                    '覆盖安装不会自动复制其他设备的数据。导出数据库后，可通过 AirDrop、文件共享或“文件”App 放到另一台设备再导入。导入前会自动备份当前设备数据。',
                    style: TextStyle(
                      color: t.textMuted,
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                ),
                FilmlyButton(
                  label: _transferring ? '处理中…' : '导入数据库',
                  icon: _transferring ? null : Icons.file_download_outlined,
                  loading: _transferring,
                  onTap: _transferring ? null : _importDatabase,
                ),
                const SizedBox(height: 10),
                FilmlyButton(
                  label: _transferring ? '处理中…' : '导出数据库',
                  icon: _transferring ? null : Icons.file_upload_outlined,
                  loading: _transferring,
                  onTap: _transferring ? null : _exportDatabase,
                ),
              ],
            ),
            const SizedBox(height: 28),
            FilmlyButton(
              label: _saving ? '保存中…' : '保存设置',
              icon: _saving ? null : Icons.check_rounded,
              variant: FilmlyButtonVariant.primary,
              expanded: true,
              loading: _saving,
              onTap: _saving ? null : _save,
            ),
            if (kDevUnlockBuild) ...[
              const SizedBox(height: 24),
              const DeveloperPurchaseDebugSection(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _aiServiceSection(BuildContext context, AppConfig config) {
    final t = context.filmly;
    final llm = config.effectiveLlmSettings;
    final activeId = llm.activeProviderId;
    final isConfigured = llm.isProviderConfigured(activeId);
    final preset = LlmProviderPresets.byIdOrCustom(activeId);
    final resolved = llm.resolveCredential(activeId);
    final activeModel = (resolved?.model.trim().isNotEmpty == true)
        ? resolved!.model.trim()
        : preset.defaultModel;
    final statusText = isConfigured
        ? '${preset.displayName} · $activeModel'
        : '未配置，点击设置';

    return _section(
      context,
      title: 'AI 服务',
      children: [
        InkWell(
          key: const Key('config_ai_service_entry'),
          onTap: () => context.push('/config/ai'),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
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
                    Icons.auto_awesome_outlined,
                    color: t.iconPlateAccentFg,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'AI 服务与模型',
                        style: TextStyle(
                          color: t.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: isConfigured ? t.success : t.textMuted,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              statusText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: t.textSecondary,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  color: t.textMuted,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _section(
    BuildContext context, {
    required String title,
    required List<Widget> children,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FilmlySectionHeader(title: title),
        FilmlyCard(
          radius: 18,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children,
          ),
        ),
      ],
    );
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    Key? fieldKey,
    String? hint,
    bool obscure = false,
    VoidCallback? onToggleObscure,
    int maxLines = 1,
  }) {
    final t = context.filmly;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: FilmlyTextField(
        fieldKey: fieldKey,
        label: label,
        controller: controller,
        hintText: hint,
        obscureText: obscure,
        maxLines: maxLines,
        trailing: onToggleObscure == null
            ? null
            : IconButton(
                icon: Icon(
                  obscure
                      ? Icons.visibility_rounded
                      : Icons.visibility_off_rounded,
                  color: t.textMuted,
                  size: 19,
                ),
                onPressed: onToggleObscure,
              ),
      ),
    );
  }

  Widget _toggleRow(
    BuildContext context, {
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return FilmlySwitchTile(
      title: title,
      subtitle: subtitle,
      value: value,
      onChanged: onChanged,
      padding: const EdgeInsets.only(bottom: 14),
    );
  }

  Widget _actionRow(
    BuildContext context, {
    required String title,
    required String subtitle,
    required bool busy,
    required String buttonLabel,
    required VoidCallback onTap,
  }) {
    final t = context.filmly;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: t.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                style: TextStyle(
                  color: t.textMuted,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        FilmlyButton(
          label: busy ? '清除中…' : buttonLabel,
          loading: busy,
          onTap: busy ? null : onTap,
        ),
      ],
    );
  }
}
