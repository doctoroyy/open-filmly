import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import '../../data/database/database.dart';
import '../../providers/data_providers.dart';

/// Filmly AI Pro 一次性买断商品标识（Non-Consumable）。
const String kAiProProductId = 'com.openfilmly.openFilmly.ai_pro';

/// 开发者默认解锁开关：Debug 构建或显式传入 `FILMLY_DEV_UNLOCK=true` 时生效。
/// Release Archive（如 TestFlight 分发）不传入该编译参数，强制走真实 StoreKit 校验。
const bool kDevUnlockBuild =
    kDebugMode || bool.fromEnvironment('FILMLY_DEV_UNLOCK');

/// AI Pro 买断权益状态枚举。
enum ProEntitlementStatus {
  loading,
  locked,
  purchasing,
  pending,
  unlocked,
  error,
}

/// AI Pro 买断权益状态快照。
class ProEntitlementState {
  const ProEntitlementState({
    this.status = ProEntitlementStatus.loading,
    this.isUnlocked = false,
    this.isDeveloperUnlock = false,
    this.simulateLocked = false,
    this.localizedPrice = '¥18',
    this.productTitle = 'Filmly AI Pro',
    this.productDescription =
        '一次性买断解锁 Filmly Agent、多模型自由切换、库体检整理与 AI 字幕伴看',
    this.errorMessage,
    this.storeAvailable = false,
  });

  final ProEntitlementStatus status;
  final bool isUnlocked;
  final bool isDeveloperUnlock;
  final bool simulateLocked;
  final String localizedPrice;
  final String productTitle;
  final String productDescription;
  final String? errorMessage;
  final bool storeAvailable;

  ProEntitlementState copyWith({
    ProEntitlementStatus? status,
    bool? isUnlocked,
    bool? isDeveloperUnlock,
    bool? simulateLocked,
    String? localizedPrice,
    String? productTitle,
    String? productDescription,
    Object? errorMessage = _unset,
    bool? storeAvailable,
  }) {
    return ProEntitlementState(
      status: status ?? this.status,
      isUnlocked: isUnlocked ?? this.isUnlocked,
      isDeveloperUnlock: isDeveloperUnlock ?? this.isDeveloperUnlock,
      simulateLocked: simulateLocked ?? this.simulateLocked,
      localizedPrice: localizedPrice ?? this.localizedPrice,
      productTitle: productTitle ?? this.productTitle,
      productDescription: productDescription ?? this.productDescription,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
      storeAvailable: storeAvailable ?? this.storeAvailable,
    );
  }

  static const Object _unset = Object();
}

/// 可注入的内购网关抽象，方便在单元测试中替换原生 StoreKit 通道。
abstract class InAppPurchaseGateway {
  Stream<List<PurchaseDetails>> get purchaseStream;

  Future<bool> isAvailable();

  Future<ProductDetailsResponse> queryProductDetails(Set<String> identifiers);

  Future<bool> buyNonConsumable({required PurchaseParam purchaseParam});

  Future<void> restorePurchases({String? applicationUserName});

  Future<void> completePurchase(PurchaseDetails purchase);
}

/// 默认内购网关：封装 `InAppPurchase.instance`，在测试或不支持平台上优雅降级。
class DefaultInAppPurchaseGateway implements InAppPurchaseGateway {
  DefaultInAppPurchaseGateway({this.client});

  /// 可注入的原生内购客户端，仅在单元测试覆盖默认网关行为时传入。
  final InAppPurchase? client;

  bool get _isFlutterTest =>
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  bool get _isSupportedPlatform {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.android;
  }

  InAppPurchase? get _resolvedClient {
    if (client != null) return client;
    if (_isFlutterTest || !_isSupportedPlatform) return null;
    try {
      return InAppPurchase.instance;
    } catch (_) {
      return null;
    }
  }

  @override
  Stream<List<PurchaseDetails>> get purchaseStream {
    final client = _resolvedClient;
    if (client == null) return const Stream<List<PurchaseDetails>>.empty();
    try {
      return client.purchaseStream;
    } catch (_) {
      return const Stream<List<PurchaseDetails>>.empty();
    }
  }

  @override
  Future<bool> isAvailable() async {
    final client = _resolvedClient;
    if (client == null) return false;
    try {
      return await client.isAvailable();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<ProductDetailsResponse> queryProductDetails(
    Set<String> identifiers,
  ) async {
    final client = _resolvedClient;
    if (client == null) {
      return ProductDetailsResponse(
        productDetails: const [],
        notFoundIDs: identifiers.toList(growable: false),
      );
    }
    try {
      return await client.queryProductDetails(identifiers);
    } catch (error) {
      return ProductDetailsResponse(
        productDetails: const [],
        notFoundIDs: identifiers.toList(growable: false),
        error: IAPError(
          source: 'storekit',
          code: 'query_failed',
          message: error.toString(),
        ),
      );
    }
  }

  @override
  Future<bool> buyNonConsumable({required PurchaseParam purchaseParam}) async {
    final client = _resolvedClient;
    if (client == null) return false;
    return client.buyNonConsumable(purchaseParam: purchaseParam);
  }

  @override
  Future<void> restorePurchases({String? applicationUserName}) async {
    final client = _resolvedClient;
    if (client == null) return;
    await client.restorePurchases(applicationUserName: applicationUserName);
  }

  @override
  Future<void> completePurchase(PurchaseDetails purchase) async {
    final client = _resolvedClient;
    if (client == null) return;
    await client.completePurchase(purchase);
  }
}

/// 本地持久化解锁缓存抽象，用于离线启动快速恢复已购买权益。
abstract class ProEntitlementCache {
  Future<bool> readUnlocked();

  Future<void> writeUnlocked(bool unlocked);
}

/// 基于 Drift `ConfigEntries` 表的本地解锁缓存实现，异常时静默降级以免崩溃。
class DriftProEntitlementCache implements ProEntitlementCache {
  DriftProEntitlementCache(this._readDatabase);

  final AppDatabase Function() _readDatabase;

  static const _cacheKey = 'ai_pro_entitlement_v1';

  @override
  Future<bool> readUnlocked() async {
    try {
      final db = _readDatabase();
      final row = await (db.select(
        db.configEntries,
      )..where((t) => t.key.equals(_cacheKey))).getSingleOrNull();
      if (row == null || row.value.trim().isEmpty) return false;
      final decoded = jsonDecode(row.value);
      if (decoded is! Map) return false;
      return decoded['unlocked'] == true &&
          decoded['productId'] == kAiProProductId;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> writeUnlocked(bool unlocked) async {
    try {
      final db = _readDatabase();
      if (!unlocked) {
        await (db.delete(
          db.configEntries,
        )..where((t) => t.key.equals(_cacheKey))).go();
        return;
      }
      final payload = jsonEncode(<String, dynamic>{
        'unlocked': true,
        'productId': kAiProProductId,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      });
      await db
          .into(db.configEntries)
          .insertOnConflictUpdate(
            ConfigEntriesCompanion.insert(key: _cacheKey, value: payload),
          );
    } catch (_) {
      // 单测未挂载数据库或平台通道异常时优雅降级
    }
  }
}

/// 空缓存实现，用于无数据库场景下的纯测试降级。
class NoopProEntitlementCache implements ProEntitlementCache {
  const NoopProEntitlementCache();

  @override
  Future<bool> readUnlocked() async => false;

  @override
  Future<void> writeUnlocked(bool unlocked) async {}
}

/// 内购网关 Provider，测试可覆盖注入 Fake 实现。
final inAppPurchaseGatewayProvider = Provider<InAppPurchaseGateway>(
  (ref) => DefaultInAppPurchaseGateway(),
);

/// 本地解锁缓存 Provider；在未注入真实数据库的测试环境中降级为空实现避免通道报错。
final proEntitlementCacheProvider = Provider<ProEntitlementCache>((ref) {
  final isFlutterTest =
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
  if (isFlutterTest) {
    return const NoopProEntitlementCache();
  }
  return DriftProEntitlementCache(() => ref.read(databaseProvider));
});

/// 是否启用开发者免付费解锁（默认随 `kDevUnlockBuild`，单测可覆盖为 `false` 测试完整购买流）。
final developerUnlockEnabledProvider = Provider<bool>(
  (ref) => kDevUnlockBuild,
);

/// Filmly AI Pro 买断权益状态管理器。
class ProEntitlementNotifier extends Notifier<ProEntitlementState> {
  StreamSubscription<List<PurchaseDetails>>? _purchaseSub;
  Future<void>? _initFuture;
  ProductDetails? _productDetails;

  bool _cachedUnlocked = false;
  bool _storeUnlocked = false;
  bool _hasPendingTransaction = false;
  bool _isPurchasing = false;
  bool _isRestoring = false;

  late InAppPurchaseGateway _gateway;
  late ProEntitlementCache _cache;
  late bool _devUnlock;

  @override
  ProEntitlementState build() {
    _gateway = ref.watch(inAppPurchaseGatewayProvider);
    _cache = ref.watch(proEntitlementCacheProvider);
    _devUnlock = ref.watch(developerUnlockEnabledProvider);

    unawaited(_purchaseSub?.cancel());
    _purchaseSub = null;
    _productDetails = null;
    _cachedUnlocked = false;
    _storeUnlocked = false;
    _hasPendingTransaction = false;
    _isPurchasing = false;
    _isRestoring = false;

    ref.onDispose(() {
      unawaited(_purchaseSub?.cancel());
      _purchaseSub = null;
    });

    final initial = _devUnlock
        ? const ProEntitlementState(
            status: ProEntitlementStatus.unlocked,
            isUnlocked: true,
            isDeveloperUnlock: true,
            simulateLocked: false,
          )
        : const ProEntitlementState(
            status: ProEntitlementStatus.loading,
            isUnlocked: false,
            isDeveloperUnlock: false,
            simulateLocked: false,
          );

    _initFuture = Future.microtask(_initialize);
    return initial;
  }

  Future<void> _initialize() async {
    _subscribePurchaseStream();

    _cachedUnlocked = await _cache.readUnlocked();
    if (!ref.mounted) return;

    if (_cachedUnlocked && !_devUnlock && !state.simulateLocked) {
      state = state.copyWith(
        status: ProEntitlementStatus.unlocked,
        isUnlocked: true,
      );
    }

    await _loadStoreAndProduct(clearError: false);
    if (!ref.mounted) return;

    _syncEffectiveState();
  }

  void _subscribePurchaseStream() {
    if (_purchaseSub != null) return;
    _purchaseSub = _gateway.purchaseStream.listen(
      (purchases) {
        unawaited(_onPurchaseUpdates(purchases));
      },
      onError: (Object error) {
        if (!ref.mounted) return;
        _isPurchasing = false;
        _isRestoring = false;
        if (_effectiveUnlockedWithoutPending()) return;
        state = state.copyWith(
          status: ProEntitlementStatus.error,
          isUnlocked: false,
          errorMessage: _formatError(error),
        );
      },
    );
  }

  bool _effectiveUnlockedWithoutPending() {
    if (_devUnlock && !state.simulateLocked) return true;
    if (state.simulateLocked) return _storeUnlocked;
    return _cachedUnlocked || _storeUnlocked;
  }

  void _syncEffectiveState() {
    if (!ref.mounted) return;
    if (_devUnlock && !state.simulateLocked) {
      state = state.copyWith(
        status: ProEntitlementStatus.unlocked,
        isUnlocked: true,
        isDeveloperUnlock: true,
      );
      return;
    }

    if (_storeUnlocked || (!state.simulateLocked && _cachedUnlocked)) {
      state = state.copyWith(
        status: ProEntitlementStatus.unlocked,
        isUnlocked: true,
        simulateLocked: false,
        errorMessage: null,
      );
      return;
    }

    if (_hasPendingTransaction) {
      state = state.copyWith(
        status: ProEntitlementStatus.pending,
        isUnlocked: false,
      );
      return;
    }

    if (_isPurchasing || _isRestoring) {
      state = state.copyWith(
        status: ProEntitlementStatus.purchasing,
        isUnlocked: false,
      );
      return;
    }

    if (state.status == ProEntitlementStatus.error) {
      return;
    }

    state = state.copyWith(
      status: ProEntitlementStatus.locked,
      isUnlocked: false,
    );
  }

  Future<void> _loadStoreAndProduct({required bool clearError}) async {
    try {
      final available = await _gateway.isAvailable();
      if (!ref.mounted) return;
      if (!available) {
        state = state.copyWith(
          storeAvailable: false,
          errorMessage: clearError ? null : state.errorMessage,
        );
        return;
      }

      final response = await _gateway.queryProductDetails({kAiProProductId});
      if (!ref.mounted) return;

      ProductDetails? matched;
      for (final item in response.productDetails) {
        if (item.id == kAiProProductId) {
          matched = item;
          break;
        }
      }
      _productDetails = matched;

      final nextPrice = matched != null && matched.price.trim().isNotEmpty
          ? matched.price.trim()
          : state.localizedPrice;
      final nextTitle = matched != null && matched.title.trim().isNotEmpty
          ? matched.title.trim()
          : state.productTitle;
      final nextDesc =
          matched != null && matched.description.trim().isNotEmpty
          ? matched.description.trim()
          : state.productDescription;

      String? nextError = clearError ? null : state.errorMessage;
      if (response.error != null && !_effectiveUnlockedWithoutPending()) {
        nextError = _formatIapError(response.error);
      }

      state = state.copyWith(
        storeAvailable: true,
        localizedPrice: nextPrice,
        productTitle: nextTitle,
        productDescription: nextDesc,
        errorMessage: nextError,
      );
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(
        storeAvailable: false,
        errorMessage: _effectiveUnlockedWithoutPending()
            ? null
            : _formatError(error),
      );
    }
  }

  Future<void> _onPurchaseUpdates(List<PurchaseDetails> purchases) async {
    for (final purchase in purchases) {
      if (purchase.productID != kAiProProductId) {
        continue;
      }

      switch (purchase.status) {
        case PurchaseStatus.pending:
          _hasPendingTransaction = true;
          _isPurchasing = false;
          _isRestoring = false;
          if (ref.mounted) {
            state = state.copyWith(
              status: ProEntitlementStatus.pending,
              isUnlocked: false,
              errorMessage: null,
            );
          }

        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          _storeUnlocked = true;
          _cachedUnlocked = true;
          _hasPendingTransaction = false;
          _isPurchasing = false;
          _isRestoring = false;
          if (purchase.pendingCompletePurchase) {
            try {
              await _gateway.completePurchase(purchase);
            } catch (_) {
              // 忽略完成队列的瞬时异常，确保用户权益即时生效
            }
          }
          await _cache.writeUnlocked(true);
          if (ref.mounted) {
            state = state.copyWith(
              status: ProEntitlementStatus.unlocked,
              isUnlocked: true,
              simulateLocked: false,
              errorMessage: null,
            );
          }

        case PurchaseStatus.canceled:
          _hasPendingTransaction = false;
          _isPurchasing = false;
          _isRestoring = false;
          if (purchase.pendingCompletePurchase) {
            try {
              await _gateway.completePurchase(purchase);
            } catch (_) {
              // 忽略取消交易收尾异常
            }
          }
          if (ref.mounted && !_effectiveUnlockedWithoutPending()) {
            state = state.copyWith(
              status: ProEntitlementStatus.locked,
              isUnlocked: false,
              errorMessage: null,
            );
          }

        case PurchaseStatus.error:
          _hasPendingTransaction = false;
          _isPurchasing = false;
          _isRestoring = false;
          if (purchase.pendingCompletePurchase) {
            try {
              await _gateway.completePurchase(purchase);
            } catch (_) {
              // 忽略失败交易收尾异常
            }
          }
          if (ref.mounted && !_effectiveUnlockedWithoutPending()) {
            state = state.copyWith(
              status: ProEntitlementStatus.error,
              isUnlocked: false,
              errorMessage: _formatIapError(purchase.error),
            );
          }
      }
    }
  }

  /// 刷新 StoreKit 商品价格与可用性。
  Future<void> refreshProduct() async {
    await (_initFuture ?? Future<void>.value());
    if (!ref.mounted) return;
    await _loadStoreAndProduct(clearError: true);
    if (!ref.mounted) return;
    if (state.status == ProEntitlementStatus.error &&
        !_effectiveUnlockedWithoutPending()) {
      state = state.copyWith(
        status: ProEntitlementStatus.locked,
        errorMessage: null,
      );
    } else {
      _syncEffectiveState();
    }
  }

  /// 发起 Filmly AI Pro 一次性买断购买。
  Future<void> purchase() async {
    await (_initFuture ?? Future<void>.value());
    if (!ref.mounted) return;
    _subscribePurchaseStream();

    _isPurchasing = true;
    _hasPendingTransaction = false;
    state = state.copyWith(
      status: ProEntitlementStatus.purchasing,
      isUnlocked: false,
      errorMessage: null,
    );

    try {
      final available = await _gateway.isAvailable();
      if (!ref.mounted) return;
      if (!available) {
        _isPurchasing = false;
        state = state.copyWith(
          status: ProEntitlementStatus.error,
          isUnlocked: false,
          storeAvailable: false,
          errorMessage: '当前设备暂不支持 App Store 内购，请检查网络或系统设置',
        );
        return;
      }

      if (_productDetails == null) {
        await _loadStoreAndProduct(clearError: true);
        if (!ref.mounted) return;
      }

      final product = _productDetails;
      if (product == null) {
        _isPurchasing = false;
        state = state.copyWith(
          status: ProEntitlementStatus.error,
          isUnlocked: false,
          errorMessage: '未获取到 App Store 商品信息，请稍后重试',
        );
        return;
      }

      final initiated = await _gateway.buyNonConsumable(
        purchaseParam: PurchaseParam(productDetails: product),
      );
      if (!ref.mounted) return;
      if (!initiated && !_storeUnlocked && !_hasPendingTransaction) {
        _isPurchasing = false;
        state = state.copyWith(
          status: ProEntitlementStatus.error,
          isUnlocked: false,
          errorMessage: '未能拉起支付确认，请稍后重试',
        );
      }
    } catch (error) {
      if (!ref.mounted) return;
      _isPurchasing = false;
      if (_isUserCanceledError(error)) {
        state = state.copyWith(
          status: ProEntitlementStatus.locked,
          isUnlocked: false,
          errorMessage: null,
        );
        return;
      }
      state = state.copyWith(
        status: ProEntitlementStatus.error,
        isUnlocked: false,
        errorMessage: _formatError(error),
      );
    }
  }

  /// 从 App Store 恢复此前已买断的 Filmly AI Pro 权益。
  Future<void> restore() async {
    await (_initFuture ?? Future<void>.value());
    if (!ref.mounted) return;
    _subscribePurchaseStream();

    _isRestoring = true;
    state = state.copyWith(
      status: ProEntitlementStatus.purchasing,
      errorMessage: null,
    );

    try {
      final available = await _gateway.isAvailable();
      if (!ref.mounted) return;
      if (!available) {
        _isRestoring = false;
        if (!_effectiveUnlockedWithoutPending()) {
          state = state.copyWith(
            status: ProEntitlementStatus.error,
            isUnlocked: false,
            storeAvailable: false,
            errorMessage: '当前设备暂不可用 App Store 服务，请稍后重试',
          );
        }
        return;
      }

      await _gateway.restorePurchases();
      // 让出一个事件循环，确保同步派发的 StoreKit 恢复交易先由 purchaseStream 消费
      await Future<void>.delayed(Duration.zero);
      if (!ref.mounted) return;

      if (_storeUnlocked || state.isUnlocked) {
        _isRestoring = false;
        return;
      }

      _isRestoring = false;
      if (_hasPendingTransaction) return;
      state = state.copyWith(
        status: ProEntitlementStatus.locked,
        isUnlocked: false,
        errorMessage: '未检测到可恢复的 Filmly AI Pro 购买记录',
      );
    } catch (error) {
      if (!ref.mounted) return;
      _isRestoring = false;
      if (_effectiveUnlockedWithoutPending()) return;
      state = state.copyWith(
        status: ProEntitlementStatus.error,
        isUnlocked: false,
        errorMessage: _formatError(error),
      );
    }
  }

  /// 仅在开发者解锁构建下生效：模拟未购买状态以测试付费墙及购买流。
  void setSimulateLocked(bool value) {
    if (!_devUnlock) return;
    if (value) {
      _storeUnlocked = false;
      _hasPendingTransaction = false;
      _isPurchasing = false;
      _isRestoring = false;
      state = state.copyWith(
        simulateLocked: true,
        isUnlocked: false,
        status: ProEntitlementStatus.locked,
        errorMessage: null,
      );
      return;
    }

    _hasPendingTransaction = false;
    _isPurchasing = false;
    _isRestoring = false;
    state = state.copyWith(
      simulateLocked: false,
      isUnlocked: true,
      status: ProEntitlementStatus.unlocked,
      errorMessage: null,
    );
  }

  String _formatIapError(IAPError? error) {
    if (error == null) return '购买未能完成，请稍后重试';
    final msg = error.message.trim();
    if (msg.isEmpty) return '购买未能完成（${error.code}）';
    return '购买失败：$msg';
  }

  String _formatError(Object error) {
    final text = error.toString().trim();
    if (text.isEmpty) return '内购请求异常，请稍后重试';
    return '内购请求失败：$text';
  }

  bool _isUserCanceledError(Object error) {
    final lower = error.toString().toLowerCase();
    return lower.contains('cancel') || lower.contains('skerrorpaymentcancelled');
  }
}

/// 全局 AI Pro 买断权益状态 Provider。
final proEntitlementProvider =
    NotifierProvider<ProEntitlementNotifier, ProEntitlementState>(
      ProEntitlementNotifier.new,
    );
