import 'dart:convert';

import 'package:http/http.dart' as http;

import '../llm/gemini_llm_client.dart';
import '../llm/llm_client.dart';
import '../llm/llm_types.dart';

/// AI 媒体文件/目录名识别结果。
class MediaNameRecognition {
  const MediaNameRecognition({
    required this.cleanTitle,
    required this.mediaType,
    this.year,
    required this.confidence,
  });

  final String cleanTitle;
  final String mediaType; // 'movie' | 'tv' | 'unknown'
  final String? year;
  final double confidence;
}

/// 基于通用 [LlmClient] 的智能文件名清洗与影视标题识别服务。
/// 当未配置模型或未解锁 AI Pro 时静默返回 `null`，自动回退至本地正则解析。
class IntelligentNameRecognizer {
  IntelligentNameRecognizer(this._client, {this.defaultClient});

  final http.Client _client;
  final LlmClient? defaultClient;

  /// 暴露共享的 HTTP 客户端，便于上层按配置构建 [LlmClient]。
  http.Client get httpClient => _client;

  /// 从文件名与可选路径中识别干净的影视标题。
  /// 未解锁、未配置或调用失败时静默返回 `null`。
  Future<MediaNameRecognition?> recognize(
    String filename, {
    String? filePath,
    LlmClient? llmClient,
    String geminiApiKey = '',
    bool isEntitled = true,
  }) async {
    if (!isEntitled) return null;

    final effectiveClient =
        llmClient ??
        defaultClient ??
        (geminiApiKey.trim().isEmpty
            ? null
            : GeminiLlmClient(
                apiKey: geminiApiKey.trim(),
                model: 'gemini-2.0-flash',
                httpClient: _client,
              ));
    if (effectiveClient == null) return null;

    final prompt =
        '''
你是一个专业的电影和电视剧识别专家。请分析以下信息并识别真实的媒体内容：

原始文件名：$filename
${filePath != null ? '文件路径：$filePath' : ''}

任务：
1. 识别文件名/路径中的真实电影或电视剧名称
2. 判断是电影（movie）还是电视剧（tv）
3. 提取发行年份（如果有）
4. 提供用于 TMDB 搜索的最佳标题（优先英文原名）

判断规则：
- 包含 S01E01、Season、Episode、季、集 等格式通常是电视剧
- 只有年份但无季集信息通常是电影
- 如果能识别出这是某部知名影视作品，直接给出其官方标题

请以JSON格式回复（不要包含markdown代码块标记）：
{
  "cleanTitle": "用于TMDB搜索的标题（优先英文原名，如 Stranger Things）",
  "mediaType": "movie|tv|unknown",
  "year": "首播/上映年份（可选，字符串）",
  "confidence": 0.85
}

重要：
- 移除技术信息：720p、1080p、4K、x264、x265、HEVC、DTS、AAC、BluRay、WEB-DL等
- 移除发布组信息
- "怪奇物语" = "Stranger Things"，优先返回英文原名以提高 TMDB 搜索准确度
- 保持标题完整性，不要截断
''';

    try {
      final response = await effectiveClient.complete(
        LlmRequest(
          messages: [LlmMessage(role: LlmRole.user, text: prompt)],
          temperature: 0.1,
          maxOutputTokens: 256,
          jsonMode: true,
        ),
      );
      final text = response.text.trim();
      if (text.isEmpty) return null;

      // 兼容清理可能出现的 Markdown 代码块包裹
      final cleanText = text
          .replaceAll(RegExp(r'```json\s*'), '')
          .replaceAll(RegExp(r'```\s*'), '')
          .trim();

      final parsed = jsonDecode(cleanText);
      if (parsed is! Map<String, dynamic>) return null;

      return MediaNameRecognition(
        cleanTitle: (parsed['cleanTitle'] as String?)?.trim() ?? filename,
        mediaType: parsed['mediaType'] as String? ?? 'unknown',
        year: parsed['year'] as String?,
        confidence: (parsed['confidence'] as num?)?.toDouble() ?? 0.5,
      );
    } catch (_) {
      // AI 识别为增强项，任何异常均静默回退到本地正则解析
      return null;
    }
  }
}
