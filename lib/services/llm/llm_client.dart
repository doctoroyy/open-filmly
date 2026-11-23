import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../intelligence/agent_event.dart';
import 'llm_types.dart';

/// 统一大模型客户端抽象接口。
/// 所有服务商适配器（Gemini、OpenAI 兼容、Anthropic）均实现此接口。
abstract class LlmClient {
  /// 当前客户端对应的服务商 ID（如 `gemini`、`openai`、`anthropic`、`ollama`）。
  String get providerId;

  /// 当前使用的模型标识。
  String get model;

  /// 执行一次非流式补全请求并返回汇总响应。
  Future<LlmResponse> complete(LlmRequest request);

  /// 执行流式请求，实时产出文本增量、工具调用与完成事件。
  Stream<LlmStreamEvent> stream(LlmRequest request);

  /// 发送轻量探测请求验证凭证与连通性，失败时抛出 [LlmException]。
  Future<void> testConnection();
}

/// 流式 HTTP 响应封装，携带响应头类型与字节流。
class LlmHttpStreamResult {
  const LlmHttpStreamResult({
    required this.statusCode,
    required this.contentType,
    required this.byteStream,
  });

  /// HTTP 状态码。
  final int statusCode;

  /// 小写标准化后的 Content-Type。
  final String contentType;

  /// 原始响应字节流。
  final Stream<List<int>> byteStream;
}

/// 供三个适配器复用的安全 HTTP 传输、SSE 解码与错误映射工具。
class LlmHttpSupport {
  LlmHttpSupport._();

  /// 对错误文本进行严格脱敏，确保绝不在异常信息或日志中泄露 API Key。
  static String sanitizeErrorText(String raw, {String? apiKey}) {
    var sanitized = raw;
    final trimmedKey = apiKey?.trim() ?? '';
    if (trimmedKey.isNotEmpty) {
      sanitized = sanitized.replaceAll(trimmedKey, '***');
    }
    // 兜底清除常见服务商 Key 前缀与 Bearer 令牌
    sanitized = sanitized
        .replaceAll(RegExp(r'''Bearer\s+[^\s"']+'''), 'Bearer ***')
        .replaceAll(RegExp(r'AIza[0-9A-Za-z_\-]{10,}'), '***')
        .replaceAll(RegExp(r'sk-[0-9A-Za-z_\-]{10,}'), '***')
        .replaceAll(
          RegExp(r'(?:api[_-]?key|x-api-key|x-goog-api-key)\s*[:=]\s*[^\s,;]+',
              caseSensitive: false),
          'api_key=***',
        );
    return sanitized.trim();
  }

  /// 从上游错误响应体中提取可读摘要，已做脱敏与长度截断。
  static String extractUpstreamDetail(String body, {String? apiKey}) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return '';
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) {
        final error = decoded['error'];
        String? rawMsg;
        if (error is Map) {
          rawMsg = error['message']?.toString();
        } else if (error is String) {
          rawMsg = error;
        }
        rawMsg ??= decoded['message']?.toString() ?? decoded['detail']?.toString();
        if (rawMsg != null && rawMsg.trim().isNotEmpty) {
          final clean = sanitizeErrorText(rawMsg, apiKey: apiKey);
          return clean.length > 160 ? '${clean.substring(0, 160)}…' : clean;
        }
      }
    } catch (_) {
      // 非 JSON 错误体时忽略解析错误
    }
    return '';
  }

  /// 将 HTTP 状态码统一映射为 [LlmException]。
  static LlmException mapStatusError({
    required int statusCode,
    required String body,
    String? apiKey,
  }) {
    final detail = extractUpstreamDetail(body, apiKey: apiKey);
    final detailSuffix = detail.isEmpty ? '' : '（$detail）';

    if (statusCode == 401 || statusCode == 403) {
      return LlmException(
        kind: LlmErrorKind.auth,
        statusCode: statusCode,
        message: 'API Key 无效或无访问权限（HTTP $statusCode），请检查 AI 设置。',
      );
    }
    if (statusCode == 429) {
      return LlmException(
        kind: LlmErrorKind.rateLimit,
        statusCode: statusCode,
        message: '请求过于频繁或配额已耗尽（HTTP 429），请稍后重试或切换模型。',
      );
    }
    if (statusCode == 400 || statusCode == 422) {
      if (_looksLikeAuthError(body)) {
        return LlmException(
          kind: LlmErrorKind.auth,
          statusCode: statusCode,
          message: 'API Key 无效或无访问权限（HTTP $statusCode），请检查 AI 设置。',
        );
      }
      return LlmException(
        kind: LlmErrorKind.badRequest,
        statusCode: statusCode,
        message: '模型请求参数有误（HTTP $statusCode）$detailSuffix',
      );
    }
    if (statusCode >= 500 && statusCode <= 599) {
      return LlmException(
        kind: LlmErrorKind.server,
        statusCode: statusCode,
        message: '模型服务端暂时异常（HTTP $statusCode），请稍后重试。',
      );
    }
    return LlmException(
      kind: LlmErrorKind.unknown,
      statusCode: statusCode,
      message: '模型请求失败（HTTP $statusCode）$detailSuffix',
    );
  }

  /// 将传输层或解析层异常统一映射为 [LlmException]。
  static LlmException mapTransportError(Object error, {String? apiKey}) {
    if (error is LlmException) return error;
    if (error is TimeoutException) {
      return const LlmException(
        kind: LlmErrorKind.timeout,
        message: '连接模型服务超时，请检查网络或代理设置后重试。',
      );
    }
    if (error is SocketException || error is http.ClientException) {
      return const LlmException(
        kind: LlmErrorKind.network,
        message: '无法连接到模型服务，请检查网络、本地服务或代理设置。',
      );
    }
    if (error is FormatException) {
      return const LlmException(
        kind: LlmErrorKind.unknown,
        message: '模型返回格式异常，无法解析响应内容。',
      );
    }
    final detail = sanitizeErrorText('$error', apiKey: apiKey);
    return LlmException(
      kind: LlmErrorKind.unknown,
      message: detail.isEmpty ? '模型调用发生未知错误，请稍后重试。' : '模型调用异常：$detail',
    );
  }

  /// 安全解析 JSON 字符串；格式错误时映射为已脱敏的 [LlmException]。
  static Object? decodeJsonPayload(String raw, {String? apiKey}) {
    try {
      return jsonDecode(raw);
    } catch (error) {
      throw mapTransportError(error, apiKey: apiKey);
    }
  }

  static bool _looksLikeAuthError(String body) {
    final lower = body.toLowerCase();
    return lower.contains('api_key_invalid') ||
        lower.contains('api key not valid') ||
        lower.contains('api key expired') ||
        lower.contains('invalid api key') ||
        lower.contains('incorrect api key');
  }

  /// 发送非流式 JSON POST 请求并支持超时与 [AgentCancellationToken] 中止。
  /// 若在等待期间被取消，返回 `null`。
  static Future<String?> postJson({
    required http.Client client,
    required Uri uri,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
    required Duration timeout,
    AgentCancellationToken? cancelToken,
    String? apiKeyForSanitize,
  }) async {
    if (cancelToken?.isCancelled == true) return null;

    final request = http.Request('POST', uri)
      ..headers.addAll(headers)
      ..body = jsonEncode(body);

    try {
      final streamed = await _sendWithTimeoutAndCancel(
        client: client,
        request: request,
        timeout: timeout,
        cancelToken: cancelToken,
      );
      if (streamed == null) return null;

      final bytes = await readBytesWithCancel(
        streamed.stream,
        timeout: timeout,
        cancelToken: cancelToken,
      );
      if (bytes == null || cancelToken?.isCancelled == true) return null;

      final text = utf8.decode(bytes, allowMalformed: true);
      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        throw mapStatusError(
          statusCode: streamed.statusCode,
          body: text,
          apiKey: apiKeyForSanitize,
        );
      }
      return text;
    } on LlmException {
      rethrow;
    } catch (error) {
      if (cancelToken?.isCancelled == true) return null;
      throw mapTransportError(error, apiKey: apiKeyForSanitize);
    }
  }

  /// 读取字节流并支持超时与 [AgentCancellationToken] 中止。
  static Future<List<int>?> readBytesWithCancel(
    Stream<List<int>> byteStream, {
    required Duration timeout,
    AgentCancellationToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) return null;
    final readFuture = http.ByteStream(byteStream).toBytes().timeout(timeout);
    if (cancelToken == null) return readFuture;
    return Future.any<List<int>?>([
      readFuture,
      cancelToken.onCancelled.then((_) => null),
    ]);
  }

  /// 将字节流按 JSON 对象解析（常用于流式接口意外返回 `application/json` 响应时）。
  static Future<Map<String, dynamic>?> readJsonMapFromStream(
    Stream<List<int>> byteStream, {
    required Duration timeout,
    required String invalidFormatMessage,
    AgentCancellationToken? cancelToken,
    String? apiKeyForSanitize,
  }) async {
    try {
      final bytes = await readBytesWithCancel(
        byteStream,
        timeout: timeout,
        cancelToken: cancelToken,
      );
      if (bytes == null || cancelToken?.isCancelled == true) return null;
      final text = utf8.decode(bytes, allowMalformed: true);
      final decoded = jsonDecode(text);
      if (decoded is! Map) {
        throw LlmException(
          kind: LlmErrorKind.unknown,
          message: invalidFormatMessage,
        );
      }
      return asStringDynamicMap(decoded);
    } on LlmException {
      rethrow;
    } catch (error) {
      if (cancelToken?.isCancelled == true) return null;
      throw mapTransportError(error, apiKey: apiKeyForSanitize);
    }
  }

  /// 发起流式 POST 请求并返回状态码、Content-Type 与原始字节流。
  /// 若在建连阶段被取消返回 `null`；若非 2xx 则直接读取错误体并抛出 [LlmException]。
  static Future<LlmHttpStreamResult?> openStream({
    required http.Client client,
    required Uri uri,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
    required Duration timeout,
    AgentCancellationToken? cancelToken,
    String? apiKeyForSanitize,
  }) async {
    if (cancelToken?.isCancelled == true) return null;

    final request = http.Request('POST', uri)
      ..headers.addAll(headers)
      ..body = jsonEncode(body);

    try {
      final streamed = await _sendWithTimeoutAndCancel(
        client: client,
        request: request,
        timeout: timeout,
        cancelToken: cancelToken,
      );
      if (streamed == null) return null;

      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        final bytes = await streamed.stream.toBytes().timeout(timeout);
        final text = utf8.decode(bytes, allowMalformed: true);
        throw mapStatusError(
          statusCode: streamed.statusCode,
          body: text,
          apiKey: apiKeyForSanitize,
        );
      }

      final contentType =
          (streamed.headers['content-type'] ?? '').toLowerCase();
      return LlmHttpStreamResult(
        statusCode: streamed.statusCode,
        contentType: contentType,
        byteStream: streamed.stream,
      );
    } on LlmException {
      rethrow;
    } catch (error) {
      if (cancelToken?.isCancelled == true) return null;
      throw mapTransportError(error, apiKey: apiKeyForSanitize);
    }
  }

  /// 按行解码 UTF-8 流并支持 [AgentCancellationToken] 即时中止底层订阅及空闲超时检测。
  static Stream<String> decodeUtf8Lines(
    Stream<List<int>> byteStream, {
    required Duration inactivityTimeout,
    AgentCancellationToken? cancelToken,
    String? apiKeyForSanitize,
  }) {
    late StreamController<String> controller;
    StreamSubscription<String>? sub;
    Timer? timer;

    void resetTimer() {
      timer?.cancel();
      timer = Timer(inactivityTimeout, () {
        if (!controller.isClosed) {
          controller.addError(
            const LlmException(
              kind: LlmErrorKind.timeout,
              message: '流式读取模型响应超时，请检查网络或重试。',
            ),
          );
          unawaited(sub?.cancel());
          unawaited(controller.close());
        }
      });
    }

    controller = StreamController<String>(
      onListen: () {
        if (cancelToken?.isCancelled == true) {
          unawaited(controller.close());
          return;
        }
        resetTimer();
        sub = utf8.decoder
            .bind(byteStream)
            .transform(const LineSplitter())
            .listen(
              (line) {
                if (cancelToken?.isCancelled == true || controller.isClosed) {
                  return;
                }
                resetTimer();
                controller.add(line);
              },
              onError: (Object error, StackTrace stackTrace) {
                timer?.cancel();
                if (cancelToken?.isCancelled == true) {
                  if (!controller.isClosed) unawaited(controller.close());
                  return;
                }
                if (!controller.isClosed) {
                  controller.addError(
                    mapTransportError(error, apiKey: apiKeyForSanitize),
                    stackTrace,
                  );
                  unawaited(controller.close());
                }
              },
              onDone: () {
                timer?.cancel();
                if (!controller.isClosed) {
                  unawaited(controller.close());
                }
              },
              cancelOnError: true,
            );

        cancelToken?.onCancelled.then((_) {
          timer?.cancel();
          unawaited(sub?.cancel());
          if (!controller.isClosed) {
            unawaited(controller.close());
          }
        });
      },
      onCancel: () async {
        timer?.cancel();
        await sub?.cancel();
      },
    );

    return controller.stream;
  }

  static Future<http.StreamedResponse?> _sendWithTimeoutAndCancel({
    required http.Client client,
    required http.BaseRequest request,
    required Duration timeout,
    AgentCancellationToken? cancelToken,
  }) async {
    final sendFuture = client.send(request).timeout(timeout);
    if (cancelToken == null) return sendFuture;

    final response = await Future.any<http.StreamedResponse?>([
      sendFuture,
      cancelToken.onCancelled.then((_) => null),
    ]);
    if (response == null) {
      // 若底层 send 在取消之后才完成，立即释放响应流防止连接泄漏
      unawaited(
        sendFuture.then(
          (lateResponse) => lateResponse.stream.listen((_) {}).cancel(),
          onError: (_) {},
        ),
      );
      return null;
    }
    return response;
  }

  /// 将动态 JSON 对象安全转为 `Map<String, dynamic>`。
  static Map<String, dynamic> asStringDynamicMap(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) {
      return raw.map((key, value) => MapEntry(key.toString(), value));
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return decoded.map((key, value) => MapEntry(key.toString(), value));
        }
      } catch (_) {}
    }
    return const {};
  }
}
