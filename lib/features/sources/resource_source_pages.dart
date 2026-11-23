import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../data/models/app_config.dart';
import '../../data/models/resource_source.dart';
import '../../providers/data_providers.dart';
import '../../widgets/filmly_design.dart';

/// The source picker deliberately separates available integrations from the
/// saved sources shown on [SourcesPage]. It gives mobile users the same clear
/// grouped flow as the reference app, while desktop keeps the form centered.
class AddResourceSourcePage extends StatelessWidget {
  const AddResourceSourcePage({super.key});

  void _back(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/sources');
    }
  }

  void _openEditor(BuildContext context, ResourceSourceType type) {
    context.push(
      Uri(
        path: '/sources/edit',
        queryParameters: {'type': type.name},
      ).toString(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    return Scaffold(
      backgroundColor: t.canvas,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                hPad,
                isMobile ? 14 : 28,
                hPad,
                40,
              ),
              children: [
                _PageHeader(title: '添加新文件源', onBack: () => _back(context)),
                const SizedBox(height: 24),
                _SourceSection(
                  title: '本地存储',
                  children: [
                    _SourceOptionTile(
                      icon: Icons.folder_copy_rounded,
                      title: '本地目录',
                      subtitle: '浏览设备或电脑上的文件夹',
                      onTap: () => context.push('/sources/local'),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                _SourceSection(
                  title: '网络存储',
                  children: [
                    _SourceOptionTile(
                      key: const Key('source_card_webdav'),
                      icon: Icons.cloud_queue_rounded,
                      title: 'WebDAV',
                      subtitle: '连接 WebDAV 服务或 NAS',
                      onTap: () =>
                          _openEditor(context, ResourceSourceType.webdav),
                    ),
                    _SourceOptionTile(
                      key: const Key('source_card_smb'),
                      icon: Icons.storage_rounded,
                      title: 'SMB',
                      subtitle: '连接局域网共享文件夹',
                      onTap: () => _openEditor(context, ResourceSourceType.smb),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                _SourceSection(
                  title: '媒体服务器',
                  children: [
                    _SourceOptionTile(
                      key: const Key('source_card_emby'),
                      icon: Icons.ondemand_video_rounded,
                      title: 'Emby',
                      subtitle: '同步媒体服务器中的影片',
                      onTap: () =>
                          _openEditor(context, ResourceSourceType.emby),
                    ),
                    _SourceOptionTile(
                      key: const Key('source_card_jellyfin'),
                      icon: Icons.live_tv_rounded,
                      title: 'Jellyfin',
                      subtitle: '兼容 Jellyfin 服务',
                      onTap: () =>
                          _openEditor(context, ResourceSourceType.jellyfin),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                _SourceSection(
                  title: '云盘（即将支持）',
                  children: [
                    for (final name in const [
                      '阿里云盘',
                      '百度网盘',
                      '115 网盘',
                      '123 云盘',
                      '天翼云盘',
                    ])
                      _SourceOptionTile(
                        icon: Icons.cloud_rounded,
                        title: name,
                        badge: '即将支持',
                        enabled: false,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared editor for the connection types that use the same small set of
/// fields. The browser pages remain the actual connection/test surface; this
/// page only persists a source so it can be reused from either platform.
class ResourceSourceEditorPage extends ConsumerStatefulWidget {
  const ResourceSourceEditorPage({
    super.key,
    required this.type,
    this.sourceId,
  });

  final ResourceSourceType type;
  final String? sourceId;

  @override
  ConsumerState<ResourceSourceEditorPage> createState() =>
      _ResourceSourceEditorPageState();
}

class _ResourceSourceEditorPageState
    extends ConsumerState<ResourceSourceEditorPage> {
  final _nameCtrl = TextEditingController();
  final _endpointCtrl = TextEditingController();
  final _portCtrl = TextEditingController();
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _pathCtrl = TextEditingController();

  String _protocol = 'https';
  bool _prefilled = false;
  bool _saving = false;
  bool _obscure = true;
  String? _error;

  bool get _isWebDav => widget.type == ResourceSourceType.webdav;
  bool get _isNetwork => _isWebDav || widget.type == ResourceSourceType.smb;
  bool get _isServer =>
      widget.type == ResourceSourceType.emby ||
      widget.type == ResourceSourceType.jellyfin;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _endpointCtrl.dispose();
    _portCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _pathCtrl.dispose();
    super.dispose();
  }

  ResourceSource? _sourceFromConfig(AppConfig config) {
    final sourceId = widget.sourceId;
    if (sourceId == null) return null;
    for (final source in config.resourceSources) {
      if (source.id == sourceId) return source;
    }
    return null;
  }

  void _prefill(AppConfig config) {
    if (_prefilled) return;
    _prefilled = true;
    final source = _sourceFromConfig(config);
    if (source != null) {
      _nameCtrl.text = source.name;
      _endpointCtrl.text = source.endpoint;
      _portCtrl.text = source.port;
      _userCtrl.text = source.username;
      _passCtrl.text = source.password;
      _pathCtrl.text = source.path == '/' ? '' : source.path;
      _protocol = source.protocol.isEmpty ? 'https' : source.protocol;
      return;
    }

    _nameCtrl.text = widget.type.label == 'SMB'
        ? '我的 SMB'
        : '我的 ${widget.type.label}';
    if (_isWebDav) {
      _protocol = 'http';
      _portCtrl.text = '80';
      _endpointCtrl.text = config.webdavUrl;
      _userCtrl.text = config.webdavUsername;
      _passCtrl.text = config.webdavPassword;
    } else if (widget.type == ResourceSourceType.smb) {
      _portCtrl.text = '445';
      _endpointCtrl.text = config.smbHost;
      _userCtrl.text = config.smbUsername;
      _passCtrl.text = config.smbPassword;
      _pathCtrl.text = config.smbShare;
    } else {
      _endpointCtrl.text = config.embyUrl;
      _userCtrl.text = config.embyUsername;
      _passCtrl.text = config.embyPassword;
    }
  }

  Future<void> _smartPaste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text == null || text.isEmpty) return;
    final uri = Uri.tryParse(text);
    setState(() {
      if (_isWebDav && uri != null && uri.hasScheme) {
        _protocol = uri.scheme;
        _endpointCtrl.text = uri.host.isEmpty ? text : uri.host;
        if (uri.hasPort) _portCtrl.text = uri.port.toString();
        _pathCtrl.text = uri.path == '/' ? '' : uri.path;
      } else {
        _endpointCtrl.text = text;
      }
    });
  }

  String _webDavUrl() {
    var value = _endpointCtrl.text.trim();
    if (value.isEmpty) return '';
    if (!value.contains('://')) value = '$_protocol://$value';
    final uri = Uri.tryParse(value);
    if (uri == null) return value;
    final port = int.tryParse(_portCtrl.text.trim());
    var next = uri;
    if (port != null && port > 0 && !uri.hasPort) {
      next = next.replace(port: port);
    }
    final path = _pathCtrl.text.trim();
    if (path.isNotEmpty && path != '/' && next.path == '/') {
      next = next.replace(path: path.startsWith('/') ? path : '/$path');
    }
    return next.toString();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    final endpoint = _isWebDav ? _webDavUrl() : _endpointCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请输入文件源名称');
      return;
    }
    if (endpoint.isEmpty) {
      setState(() => _error = '请输入地址');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final config = await ref.read(configProvider.future);
      final existing = _sourceFromConfig(config);
      final source = ResourceSource(
        id: existing?.id ?? ResourceSource.newId(widget.type),
        name: name,
        type: widget.type,
        endpoint: endpoint,
        protocol: _isWebDav ? _protocol : 'https',
        port: _portCtrl.text.trim(),
        username: _userCtrl.text.trim(),
        password: _passCtrl.text,
        path: _pathCtrl.text.trim().isEmpty ? '/' : _pathCtrl.text.trim(),
        importedPaths: existing?.importedPaths ?? const [],
      );
      final sources = [...config.resourceSources];
      final index = sources.indexWhere((item) => item.id == source.id);
      if (index >= 0) {
        sources[index] = source;
      } else {
        sources.add(source);
      }

      var next = config.copyWith(resourceSources: sources);
      if (_isWebDav) {
        next = next.copyWith(
          webdavUrl: endpoint,
          webdavUsername: source.username,
          webdavPassword: source.password,
        );
      } else if (widget.type == ResourceSourceType.smb) {
        next = next.copyWith(
          smbHost: source.endpoint,
          smbUsername: source.username.isEmpty ? 'guest' : source.username,
          smbPassword: source.password,
          smbShare: source.path == '/' ? '' : source.path,
        );
      } else {
        next = next.copyWith(
          embyUrl: endpoint,
          embyUsername: source.username,
          embyPassword: source.password,
        );
      }
      await ref.read(configProvider.notifier).save(next);
      if (!mounted) return;
      context.go('/sources');
    } catch (e) {
      if (mounted) setState(() => _error = '保存失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _back() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/sources/add');
    }
  }

  @override
  Widget build(BuildContext context) {
    final configAsync = ref.watch(configProvider);
    if (configAsync.hasValue) _prefill(configAsync.value!);
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    final isEditing = widget.sourceId != null;
    final title = isEditing
        ? '编辑 ${widget.type.label}'
        : '添加 ${widget.type.label}';
    final t = context.filmly;
    return Scaffold(
      backgroundColor: t.canvas,
      body: SafeArea(
        child: configAsync.when(
          loading: () => const Center(child: FilmlyLoadingIndicator()),
          error: (error, _) => Center(child: Text('加载配置失败：$error')),
          data: (_) => Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                physics: const BouncingScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  hPad,
                  isMobile ? 14 : 28,
                  hPad,
                  36,
                ),
                children: [
                  _PageHeader(title: title, onBack: _back),
                  const SizedBox(height: 24),
                  _editorCard(t),
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    Text(
                      _error!,
                      style: TextStyle(color: t.danger, fontSize: 13),
                    ),
                  ],
                  const SizedBox(height: 24),
                  FilmlyButton(
                    key: const Key('resource_source_save_button'),
                    label: _saving ? '保存中…' : (isEditing ? '保存修改' : '确认添加'),
                    icon: Icons.check_rounded,
                    variant: FilmlyButtonVariant.accent,
                    loading: _saving,
                    expanded: true,
                    onTap: _saving ? null : _save,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _editorCard(FilmlyThemeTokens t) {
    return FilmlyCard(
      radius: 18,
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 20),
      child: Column(
        children: [
          _ResourceField(
            key: const Key('resource_source_name_input'),
            label: '名称',
            controller: _nameCtrl,
            hint: '例如：我的 NAS',
          ),
          if (_isWebDav) ...[const SizedBox(height: 14), _protocolField(t)],
          const SizedBox(height: 14),
          _ResourceField(
            key: ValueKey(
              _isWebDav ? 'webdav_address_input' : 'smb_host_input',
            ),
            label: '地址',
            controller: _endpointCtrl,
            hint: _isWebDav ? '请输入 IP 或域名' : '请输入 NAS IP 或域名',
          ),
            if (_isWebDav || _isNetwork) ...[
              const SizedBox(height: 14),
              _ResourceField(
                key: ValueKey(
                  _isWebDav ? 'webdav_port_input' : 'smb_port_input',
                ),
                label: '端口',
                controller: _portCtrl,
                hint: _isWebDav ? '80' : '445',
                keyboardType: TextInputType.number,
              ),
            ],
            if (_isNetwork || _isServer) ...[
              const SizedBox(height: 14),
              _ResourceField(label: '用户名', controller: _userCtrl, hint: '选填'),
              const SizedBox(height: 14),
              _ResourceField(
                label: '密码',
                controller: _passCtrl,
                hint: '选填',
                obscureText: _obscure,
                suffixIcon: IconButton(
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 19,
                    color: t.textMuted,
                  ),
                ),
              ),
            ],
            if (_isNetwork) ...[
              const SizedBox(height: 14),
              _ResourceField(
                key: const Key('resource_source_path_input'),
                label: '路径',
                controller: _pathCtrl,
                hint: _isWebDav ? '选填，例如：/dav' : '选填，例如：/media',
              ),
            ],
            if (_isNetwork) ...[
              const SizedBox(height: 16),
              FilmlyButton(
                label: '智能粘贴',
                icon: Icons.content_paste_rounded,
                variant: FilmlyButtonVariant.ghost,
                height: 36,
                onTap: _smartPaste,
              ),
            ],
          ],
        ),
      );
  }

  Widget _protocolField(FilmlyThemeTokens t) {
    if (PlatformCapabilities.isIOS) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 8),
            child: Text(
              '协议',
              style: TextStyle(
                color: t.textSecondary,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          FilmlySegmentedControl<String>(
            options: const [
              FilmlySegmentOption(value: 'http', label: 'HTTP'),
              FilmlySegmentOption(value: 'https', label: 'HTTPS'),
            ],
            value: _protocol,
            onChanged: (value) => setState(() => _protocol = value),
          ),
        ],
      );
    }
    return InputDecorator(
      decoration: _inputDecoration(t, '协议'),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _protocol,
          isExpanded: true,
          dropdownColor: t.surface2,
          style: TextStyle(color: t.textPrimary, fontSize: 15),
          items: const [
            DropdownMenuItem(value: 'http', child: Text('HTTP')),
            DropdownMenuItem(value: 'https', child: Text('HTTPS')),
          ],
          onChanged: (value) {
            if (value != null) setState(() => _protocol = value);
          },
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(FilmlyThemeTokens t, String label) =>
      InputDecoration(
        labelText: label,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        labelStyle: TextStyle(
          color: t.textSecondary,
          fontSize: 13,
        ),
        filled: true,
        fillColor: t.surface2,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(
            color: t.borderSubtle,
            width: FilmlyThemeTokens.borderWidth,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(
            color: t.borderSubtle,
            width: FilmlyThemeTokens.borderWidth,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: t.accent, width: 1.2),
        ),
        contentPadding: const EdgeInsets.fromLTRB(14, 19, 14, 12),
      );
}

class _PageHeader extends StatelessWidget {
  const _PageHeader({required this.title, required this.onBack});

  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final isMobile = PlatformCapabilities.isMobile;
    return Row(
      children: [
        FilmlyCircleButton(
          key: const Key('resource_page_back_button'),
          icon: Icons.chevron_left_rounded,
          size: isMobile ? 42 : 40,
          onTap: onBack,
        ),
        Expanded(
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: t.textPrimary,
              fontSize: isMobile ? 22 : 20,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
            ),
          ),
        ),
        SizedBox(width: isMobile ? 42 : 40),
      ],
    );
  }
}

class _SourceSection extends StatelessWidget {
  const _SourceSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FilmlySectionHeader(title: title),
        FilmlySection(
          radius: 18,
          dividerIndent: 72,
          children: children,
        ),
      ],
    );
  }
}

class _SourceOptionTile extends StatelessWidget {
  const _SourceOptionTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.badge,
    this.onTap,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? badge;
  final VoidCallback? onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final active = enabled && onTap != null;
    final tile = InkWell(
      onTap: active ? onTap : null,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 13, 14, 13),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: t.iconPlateBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: t.borderSubtle,
                  width: FilmlyThemeTokens.borderWidth,
                ),
              ),
              child: Icon(icon, color: t.iconPlateFg, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: t.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (badge != null) ...[
                        const SizedBox(width: 8),
                        FilmlyBadge(label: badge!, accent: true),
                      ],
                    ],
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        color: t.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Icon(
              active
                  ? Icons.chevron_right_rounded
                  : Icons.lock_outline_rounded,
              color: t.textMuted,
              size: 21,
            ),
          ],
        ),
      ),
    );
    if (enabled) return tile;
    return Opacity(opacity: 0.65, child: tile);
  }
}

class _ResourceField extends StatelessWidget {
  const _ResourceField({
    super.key,
    required this.label,
    required this.controller,
    required this.hint,
    this.obscureText = false,
    this.keyboardType,
    this.suffixIcon,
  });

  final String label;
  final TextEditingController controller;
  final String hint;
  final bool obscureText;
  final TextInputType? keyboardType;
  final Widget? suffixIcon;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    return TextField(
      controller: controller,
      obscureText: obscureText,
      keyboardType: keyboardType,
      style: TextStyle(color: t.textPrimary, fontSize: 15),
      cursorColor: t.accent,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        labelStyle: TextStyle(
          color: t.textSecondary,
          fontSize: 13,
        ),
        hintStyle: TextStyle(
          color: t.textMuted,
          fontSize: 15,
        ),
        filled: true,
        fillColor: t.surface2,
        suffixIcon: suffixIcon,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(
            color: t.borderSubtle,
            width: FilmlyThemeTokens.borderWidth,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(
            color: t.borderSubtle,
            width: FilmlyThemeTokens.borderWidth,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: t.accent, width: 1.2),
        ),
        contentPadding: const EdgeInsets.fromLTRB(14, 19, 14, 12),
      ),
    );
  }
}
