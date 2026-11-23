import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:open_filmly/core/router/app_router.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:open_filmly/data/models/app_config.dart';
import 'package:open_filmly/data/models/library_shelf.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/data/repositories/episode_repository.dart';
import 'package:open_filmly/data/repositories/media_repository.dart';
import 'package:open_filmly/features/config/ai_provider_settings_page.dart';
import 'package:open_filmly/features/home/home_page.dart';
import 'package:open_filmly/features/home/me_page.dart';
import 'package:open_filmly/features/intelligence/media_agent_page.dart';
import 'package:open_filmly/features/player/player_page.dart';
import 'package:open_filmly/features/purchase/ai_pro_paywall.dart';
import 'package:open_filmly/providers/data_providers.dart';
import 'package:open_filmly/providers/intelligence_providers.dart';
import 'package:open_filmly/services/library/library_auto_scan_service.dart';
import 'package:open_filmly/services/library/library_metadata_sync_service.dart';
import 'package:open_filmly/services/library/library_scanner_service.dart';
import 'package:open_filmly/services/llm/llm_client.dart';
import 'package:open_filmly/services/llm/llm_settings.dart';
import 'package:open_filmly/services/metadata/intelligent_name_recognizer.dart';
import 'package:open_filmly/services/metadata/tmdb_metadata_service.dart';
import 'package:open_filmly/services/purchase/pro_entitlement_service.dart';

/// 用于单测的可控假内购网关，避免调用原生 StoreKit 通道。
class _FakeInAppPurchaseGateway implements InAppPurchaseGateway {
  _FakeInAppPurchaseGateway({
    this.available = true,
    List<ProductDetails>? products,
    this.queryError,
    this.onRestore,
  }) : products = products ??
            [
              ProductDetails(
                id: kAiProProductId,
                title: 'Filmly AI Pro',
                description: '一次性买断 AI 功能',
                price: '¥18.00',
                rawPrice: 18.0,
                currencyCode: 'CNY',
                currencySymbol: '¥',
              ),
            ];

  bool available;
  List<ProductDetails> products;
  IAPError? queryError;
  bool buyResult = true;
  Object? buyError;
  Object? restoreError;
  Future<void> Function(_FakeInAppPurchaseGateway gateway)? onRestore;

  final StreamController<List<PurchaseDetails>> _controller =
      StreamController<List<PurchaseDetails>>.broadcast();
  final List<PurchaseDetails> completedPurchases = [];
  int buyCallCount = 0;
  int restoreCallCount = 0;

  void emit(PurchaseDetails purchase) {
    _controller.add([purchase]);
  }

  Future<void> dispose() => _controller.close();

  @override
  Stream<List<PurchaseDetails>> get purchaseStream => _controller.stream;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<ProductDetailsResponse> queryProductDetails(
    Set<String> identifiers,
  ) async {
    final matched = products
        .where((item) => identifiers.contains(item.id))
        .toList(growable: false);
    final matchedIds = matched.map((item) => item.id).toSet();
    final notFound = identifiers
        .where((id) => !matchedIds.contains(id))
        .toList(growable: false);
    return ProductDetailsResponse(
      productDetails: matched,
      notFoundIDs: notFound,
      error: queryError,
    );
  }

  @override
  Future<bool> buyNonConsumable({required PurchaseParam purchaseParam}) async {
    buyCallCount++;
    if (buyError != null) {
      throw buyError!;
    }
    return buyResult;
  }

  @override
  Future<void> restorePurchases({String? applicationUserName}) async {
    restoreCallCount++;
    if (restoreError != null) {
      throw restoreError!;
    }
    if (onRestore != null) {
      await onRestore!(this);
    }
  }

  @override
  Future<void> completePurchase(PurchaseDetails purchase) async {
    completedPurchases.add(purchase);
  }
}

/// 内存态本地解锁缓存假实现。
class _MemoryProEntitlementCache implements ProEntitlementCache {
  _MemoryProEntitlementCache({this.unlocked = false});

  bool unlocked;

  @override
  Future<bool> readUnlocked() async => unlocked;

  @override
  Future<void> writeUnlocked(bool value) async {
    unlocked = value;
  }
}

PurchaseDetails _makePurchase({
  String productId = kAiProProductId,
  String? purchaseId = 'tx-1001',
  required PurchaseStatus status,
  IAPError? error,
  bool pendingComplete = true,
}) {
  final details = PurchaseDetails(
    purchaseID: purchaseId,
    productID: productId,
    verificationData: PurchaseVerificationData(
      localVerificationData: 'local',
      serverVerificationData: 'server',
      source: 'app_store',
    ),
    transactionDate: '1700000000000',
    status: status,
  );
  details.error = error;
  details.pendingCompletePurchase = pendingComplete;
  return details;
}

void main() {
  group('ProEntitlementNotifier 状态机', () {
    test(
      '完整覆盖 loading -> locked -> purchasing -> pending -> unlocked 状态流转',
      () async {
        final gateway = _FakeInAppPurchaseGateway();
        final cache = _MemoryProEntitlementCache();
        addTearDown(gateway.dispose);

        final container = ProviderContainer(
          overrides: [
            developerUnlockEnabledProvider.overrideWithValue(false),
            inAppPurchaseGatewayProvider.overrideWithValue(gateway),
            proEntitlementCacheProvider.overrideWithValue(cache),
          ],
        );
        addTearDown(container.dispose);

        final statuses = <ProEntitlementStatus>[];
        final sub = container.listen(proEntitlementProvider, (prev, next) {
          statuses.add(next.status);
        }, fireImmediately: true);
        addTearDown(sub.close);

        // 初始处于 loading，等待异步初始化进入 locked 且拉取商店本地化价格
        expect(statuses.first, ProEntitlementStatus.loading);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        var current = container.read(proEntitlementProvider);
        expect(current.status, ProEntitlementStatus.locked);
        expect(current.isUnlocked, isFalse);
        expect(current.storeAvailable, isTrue);
        expect(current.localizedPrice, '¥18.00');

        // 发起购买进入 purchasing
        final notifier = container.read(proEntitlementProvider.notifier);
        await notifier.purchase();
        expect(gateway.buyCallCount, 1);
        expect(
          container.read(proEntitlementProvider).status,
          ProEntitlementStatus.purchasing,
        );

        // StoreKit 回调 pending（例如家长审批 Ask to Buy）
        gateway.emit(
          _makePurchase(status: PurchaseStatus.pending, pendingComplete: false),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        current = container.read(proEntitlementProvider);
        expect(current.status, ProEntitlementStatus.pending);
        expect(current.isUnlocked, isFalse);

        // StoreKit 回调 purchased -> 完成交易、写入持久化缓存并解锁
        gateway.emit(_makePurchase(status: PurchaseStatus.purchased));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        current = container.read(proEntitlementProvider);
        expect(current.status, ProEntitlementStatus.unlocked);
        expect(current.isUnlocked, isTrue);
        expect(gateway.completedPurchases, hasLength(1));
        expect(cache.unlocked, isTrue);
        expect(
          statuses,
          containsAllInOrder([
            ProEntitlementStatus.loading,
            ProEntitlementStatus.locked,
            ProEntitlementStatus.purchasing,
            ProEntitlementStatus.pending,
            ProEntitlementStatus.unlocked,
          ]),
        );
      },
    );

    test('忽略不匹配的商品 ID，不误解锁也不完成无关交易', () async {
      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(gateway.dispose);

      final container = ProviderContainer(
        overrides: [
          developerUnlockEnabledProvider.overrideWithValue(false),
          inAppPurchaseGatewayProvider.overrideWithValue(gateway),
          proEntitlementCacheProvider.overrideWithValue(cache),
        ],
      );
      addTearDown(container.dispose);

      container.read(proEntitlementProvider);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      gateway.emit(
        _makePurchase(
          productId: 'com.example.other_product',
          status: PurchaseStatus.purchased,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final state = container.read(proEntitlementProvider);
      expect(state.isUnlocked, isFalse);
      expect(state.status, ProEntitlementStatus.locked);
      expect(gateway.completedPurchases, isEmpty);
      expect(cache.unlocked, isFalse);
    });

    test('restore 恢复已购买交易并处理无历史记录与异常恢复请求', () async {
      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(gateway.dispose);

      final container = ProviderContainer(
        overrides: [
          developerUnlockEnabledProvider.overrideWithValue(false),
          inAppPurchaseGatewayProvider.overrideWithValue(gateway),
          proEntitlementCacheProvider.overrideWithValue(cache),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(proEntitlementProvider.notifier);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 无历史购买记录时应回到 locked 并给出明确提示，而非卡在 loading
      await notifier.restore();
      expect(gateway.restoreCallCount, 1);
      var state = container.read(proEntitlementProvider);
      expect(state.status, ProEntitlementStatus.locked);
      expect(state.isUnlocked, isFalse);
      expect(state.errorMessage, contains('未检测到可恢复'));

      // 恢复接口异常时进入 error 状态
      gateway.restoreError = StateError('restore network error');
      await notifier.restore();
      state = container.read(proEntitlementProvider);
      expect(state.status, ProEntitlementStatus.error);
      expect(state.errorMessage, contains('restore network error'));

      // 恢复正常且存在可恢复记录时解锁并持久化
      gateway.restoreError = null;
      gateway.onRestore = (g) async {
        g.emit(_makePurchase(status: PurchaseStatus.restored));
      };
      await notifier.restore();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      state = container.read(proEntitlementProvider);
      expect(state.status, ProEntitlementStatus.unlocked);
      expect(state.isUnlocked, isTrue);
      expect(gateway.completedPurchases, hasLength(1));
      expect(cache.unlocked, isTrue);
    });

    test('正确处理商品查询报错、发起购买失败/异常与用户取消状态', () async {
      final gateway = _FakeInAppPurchaseGateway(
        products: const [],
        queryError: IAPError(
          source: 'app_store',
          code: 'query_error',
          message: '商品配置拉取失败',
        ),
      );
      final cache = _MemoryProEntitlementCache();
      addTearDown(gateway.dispose);

      final container = ProviderContainer(
        overrides: [
          developerUnlockEnabledProvider.overrideWithValue(false),
          inAppPurchaseGatewayProvider.overrideWithValue(gateway),
          proEntitlementCacheProvider.overrideWithValue(cache),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(proEntitlementProvider.notifier);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      var state = container.read(proEntitlementProvider);
      expect(state.localizedPrice, '¥18');
      expect(state.errorMessage, contains('商品配置拉取失败'));

      // 刷新恢复商品列表后，测试 buyResult=false 与 buyError 异常
      gateway.queryError = null;
      gateway.products = [
        ProductDetails(
          id: kAiProProductId,
          title: 'Filmly AI Pro',
          description: '一次性买断',
          price: '¥18.00',
          rawPrice: 18.0,
          currencyCode: 'CNY',
          currencySymbol: '¥',
        ),
      ];
      await notifier.refreshProduct();
      expect(container.read(proEntitlementProvider).localizedPrice, '¥18.00');

      gateway.buyResult = false;
      await notifier.purchase();
      expect(
        container.read(proEntitlementProvider).status,
        ProEntitlementStatus.error,
      );

      gateway.buyResult = true;
      gateway.buyError = StateError('store busy');
      await notifier.purchase();
      state = container.read(proEntitlementProvider);
      expect(state.status, ProEntitlementStatus.error);
      expect(state.errorMessage, contains('store busy'));

      // StoreKit 异步流返回 error
      gateway.buyError = null;
      await notifier.purchase();
      gateway.emit(
        _makePurchase(
          status: PurchaseStatus.error,
          error: IAPError(
            source: 'app_store',
            code: 'payment_failed',
            message: '付款授权未通过',
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));

      state = container.read(proEntitlementProvider);
      expect(state.status, ProEntitlementStatus.error);
      expect(state.isUnlocked, isFalse);
      expect(state.errorMessage, contains('付款授权未通过'));

      // 用户取消购买时静默退回 locked，不展示红字报错
      await notifier.purchase();
      gateway.emit(_makePurchase(status: PurchaseStatus.canceled));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      state = container.read(proEntitlementProvider);
      expect(state.status, ProEntitlementStatus.locked);
      expect(state.errorMessage, isNull);
    });

    test('离线状态可通过本地持久化缓存恢复已解锁权益，Drift 缓存读写正常', () async {
      final gateway = _FakeInAppPurchaseGateway(available: false);
      final cache = _MemoryProEntitlementCache(unlocked: true);
      addTearDown(gateway.dispose);

      final container = ProviderContainer(
        overrides: [
          developerUnlockEnabledProvider.overrideWithValue(false),
          inAppPurchaseGatewayProvider.overrideWithValue(gateway),
          proEntitlementCacheProvider.overrideWithValue(cache),
        ],
      );
      addTearDown(container.dispose);

      container.read(proEntitlementProvider);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final state = container.read(proEntitlementProvider);
      expect(state.status, ProEntitlementStatus.unlocked);
      expect(state.isUnlocked, isTrue);
      expect(state.storeAvailable, isFalse);

      // 验证 DriftProEntitlementCache 真实 SQLite 持久化读写与清理
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final driftCache = DriftProEntitlementCache(() => db);
      expect(await driftCache.readUnlocked(), isFalse);
      await driftCache.writeUnlocked(true);
      expect(await driftCache.readUnlocked(), isTrue);
      await driftCache.writeUnlocked(false);
      expect(await driftCache.readUnlocked(), isFalse);

      // 数据库异常时优雅降级返回 false，不抛出崩溃
      final brokenCache = DriftProEntitlementCache(
        () => throw StateError('db unavailable'),
      );
      expect(await brokenCache.readUnlocked(), isFalse);
      await brokenCache.writeUnlocked(true);
    });

    test('开发者构建默认解锁且支持 setSimulateLocked(true) 模拟未购买测试付费墙', () async {
      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(gateway.dispose);

      final container = ProviderContainer(
        overrides: [
          developerUnlockEnabledProvider.overrideWithValue(true),
          inAppPurchaseGatewayProvider.overrideWithValue(gateway),
          proEntitlementCacheProvider.overrideWithValue(cache),
        ],
      );
      addTearDown(container.dispose);

      // 开发者模式首帧即解锁
      var state = container.read(proEntitlementProvider);
      expect(state.isDeveloperUnlock, isTrue);
      expect(state.isUnlocked, isTrue);
      expect(state.simulateLocked, isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(container.read(proEntitlementProvider).localizedPrice, '¥18.00');

      final notifier = container.read(proEntitlementProvider.notifier);
      notifier.setSimulateLocked(true);
      state = container.read(proEntitlementProvider);
      expect(state.simulateLocked, isTrue);
      expect(state.isUnlocked, isFalse);
      expect(state.status, ProEntitlementStatus.locked);

      notifier.setSimulateLocked(false);
      state = container.read(proEntitlementProvider);
      expect(state.simulateLocked, isFalse);
      expect(state.isUnlocked, isTrue);
      expect(state.status, ProEntitlementStatus.unlocked);
    });
  });

  group('AiProPaywallSheet、AiProGateView 与入口门控 Widget 测试', () {
    testWidgets('AiProPaywallSheet 展示卖点/价格/隐私声明，支持错误重试与购买成功返回 true', (
      tester,
    ) async {
      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(gateway.dispose);

      bool? modalResult;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            developerUnlockEnabledProvider.overrideWithValue(false),
            inAppPurchaseGatewayProvider.overrideWithValue(gateway),
            proEntitlementCacheProvider.overrideWithValue(cache),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    key: const Key('open_paywall_trigger'),
                    onPressed: () async {
                      modalResult = await AiProPaywallSheet.show(context);
                    },
                    child: const Text('打开付费墙'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('open_paywall_trigger')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsOneWidget);
      expect(find.text('多模型自由切换'), findsOneWidget);
      expect(find.text('自然语言找片与库体检'), findsOneWidget);
      expect(find.text('安全审批整理'), findsOneWidget);
      expect(find.text('AI 字幕伴看'), findsOneWidget);
      expect(find.text('¥18.00'), findsOneWidget);
      expect(
        find.text('自带 API Key 直连模型服务商，Filmly 不收集你的聊天或媒体库数据'),
        findsOneWidget,
      );

      // 触发一次购买错误，验证错误提示栏与重试按钮
      await tester.tap(find.byKey(const Key('paywall_purchase_button')));
      await tester.pump();
      gateway.emit(
        _makePurchase(
          status: PurchaseStatus.error,
          error: IAPError(
            source: 'app_store',
            code: 'network',
            message: '网络异常',
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('paywall_error_banner')), findsOneWidget);
      expect(find.byKey(const Key('paywall_retry_button')), findsOneWidget);

      // 点击重试并进入 pending -> purchased，自动关闭弹窗并返回 true
      await tester.tap(find.byKey(const Key('paywall_retry_button')));
      await tester.pump();
      gateway.emit(
        _makePurchase(status: PurchaseStatus.pending, pendingComplete: false),
      );
      await tester.pump();
      expect(find.byKey(const Key('paywall_pending_banner')), findsOneWidget);

      gateway.emit(_makePurchase(status: PurchaseStatus.purchased));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsNothing);
      expect(modalResult, isTrue);
    });

    testWidgets('macOS 宽屏以居中 Dialog 展示付费墙，关闭返回 false', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      try {
        final gateway = _FakeInAppPurchaseGateway();
        final cache = _MemoryProEntitlementCache();
        addTearDown(gateway.dispose);

        bool? modalResult;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              developerUnlockEnabledProvider.overrideWithValue(false),
              inAppPurchaseGatewayProvider.overrideWithValue(gateway),
              proEntitlementCacheProvider.overrideWithValue(cache),
            ],
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: FilledButton(
                    key: const Key('open_dialog_paywall'),
                    onPressed: () async {
                      modalResult = await AiProPaywallSheet.show(context);
                    },
                    child: const Text('打开桌面付费墙'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('open_dialog_paywall')));
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsOneWidget);

        await tester.tap(find.byKey(const Key('paywall_close_button')));
        await tester.pumpAndSettle();
        expect(modalResult, isFalse);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('AiProGateView 渲染完整整页门控并支持点击恢复购买', (tester) async {
      final gateway = _FakeInAppPurchaseGateway(
        onRestore: (g) async {
          g.emit(_makePurchase(status: PurchaseStatus.restored));
        },
      );
      final cache = _MemoryProEntitlementCache();
      addTearDown(gateway.dispose);

      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            developerUnlockEnabledProvider.overrideWithValue(false),
            inAppPurchaseGatewayProvider.overrideWithValue(gateway),
            proEntitlementCacheProvider.overrideWithValue(cache),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                container = ProviderScope.containerOf(context);
                return const AiProGateView();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('ai_pro_gate_view')), findsOneWidget);
      await tester.tap(find.byKey(const Key('paywall_restore_button')));
      await tester.pumpAndSettle();

      expect(container.read(proEntitlementProvider).isUnlocked, isTrue);
    });

    testWidgets('DeveloperPurchaseDebugSection 可切换模拟未购买状态', (tester) async {
      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(gateway.dispose);

      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            developerUnlockEnabledProvider.overrideWithValue(true),
            inAppPurchaseGatewayProvider.overrideWithValue(gateway),
            proEntitlementCacheProvider.overrideWithValue(cache),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                container = ProviderScope.containerOf(context);
                return const Scaffold(
                  body: Padding(
                    padding: EdgeInsets.all(16),
                    child: DeveloperPurchaseDebugSection(),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('开发者：模拟未购买（测试付费墙）'), findsOneWidget);
      expect(container.read(proEntitlementProvider).isUnlocked, isTrue);

      await tester.tap(find.byKey(const Key('dev_simulate_locked_switch')));
      await tester.pumpAndSettle();
      expect(container.read(proEntitlementProvider).simulateLocked, isTrue);
      expect(container.read(proEntitlementProvider).isUnlocked, isFalse);
    });

    testWidgets('MePage 展示 PRO 徽标：未解锁时弹出付费墙，解锁后再跳转 /agent', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(gateway.dispose);

      final router = GoRouter(
        initialLocation: '/me',
        routes: [
          GoRoute(
            path: '/me',
            builder: (context, state) => const Scaffold(body: MePage()),
          ),
          GoRoute(
            path: '/agent',
            builder: (context, state) => const Scaffold(
              body: Center(child: Text('AGENT_DESTINATION')),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            developerUnlockEnabledProvider.overrideWithValue(false),
            inAppPurchaseGatewayProvider.overrideWithValue(gateway),
            proEntitlementCacheProvider.overrideWithValue(cache),
            configProvider.overrideWithBuild((ref, _) async => const AppConfig()),
            libraryShelfCountsProvider.overrideWith(
              (ref) async => const <LibraryShelf, int>{},
            ),
            favoritesProvider.overrideWith((ref) async => const []),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('me_filmly_agent_pro_badge')), findsOneWidget);
      expect(find.text('PRO'), findsOneWidget);
      expect(find.text('需买断'), findsOneWidget);

      // 未解锁时点击应先弹出付费墙而不直接进 Agent
      await tester.tap(find.byKey(const Key('me_filmly_agent_entry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsOneWidget);
      expect(find.text('AGENT_DESTINATION'), findsNothing);

      // 完成买断后自动跳转至 /agent
      await tester.tap(find.byKey(const Key('paywall_purchase_button')));
      await tester.pump();
      gateway.emit(_makePurchase(status: PurchaseStatus.purchased));
      await tester.pumpAndSettle();

      expect(find.text('AGENT_DESTINATION'), findsOneWidget);
    });

    testWidgets('路由守卫：未解锁直达 /agent 与 /intelligence 渲染门控页，解锁后切至 MediaAgentPage 且 /config/ai 可访问', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final appDb = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(appDb.close);
      addTearDown(intelligence.close);
      addTearDown(gateway.dispose);

      final router = createAppRouter(initialLocation: '/intelligence');
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligence),
            developerUnlockEnabledProvider.overrideWithValue(false),
            inAppPurchaseGatewayProvider.overrideWithValue(gateway),
            proEntitlementCacheProvider.overrideWithValue(cache),
            configProvider.overrideWithBuild((ref, _) async => const AppConfig()),
            libraryCountsProvider.overrideWith(
              (ref) async => const <MediaType, int>{},
            ),
            libraryShelfCountsProvider.overrideWith(
              (ref) async => const <LibraryShelf, int>{},
            ),
            featuredMoviesProvider.overrideWith((ref) async => const []),
            featuredTvProvider.overrideWith((ref) async => const []),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      // 重定向至 /agent 后由守卫拦截为 AiProGateView
      expect(find.byKey(const Key('ai_pro_gate_view')), findsOneWidget);
      expect(find.byType(MediaAgentPage), findsNothing);

      // 完成购买后自动切入 MediaAgentPage
      await tester.tap(find.byKey(const Key('paywall_purchase_button')));
      await tester.pump();
      gateway.emit(_makePurchase(status: PurchaseStatus.purchased));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('ai_pro_gate_view')), findsNothing);
      expect(find.byType(MediaAgentPage), findsOneWidget);

      // /config/ai 路由正常渲染 AiProviderSettingsPage
      router.go('/config/ai');
      await tester.pumpAndSettle();
      expect(find.byType(AiProviderSettingsPage), findsOneWidget);
    });

    testWidgets('AppShell 侧边栏与 MediaCommandPalette 均受 AI Pro 门控', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final appDb = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(appDb.close);
      addTearDown(intelligence.close);
      addTearDown(gateway.dispose);

      final router = createAppRouter(initialLocation: '/');
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligence),
            developerUnlockEnabledProvider.overrideWithValue(false),
            inAppPurchaseGatewayProvider.overrideWithValue(gateway),
            proEntitlementCacheProvider.overrideWithValue(cache),
            configProvider.overrideWithBuild((ref, _) async => const AppConfig()),
            libraryCountsProvider.overrideWith(
              (ref) async => const <MediaType, int>{},
            ),
            libraryShelfCountsProvider.overrideWith(
              (ref) async => const <LibraryShelf, int>{},
            ),
            featuredMoviesProvider.overrideWith((ref) async => const []),
            featuredTvProvider.overrideWith((ref) async => const []),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      // 侧边栏点击 Filmly Agent 弹出付费墙
      await tester.tap(find.byKey(const Key('sidebar_/agent')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsOneWidget);
      expect(find.byType(MediaAgentPage), findsNothing);

      // 关闭付费墙后，通过 Cmd+K 打开命令面板并点击 Continue in Filmly 同样弹付费墙
      await tester.tap(find.byKey(const Key('paywall_close_button')));
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('media_command_palette')), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('media_command_palette_continue_conversation')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsOneWidget);

      // 关闭付费墙后，通过 Ask Filmly 同样触发门控
      await tester.tap(find.byKey(const Key('paywall_close_button')));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('media_command_palette_field')),
        'missing-movie',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('media_command_palette_ask_all')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsOneWidget);
    });

    testWidgets('PlayerPage _openCompanion 未解锁时先弹出付费墙', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.openfilmly.vlc_player'),
            (_) async => null,
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('com.openfilmly.vlc_player'),
              null,
            );
      });

      final appDb = AppDatabase(NativeDatabase.memory());
      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(appDb.close);
      addTearDown(gateway.dispose);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            developerUnlockEnabledProvider.overrideWithValue(false),
            inAppPurchaseGatewayProvider.overrideWithValue(gateway),
            proEntitlementCacheProvider.overrideWithValue(cache),
            configProvider.overrideWithBuild((ref, _) async => const AppConfig()),
          ],
          child: const MaterialApp(
            home: PlayerPage(
              args: PlayerArgs(uri: '/movies/demo.mkv', title: 'Demo'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final companionButton = find.byIcon(Icons.auto_awesome_rounded);
      expect(companionButton, findsOneWidget);
      await tester.tap(companionButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsOneWidget);

      // 关闭付费墙前先清理，避免弹窗过渡动画残留计时器
      await tester.tap(find.byKey(const Key('paywall_close_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('AiProPaywallSheet 使用 useRootNavigator 弹出，不被 ShellRoute 底部导航栏遮挡', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(gateway.dispose);

      final rootKey = GlobalKey<NavigatorState>();
      final shellKey = GlobalKey<NavigatorState>();
      var bottomNavTapped = false;

      final router = GoRouter(
        navigatorKey: rootKey,
        initialLocation: '/me',
        routes: [
          ShellRoute(
            navigatorKey: shellKey,
            builder: (context, state, child) => Scaffold(
              body: child,
              bottomNavigationBar: NavigationBar(
                selectedIndex: 1,
                onDestinationSelected: (_) => bottomNavTapped = true,
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.home_outlined),
                    label: '媒体库',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.person_outline),
                    label: '我的',
                  ),
                ],
              ),
            ),
            routes: [
              GoRoute(
                path: '/me',
                builder: (context, state) => const MePage(),
              ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            developerUnlockEnabledProvider.overrideWithValue(false),
            inAppPurchaseGatewayProvider.overrideWithValue(gateway),
            proEntitlementCacheProvider.overrideWithValue(cache),
            configProvider.overrideWithBuild((ref, _) async => const AppConfig()),
            libraryShelfCountsProvider.overrideWith(
              (ref) async => const <LibraryShelf, int>{},
            ),
            favoritesProvider.overrideWith((ref) async => const []),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('me_filmly_agent_entry')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsOneWidget);
      // 确认弹窗挂载在根 Navigator 而非 Shell 子 Navigator 上，彻底高于底部 NavigationBar
      final sheetNavigator = Navigator.of(
        tester.element(find.byKey(const Key('ai_pro_paywall_sheet'))),
      );
      expect(sheetNavigator.widget.key, equals(rootKey));

      // 点击底部区域应命中付费墙/遮罩，不会穿透点击到 Shell 的 NavigationBar
      await tester.tapAt(const Offset(60, 815));
      await tester.pumpAndSettle();
      expect(bottomNavTapped, isFalse);
    });

    testWidgets('AppShell 启动扫描与 HomePage 手动刷新按解锁态传入 aiEntitled，未解锁时不触发自动扫描 LLM', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final appDb = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      final gateway = _FakeInAppPurchaseGateway();
      final cache = _MemoryProEntitlementCache();
      addTearDown(appDb.close);
      addTearDown(intelligence.close);
      addTearDown(gateway.dispose);

      final recordedEntitled = <bool>[];
      final mediaRepo = MediaRepository(appDb);
      final episodeRepo = EpisodeRepository(appDb);
      final spyScanner = _SpyLibraryAutoScanService(
        LibraryScannerService(mediaRepo, episodeRepo),
        LibraryMetadataSyncService(
          mediaRepo,
          TmdbMetadataService(http.Client()),
          IntelligentNameRecognizer(http.Client()),
          episodeRepo,
        ),
        mediaRepo,
        episodeRepo,
        onRun: (entitled) => recordedEntitled.add(entitled),
      );

      final router = createAppRouter(initialLocation: '/');
      addTearDown(router.dispose);

      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligence),
            developerUnlockEnabledProvider.overrideWithValue(true),
            inAppPurchaseGatewayProvider.overrideWithValue(gateway),
            proEntitlementCacheProvider.overrideWithValue(cache),
            libraryAutoScanProvider.overrideWithValue(spyScanner),
            configProvider.overrideWithBuild(
              (ref, _) async => const AppConfig(
                geminiApiKey: 'secret-key',
                tmdbApiKey: 'tmdb-key',
              ),
            ),
            libraryCountsProvider.overrideWith(
              (ref) async => const <MediaType, int>{},
            ),
            libraryShelfCountsProvider.overrideWith(
              (ref) async => const <LibraryShelf, int>{},
            ),
            featuredMoviesProvider.overrideWith((ref) async => const []),
            featuredTvProvider.overrideWith((ref) async => const []),
          ],
          child: Consumer(
            builder: (context, ref, _) {
              container = ProviderScope.containerOf(context);
              return MaterialApp.router(routerConfig: router);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 默认开发者解锁时启动扫描应传入 aiEntitled: true
      expect(recordedEntitled, [true]);

      // 切换模拟未购买后在 HomePage 触发手动刷新，必须传入 aiEntitled: false
      container.read(proEntitlementProvider.notifier).setSimulateLocked(true);
      await tester.pump();
      await tester.tap(find.byKey(const Key('home_refresh_button')));
      await tester.pumpAndSettle();

      expect(recordedEntitled, [true, false]);
      expect(find.byType(HomePage), findsOneWidget);
    });

    test('LibraryAutoScanService.run 在 aiEntitled 为 false 时不发起任何 LLM 网络请求', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final mediaRepo = MediaRepository(db);
      final episodeRepo = EpisodeRepository(db);

      await mediaRepo.upsert(
        const Media(
          id: 'movie-no-poster',
          title: 'Inception.2010.1080p.BluRay',
          year: '2010',
          type: MediaType.movie,
          path: '/movies/Inception.2010.1080p.BluRay.mkv',
        ),
      );

      var llmRequests = 0;
      var tmdbRequests = 0;
      final mockClient = MockClient((request) async {
        if (request.url.host.contains('themoviedb.org')) {
          tmdbRequests++;
          return http.Response(
            jsonEncode({
              'results': [
                {
                  'id': 27205,
                  'media_type': 'movie',
                  'title': '盗梦空间',
                  'release_date': '2010-07-16',
                  'poster_path': '/poster.jpg',
                  'vote_average': 8.8,
                },
              ],
            }),
            200,
          );
        }
        llmRequests++;
        return http.Response('{}', 200);
      });
      addTearDown(mockClient.close);

      final service = LibraryAutoScanService(
        LibraryScannerService(mediaRepo, episodeRepo),
        LibraryMetadataSyncService(
          mediaRepo,
          TmdbMetadataService(mockClient),
          IntelligentNameRecognizer(mockClient),
          episodeRepo,
        ),
        mediaRepo,
        episodeRepo,
      );

      final config = AppConfig(
        tmdbApiKey: 'tmdb-key',
        geminiApiKey: 'legacy-key',
        llm: const LlmSettings(
          activeProviderId: 'openai',
          providers: {
            'openai': LlmProviderCredential(
              apiKey: 'sk-test-123',
              baseUrl: 'https://api.openai.com/v1',
              model: 'gpt-4o-mini',
            ),
          },
        ),
      );

      // 未显式授权（或传入 aiEntitled: false）时严禁触发任何 LLM 请求
      await service.run(config, aiEntitled: false);
      expect(tmdbRequests, greaterThan(0));
      expect(llmRequests, 0);

      // 默认参数同样 fail-closed，不静默调用 LLM
      await mediaRepo.upsert(
        const Media(
          id: 'movie-no-poster-2',
          title: 'Interstellar.2014.1080p',
          year: '2014',
          type: MediaType.movie,
          path: '/movies/Interstellar.2014.1080p.mkv',
        ),
      );
      await service.run(config);
      expect(llmRequests, 0);
    });
  });
}

class _SpyLibraryAutoScanService extends LibraryAutoScanService {
  _SpyLibraryAutoScanService(
    super.scanner,
    super.metadataSync,
    super.repo,
    super.episodeRepo, {
    required this.onRun,
  });

  final void Function(bool aiEntitled) onRun;

  @override
  Future<AutoScanResult> run(
    AppConfig config, {
    LlmClient? llmClient,
    bool aiEntitled = false,
  }) async {
    onRun(aiEntitled);
    return const AutoScanResult.skipped();
  }
}
