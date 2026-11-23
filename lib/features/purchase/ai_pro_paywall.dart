import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../services/purchase/pro_entitlement_service.dart';
import '../../widgets/filmly_design.dart';

/// Filmly AI Pro 一次性买断付费墙弹窗：
/// 采用暗夜影院 / 暖纸杂志双主题语义组件，突出品牌权益与一键买断操作。
class AiProPaywallSheet extends ConsumerStatefulWidget {
  const AiProPaywallSheet({super.key, this.isDialog = false});

  final bool isDialog;

  /// 打开 AI Pro 付费墙；若已解锁则直接返回 `true`，否则返回用户在弹窗关闭前是否完成解锁。
  static Future<bool> show(BuildContext context) async {
    final container = ProviderScope.containerOf(context, listen: false);
    if (container.read(proEntitlementProvider).isUnlocked) {
      return true;
    }

    final useDialog =
        !PlatformCapabilities.isMobile &&
        MediaQuery.sizeOf(context).width >= 640;
    final barrier = Colors.black.withValues(
      alpha: context.filmly.isDark ? 0.62 : 0.38,
    );

    final bool? result;
    if (useDialog) {
      result = await showDialog<bool>(
        context: context,
        useRootNavigator: true,
        barrierDismissible: true,
        barrierColor: barrier,
        builder: (_) => Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 24,
            vertical: 28,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: const AiProPaywallSheet(isDialog: true),
          ),
        ),
      );
    } else {
      result = await showModalBottomSheet<bool>(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        barrierColor: barrier,
        builder: (_) => const AiProPaywallSheet(isDialog: false),
      );
    }
    return result ?? false;
  }

  @override
  ConsumerState<AiProPaywallSheet> createState() => _AiProPaywallSheetState();
}

class _AiProPaywallSheetState extends ConsumerState<AiProPaywallSheet> {
  bool _didAutoPop = false;

  @override
  Widget build(BuildContext context) {
    // 一旦购买或恢复成功解锁，自动关闭弹窗并向调用方返回 true。
    ref.listen<ProEntitlementState>(proEntitlementProvider, (previous, next) {
      if (next.isUnlocked && !_didAutoPop) {
        _didAutoPop = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && Navigator.of(context).canPop()) {
            Navigator.of(context).pop(true);
          }
        });
      }
    });

    final card = _AiProPaywallCard(
      key: const Key('ai_pro_paywall_sheet'),
      isSheet: !widget.isDialog,
      showCloseButton: true,
      onClose: () => Navigator.of(context).maybePop(false),
    );

    if (widget.isDialog) {
      return SingleChildScrollView(child: card);
    }

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: card,
      ),
    );
  }
}

/// 路由直接访问 `/agent` 时的整页 AI Pro 门控视图。
class AiProGateView extends StatelessWidget {
  const AiProGateView({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('ai_pro_gate_view'),
      backgroundColor: context.filmly.canvas,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: const _AiProPaywallCard(
                isSheet: false,
                showCloseButton: false,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 开发者调试区段：仅在 `kDevUnlockBuild == true` 时挂载于设置页，用于模拟未购买测试付费墙。
class DeveloperPurchaseDebugSection extends ConsumerWidget {
  const DeveloperPurchaseDebugSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.filmly;
    final devEnabled =
        ref.watch(developerUnlockEnabledProvider) || kDevUnlockBuild;
    if (!devEnabled) return const SizedBox.shrink();

    final entitlement = ref.watch(proEntitlementProvider);
    final notifier = ref.read(proEntitlementProvider.notifier);

    return FilmlyCard(
      radius: 16,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '开发者：AI Pro 内购调试',
                  style: TextStyle(
                    color: t.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const FilmlyBadge(label: 'DEBUG 解锁构建', accent: true),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '当前为 Debug / 开发者解锁构建，默认可直接体验全部 AI 功能；上传 TestFlight 与 App Store 的 Release 构建将强制走真实 StoreKit 买断验证。',
            style: TextStyle(
              color: t.textSecondary,
              fontSize: 12.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 10),
          Divider(height: 1, thickness: 0.5, color: t.divider),
          FilmlySwitchTile(
            key: const Key('dev_simulate_locked_switch'),
            title: '开发者：模拟未购买（测试付费墙）',
            subtitle: entitlement.simulateLocked
                ? '已开启模拟锁住 · 商店报价 ${entitlement.localizedPrice}'
                : '当前处于开发者默认已解锁 · 商店报价 ${entitlement.localizedPrice}',
            value: entitlement.simulateLocked,
            onChanged: notifier.setSimulateLocked,
            padding: const EdgeInsets.symmetric(vertical: 10),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: FilmlyButton(
              key: const Key('dev_preview_paywall_button'),
              label: '立即预览付费墙',
              variant: FilmlyButtonVariant.ghost,
              foregroundColor: t.accent,
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              onTap: () {
                if (!entitlement.simulateLocked) {
                  notifier.setSimulateLocked(true);
                }
                AiProPaywallSheet.show(context);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _AiProPaywallCard extends ConsumerWidget {
  const _AiProPaywallCard({
    super.key,
    required this.isSheet,
    required this.showCloseButton,
    this.onClose,
  });

  final bool isSheet;
  final bool showCloseButton;
  final VoidCallback? onClose;

  static const _features = <({String title, String detail})>[
    (
      title: '多模型自由切换',
      detail: '支持 Gemini、OpenAI、Anthropic、DeepSeek、通义千问及 Ollama 本地服务',
    ),
    (
      title: '自然语言找片与库体检',
      detail: '一句话定位对白场景，自动识别重复文件与缺失海报元数据',
    ),
    (
      title: '安全审批整理',
      detail: '智能合集、命名整理与字幕生成先预览后执行，每一步均可回溯',
    ),
    (
      title: 'AI 字幕伴看',
      detail: '观影过程中随时提问剧情脉络与台词背景，秒级跳转对应片段',
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.filmly;
    final entitlement = ref.watch(proEntitlementProvider);
    final notifier = ref.read(proEntitlementProvider.notifier);

    final isBusy =
        entitlement.status == ProEntitlementStatus.purchasing ||
        entitlement.status == ProEntitlementStatus.pending;
    final isLoadingPrice = entitlement.status == ProEntitlementStatus.loading;
    final isPending = entitlement.status == ProEntitlementStatus.pending;
    final hasError =
        entitlement.status == ProEntitlementStatus.error ||
        (entitlement.errorMessage?.trim().isNotEmpty == true);

    final borderRadius = isSheet
        ? const BorderRadius.vertical(top: Radius.circular(24))
        : BorderRadius.circular(22);

    return Container(
      decoration: BoxDecoration(
        color: t.surface1,
        borderRadius: borderRadius,
        border: isSheet
            ? Border(
                top: BorderSide(
                  color: t.borderSubtle,
                  width: FilmlyThemeTokens.borderWidth,
                ),
              )
            : Border.all(
                color: t.borderSubtle,
                width: FilmlyThemeTokens.borderWidth,
              ),
        boxShadow: t.floatingShadow,
      ),
      padding: EdgeInsets.fromLTRB(22, isSheet ? 12 : 22, 22, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isSheet)
            Center(
              child: Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: t.surface3,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          Row(
            children: [
              const FilmlyBadge(
                label: 'FILMLY AI PRO',
                accent: true,
                icon: Icons.auto_awesome_outlined,
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              ),
              const Spacer(),
              if (showCloseButton)
                FilmlyCircleButton(
                  key: const Key('paywall_close_button'),
                  icon: Icons.close_rounded,
                  size: 32,
                  iconSize: 17,
                  circle: true,
                  onTap: onClose,
                ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            entitlement.productTitle,
            style: TextStyle(
              color: t.textPrimary,
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '一次买断，永久解锁全端 AI 智能能力，无订阅焦虑',
            style: TextStyle(
              color: t.textSecondary,
              fontSize: 13.5,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: t.insetDecoration(radius: 14),
            child: Column(
              children: [
                for (var i = 0; i < _features.length; i++) ...[
                  if (i > 0) const SizedBox(height: 11),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 20,
                        height: 20,
                        margin: const EdgeInsets.only(top: 1),
                        decoration: BoxDecoration(
                          color: t.iconPlateAccentBg,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Icon(
                          Icons.check_rounded,
                          size: 13.5,
                          color: t.iconPlateAccentFg,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _features[i].title,
                              style: TextStyle(
                                color: t.textPrimary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _features[i].detail,
                              style: TextStyle(
                                color: t.textSecondary,
                                fontSize: 12,
                                height: 1.38,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: t.insetDecoration(radius: 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '一次性买断 · 永久使用',
                        style: TextStyle(
                          color: t.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '支持同 Apple ID 设备恢复购买',
                        style: TextStyle(
                          color: t.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isLoadingPrice)
                  Container(
                    key: const Key('paywall_price_skeleton'),
                    width: 44,
                    height: 22,
                    margin: const EdgeInsets.only(right: 6),
                    decoration: BoxDecoration(
                      color: t.surface3,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                Text(
                  entitlement.localizedPrice,
                  key: const Key('paywall_price_text'),
                  style: TextStyle(
                    color: t.textPrimary,
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          if (isPending) ...[
            const SizedBox(height: 12),
            Container(
              key: const Key('paywall_pending_banner'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: t.accentSoft,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  FilmlyLoadingIndicator(radius: 7, color: t.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '购买请求已提交，正在等待家长控制或 App Store 确认，通过后将自动解锁。',
                      style: TextStyle(
                        color: t.accent,
                        fontSize: 12,
                        height: 1.38,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else if (hasError) ...[
            const SizedBox(height: 12),
            Container(
              key: const Key('paywall_error_banner'),
              padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
              decoration: BoxDecoration(
                color: t.dangerSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: t.danger.withValues(alpha: 0.35),
                  width: FilmlyThemeTokens.borderWidth,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: t.danger,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      entitlement.errorMessage ?? '购买未能完成，请稍后重试',
                      style: TextStyle(
                        color: t.danger,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ),
                  FilmlyButton(
                    key: const Key('paywall_retry_button'),
                    label: '重试',
                    variant: FilmlyButtonVariant.ghost,
                    foregroundColor: t.accent,
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    onTap: isBusy
                        ? null
                        : () {
                            if (entitlement.storeAvailable) {
                              notifier.purchase();
                            } else {
                              notifier.refreshProduct();
                            }
                          },
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          FilmlyButton(
            key: const Key('paywall_purchase_button'),
            label: switch (entitlement.status) {
              ProEntitlementStatus.purchasing => '正在确认购买…',
              ProEntitlementStatus.pending => '等待 App Store 确认…',
              _ => '立即解锁（一次性买断）',
            },
            variant: FilmlyButtonVariant.primary,
            height: 48,
            radius: 13,
            expanded: true,
            loading: entitlement.status == ProEntitlementStatus.purchasing,
            onTap: isBusy ? null : () => notifier.purchase(),
          ),
          const SizedBox(height: 8),
          Center(
            child: FilmlyButton(
              key: const Key('paywall_restore_button'),
              label: '恢复购买',
              variant: FilmlyButtonVariant.ghost,
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              onTap: isBusy ? null : () => notifier.restore(),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '自带 API Key 直连模型服务商，Filmly 不收集你的聊天或媒体库数据',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: t.textMuted,
              fontSize: 11.5,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}
