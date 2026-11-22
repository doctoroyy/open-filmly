import 'dart:io';

import 'package:cupertino_http/cupertino_http.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// 自定义客户端工厂回调类型（仅用于单元测试注入，避免纯 Dart 测试触发原生通道）。
typedef FilmlyHttpClientFactory = http.Client Function(Duration timeout);

/// 仅用于单元测试的全局覆盖工厂；生产环境始终为 `null`。
@visibleForTesting
FilmlyHttpClientFactory? debugOverrideFilmlyHttpClientFactory;

/// 创建 Open Filmly 统一 HTTP 客户端。
///
/// - 在 iOS / macOS 平台默认使用 Apple 原生 `NSURLSession`（通过 `cupertino_http`），
///   自动继承系统 Wi-Fi HTTP/SOCKS 代理、VPN、HTTP/2 & HTTP/3、系统 DNS 与证书链；
/// - 在非 Apple 平台、测试环境或原生客户端初始化失败时，平滑回退到标准 [http.Client]。
http.Client createFilmlyHttpClient({
  Duration timeout = const Duration(seconds: 20),
  bool? isApplePlatform,
  bool? isTestEnvironment,
  FilmlyHttpClientFactory? appleClientBuilder,
  http.Client Function()? fallbackClientBuilder,
}) {
  final override = debugOverrideFilmlyHttpClientFactory;
  if (override != null &&
      isApplePlatform == null &&
      appleClientBuilder == null &&
      fallbackClientBuilder == null) {
    return override(timeout);
  }

  final fallback = fallbackClientBuilder ?? http.Client.new;
  final inTestEnv = isTestEnvironment ?? _isRunningInFlutterTest();
  final useAppleNative =
      isApplePlatform ??
      (!kIsWeb && !inTestEnv && (Platform.isIOS || Platform.isMacOS));

  if (!useAppleNative) {
    return fallback();
  }

  try {
    final builder = appleClientBuilder ?? _createCupertinoClient;
    return builder(timeout);
  } catch (_) {
    // 原生通道或 FFI 初始化异常时静默回退到标准 Dart HTTP 客户端，确保核心链路可用。
    return fallback();
  }
}

http.Client _createCupertinoClient(Duration timeout) {
  final config = URLSessionConfiguration.defaultSessionConfiguration()
    ..waitsForConnectivity = true
    ..timeoutIntervalForRequest = timeout;
  return CupertinoClient.fromSessionConfiguration(config);
}

bool _isRunningInFlutterTest() {
  if (kIsWeb) return false;
  try {
    return Platform.environment.containsKey('FLUTTER_TEST');
  } catch (_) {
    return false;
  }
}
