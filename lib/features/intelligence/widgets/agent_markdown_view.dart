import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../../../widgets/filmly_design.dart';

/// 对流式输出中的 Markdown 文本做轻量容错归一化，防止未闭合符号造成排版抖动或异常。
String sanitizeStreamingMarkdown(String raw, {bool isStreaming = false}) {
  var text = raw.replaceAll('\r\n', '\n').trimRight();
  if (text.isEmpty || !isStreaming) return text;

  // 若流式输出过程中遇到尚未闭合的三反引号代码块，临时补齐结尾围栏以保证代码块样式完整
  final fenceCount = RegExp(
    r'(^|\n)[ \t]*```',
    multiLine: true,
  ).allMatches(text).length;
  if (fenceCount.isOdd) {
    text = '$text\n```';
  }
  return text;
}

/// Filmly Agent 专用 Markdown 渲染组件（双主题语义适配）：
/// - 内联与代码块使用语义次级表面色 `surface2`；
/// - 链接、引用左边界与脉冲指示器使用品牌强调色；
/// - 支持 `selectable: true` 选中复制与流式安全补全。
class AgentMarkdownView extends StatelessWidget {
  const AgentMarkdownView({
    super.key,
    required this.data,
    this.isStreaming = false,
    this.textColor,
    this.selectable = true,
  });

  final String data;
  final bool isStreaming;
  final Color? textColor;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final normalized = sanitizeStreamingMarkdown(data, isStreaming: isStreaming);
    if (normalized.trim().isEmpty) return const SizedBox.shrink();

    final t = context.filmly;
    final fg = textColor ?? t.textPrimary;

    final baseStyle = TextStyle(
      color: fg,
      fontSize: 14.5,
      height: 1.6,
    );
    const monoFamily = 'Menlo';
    const monoFallback = ['SF Mono', 'Courier New', 'monospace'];

    final styleSheet = MarkdownStyleSheet(
      p: baseStyle,
      pPadding: EdgeInsets.zero,
      h1: baseStyle.copyWith(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        height: 1.35,
        letterSpacing: -0.3,
      ),
      h1Padding: const EdgeInsets.only(top: 6, bottom: 2),
      h2: baseStyle.copyWith(
        fontSize: 17.5,
        fontWeight: FontWeight.w700,
        height: 1.38,
        letterSpacing: -0.2,
      ),
      h2Padding: const EdgeInsets.only(top: 5, bottom: 2),
      h3: baseStyle.copyWith(
        fontSize: 15.5,
        fontWeight: FontWeight.w700,
        height: 1.4,
      ),
      h3Padding: const EdgeInsets.only(top: 4, bottom: 2),
      h4: baseStyle.copyWith(fontWeight: FontWeight.w600, height: 1.45),
      h5: baseStyle.copyWith(fontWeight: FontWeight.w600, height: 1.45),
      h6: baseStyle.copyWith(
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
        color: t.textSecondary,
      ),
      strong: baseStyle.copyWith(fontWeight: FontWeight.w700),
      em: baseStyle.copyWith(fontStyle: FontStyle.italic),
      del: baseStyle.copyWith(
        decoration: TextDecoration.lineThrough,
        color: t.textMuted,
      ),
      a: TextStyle(
        color: t.accent,
        decoration: TextDecoration.underline,
      ),
      code: TextStyle(
        color: t.textPrimary,
        backgroundColor: t.surface2,
        fontFamily: monoFamily,
        fontFamilyFallback: monoFallback,
        fontSize: 13,
        height: 1.45,
      ),
      codeblockPadding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: 12,
      ),
      codeblockDecoration: BoxDecoration(
        color: t.surface2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: t.borderSubtle,
          width: FilmlyThemeTokens.borderWidth,
        ),
      ),
      blockquote: TextStyle(
        color: t.textSecondary,
        fontSize: 14,
        height: 1.55,
      ),
      blockquotePadding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      blockquoteDecoration: BoxDecoration(
        color: t.surface1,
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(color: t.accent, width: 3),
        ),
      ),
      blockSpacing: 10,
      listIndent: 22,
      listBullet: baseStyle.copyWith(fontWeight: FontWeight.w600),
      listBulletPadding: const EdgeInsets.only(right: 6),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(width: 0.5, color: t.divider)),
      ),
      tableHead: baseStyle.copyWith(fontSize: 13, fontWeight: FontWeight.w700),
      tableBody: baseStyle.copyWith(fontSize: 13, height: 1.45),
      tableBorder: TableBorder.all(color: t.divider, width: 0.8),
      tableCellsPadding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 7,
      ),
    );

    return MarkdownBody(
      data: normalized,
      selectable: selectable,
      softLineBreak: true,
      fitContent: false,
      styleSheet: styleSheet,
      // 防止大模型输出虚构图片链接在测试或离线环境下发起无效网络图片请求
      imageBuilder: (_, _, alt) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: t.surface2,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          alt?.trim().isNotEmpty == true ? '[图片：$alt]' : '[图片]',
          style: TextStyle(
            color: t.textMuted,
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

/// 流式生成态脉冲指示与快速停止行：仅在 `isRunning == true` 时挂载。
class AgentStreamingPulseBar extends StatefulWidget {
  const AgentStreamingPulseBar({
    super.key,
    required this.onStop,
    this.statusText = '正在生成…',
  });

  final VoidCallback onStop;
  final String statusText;

  @override
  State<AgentStreamingPulseBar> createState() => _AgentStreamingPulseBarState();
}

class _AgentStreamingPulseBarState extends State<AgentStreamingPulseBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _pulse;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
    _pulse = CurvedAnimation(parent: _controller, curve: Curves.easeInOut);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    return Row(
      key: const Key('agent_streaming_indicator'),
      mainAxisSize: MainAxisSize.min,
      children: [
        FadeTransition(
          opacity: Tween<double>(begin: 0.35, end: 1.0).animate(_pulse),
          child: Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: t.accent,
              shape: BoxShape.circle,
            ),
          ),
        ),
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            widget.statusText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: t.textMuted,
              fontSize: 12,
            ),
          ),
        ),
        const SizedBox(width: 10),
        InkWell(
          key: const Key('agent_live_stop_button'),
          onTap: widget.onStop,
          borderRadius: BorderRadius.circular(999),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
              color: t.surface1,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: t.borderSubtle,
                width: FilmlyThemeTokens.borderWidth,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.stop_rounded,
                  size: 12,
                  color: t.textSecondary,
                ),
                const SizedBox(width: 3),
                Text(
                  '停止生成',
                  style: TextStyle(
                    color: t.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
