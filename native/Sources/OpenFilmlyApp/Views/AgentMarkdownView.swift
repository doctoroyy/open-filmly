import SwiftUI

// MARK: - 流式容错

/// 对流式输出中的 Markdown 文本做轻量容错归一化，防止未闭合符号造成排版抖动或异常。
/// 对应 Flutter `sanitizeStreamingMarkdown`。
func agentSanitizeStreamingMarkdown(_ raw: String, isStreaming: Bool = false) -> String {
    var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
    while let last = text.last, last.isWhitespace { text.removeLast() }
    guard !text.isEmpty, isStreaming else { return text }

    // 若流式输出过程中遇到尚未闭合的三反引号代码块，临时补齐结尾围栏以保证代码块样式完整
    let fenceCount = text.split(separator: "\n", omittingEmptySubsequences: false)
        .filter { $0.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("```") }
        .count
    if fenceCount % 2 == 1 {
        text += "\n```"
    }
    return text
}

// MARK: - 块级解析

private enum AgentMarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case code(String)
    case quote(String)
    case list([AgentMarkdownListItem])
    case rule
    case table(header: [String], rows: [[String]])
}

private struct AgentMarkdownListItem: Equatable {
    var marker: String
    var level: Int
    var text: String
}

private enum AgentMarkdownParser {
    private static let headingRegex = try! NSRegularExpression(pattern: #"^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$"#)
    private static let ruleRegex = try! NSRegularExpression(pattern: #"^\s{0,3}([-*_])(\s*\1){2,}\s*$"#)
    private static let listRegex = try! NSRegularExpression(pattern: #"^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$"#)
    private static let tableDividerRegex = try! NSRegularExpression(
        pattern: #"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#
    )
    private static let imageRegex = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\([^)]*\)"#)

    private static func groups(_ regex: NSRegularExpression, _ line: String) -> [String]? {
        guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: line).map { String(line[$0]) } ?? ""
        }
    }

    private static func isFence(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
    }

    private static func isQuote(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix(">")
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// 防止大模型输出虚构图片链接发起无效网络图片请求：图片一律替换为文字占位。
    private static func replaceImages(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        var output = text
        for match in imageRegex.matches(in: text, range: range).reversed() {
            guard let whole = Range(match.range, in: output) else { continue }
            let alt = Range(match.range(at: 1), in: text).map { String(text[$0]) }?
                .trimmingCharacters(in: .whitespaces) ?? ""
            output.replaceSubrange(whole, with: alt.isEmpty ? "[图片]" : "[图片：\(alt)]")
        }
        return output
    }

    static func parse(_ source: String) -> [AgentMarkdownBlock] {
        let lines = replaceImages(source).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [AgentMarkdownBlock] = []
        var paragraph: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll()
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if isFence(line) {
                flushParagraph()
                var code: [String] = []
                index += 1
                while index < lines.count, !isFence(lines[index]) {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                blocks.append(.code(code.joined(separator: "\n")))
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }
            if let heading = groups(headingRegex, line) {
                flushParagraph()
                blocks.append(.heading(level: heading[1].count, text: heading[2]))
                index += 1
                continue
            }
            if groups(ruleRegex, line) != nil {
                flushParagraph()
                blocks.append(.rule)
                index += 1
                continue
            }
            if isQuote(line) {
                flushParagraph()
                var quoted: [String] = []
                while index < lines.count, isQuote(lines[index]) {
                    var content = lines[index].trimmingCharacters(in: .whitespaces)
                    content.removeFirst()
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoted.append(content)
                    index += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
                continue
            }
            if trimmed.contains("|"), index + 1 < lines.count,
               lines[index + 1].contains("-"), groups(tableDividerRegex, lines[index + 1]) != nil {
                flushParagraph()
                let header = splitTableRow(line)
                var rows: [[String]] = []
                index += 2
                while index < lines.count,
                      lines[index].contains("|"),
                      !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    var row = splitTableRow(lines[index])
                    if row.count < header.count {
                        row.append(contentsOf: Array(repeating: "", count: header.count - row.count))
                    }
                    rows.append(Array(row.prefix(header.count)))
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }
            if groups(listRegex, line) != nil {
                flushParagraph()
                var items: [AgentMarkdownListItem] = []
                while index < lines.count {
                    let current = lines[index]
                    if let item = groups(listRegex, current) {
                        let indent = item[1].reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                        let rawMarker = item[2]
                        let marker = rawMarker.first?.isNumber == true
                            ? rawMarker.replacingOccurrences(of: ")", with: ".")
                            : "•"
                        items.append(AgentMarkdownListItem(marker: marker, level: min(4, indent / 2), text: item[3]))
                        index += 1
                    } else if current.trimmingCharacters(in: .whitespaces).isEmpty {
                        // 列表项之间允许空行；空行后不再是列表项则结束
                        if index + 1 < lines.count, groups(listRegex, lines[index + 1]) != nil {
                            index += 1
                        } else {
                            break
                        }
                    } else if current.hasPrefix(" ") || current.hasPrefix("\t"),
                              !isFence(current), !items.isEmpty {
                        // 缩进的续行并入上一项
                        items[items.count - 1].text += "\n" + current.trimmingCharacters(in: .whitespaces)
                        index += 1
                    } else {
                        break
                    }
                }
                // 归一化缩进层级：以最浅的一项为 0 级
                let base = items.map(\.level).min() ?? 0
                blocks.append(.list(items.map { AgentMarkdownListItem(marker: $0.marker, level: $0.level - base, text: $0.text) }))
                continue
            }

            paragraph.append(trimmed)
            index += 1
        }
        flushParagraph()
        return blocks
    }
}

// MARK: - 渲染

/// Filmly Agent 专用 Markdown 渲染组件（双主题语义适配），移植自 Flutter `AgentMarkdownView`：
/// - 内联与代码块使用语义次级表面色 `surface2`；
/// - 链接、引用左边界与脉冲指示器使用品牌强调色；
/// - 支持选中复制与流式安全补全。
struct AgentMarkdownView: View {
    @Environment(\.filmlyTokens) private var t

    let data: String
    var isStreaming = false
    var textColor: Color?
    var selectable = true

    private static let baseSize: CGFloat = 14.5

    var body: some View {
        let normalized = agentSanitizeStreamingMarkdown(data, isStreaming: isStreaming)
        if !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let blocks = AgentMarkdownParser.parse(normalized)
            content(blocks)
        }
    }

    @ViewBuilder
    private func content(_ blocks: [AgentMarkdownBlock]) -> some View {
        let stack = VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if selectable {
            stack.textSelection(.enabled)
        } else {
            stack
        }
    }

    private var foreground: Color { textColor ?? t.textPrimary }

    /// Flutter `height` 为行高倍数；SwiftUI 以额外行距近似。
    private func spacing(_ size: CGFloat, _ height: CGFloat) -> CGFloat {
        max(0, size * (height - 1.2))
    }

    @ViewBuilder
    private func blockView(_ block: AgentMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            headingView(level: level, text: text)
        case .paragraph(let text):
            inlineText(text, size: Self.baseSize, color: foreground)
                .lineSpacing(spacing(Self.baseSize, 1.6))
                .fixedSize(horizontal: false, vertical: true)
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(t.textPrimary)
                    .lineSpacing(spacing(13, 1.45))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.surface2))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
            )
        case .quote(let text):
            inlineText(text, size: 14, color: t.textSecondary)
                .lineSpacing(spacing(14, 1.55))
                .fixedSize(horizontal: false, vertical: true)
                .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(t.surface1)
                .overlay(alignment: .leading) {
                    Rectangle().fill(t.accent).frame(width: 3)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .list(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(item.marker)
                            .font(.system(size: Self.baseSize, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(foreground)
                            .padding(.trailing, 6)
                            .frame(minWidth: 22, alignment: .trailing)
                        inlineText(item.text, size: Self.baseSize, color: foreground)
                            .lineSpacing(spacing(Self.baseSize, 1.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.level) * 22)
                }
            }
        case .rule:
            Rectangle().fill(t.divider).frame(height: 0.5).frame(maxWidth: .infinity)
        case .table(let header, let rows):
            tableView(header: header, rows: rows)
        }
    }

    @ViewBuilder
    private func headingView(level: Int, text: String) -> some View {
        switch level {
        case 1:
            inlineText(text, size: 20, weight: .bold, color: foreground)
                .tracking(-0.3)
                .lineSpacing(spacing(20, 1.35))
                .padding(.top, 6)
                .padding(.bottom, 2)
        case 2:
            inlineText(text, size: 17.5, weight: .bold, color: foreground)
                .tracking(-0.2)
                .lineSpacing(spacing(17.5, 1.38))
                .padding(.top, 5)
                .padding(.bottom, 2)
        case 3:
            inlineText(text, size: 15.5, weight: .bold, color: foreground)
                .lineSpacing(spacing(15.5, 1.4))
                .padding(.top, 4)
                .padding(.bottom, 2)
        case 4, 5:
            inlineText(text, size: Self.baseSize, weight: .semibold, color: foreground)
                .lineSpacing(spacing(Self.baseSize, 1.45))
        default:
            inlineText(text, size: 13.5, weight: .semibold, color: t.textSecondary)
                .lineSpacing(spacing(13.5, 1.6))
        }
    }

    private func tableView(header: [String], rows: [[String]]) -> some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                    tableCell(cell, isHeader: true)
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        tableCell(cell, isHeader: false)
                    }
                }
            }
        }
        .overlay(Rectangle().strokeBorder(t.divider, lineWidth: 0.8))
    }

    private func tableCell(_ text: String, isHeader: Bool) -> some View {
        inlineText(text, size: 13, weight: isHeader ? .bold : .regular, color: foreground)
            .lineSpacing(isHeader ? spacing(13, 1.6) : spacing(13, 1.45))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(Rectangle().strokeBorder(t.divider, lineWidth: 0.4))
    }

    /// 行内样式：加粗 / 斜体 / 删除线 / 行内代码 / 链接。
    private func inlineText(
        _ source: String,
        size: CGFloat,
        weight: Font.Weight = .regular,
        color: Color
    ) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard var attributed = try? AttributedString(markdown: source, options: options) else {
            return Text(source).font(.system(size: size, weight: weight)).foregroundColor(color)
        }

        for run in attributed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var font = Font.system(size: size, weight: weight)
            var runColor = color

            if intent.contains(.code) {
                font = .system(size: 13, design: .monospaced)
                runColor = t.textPrimary
                attributed[run.range].backgroundColor = t.surface2
            } else {
                if intent.contains(.stronglyEmphasized) {
                    font = .system(size: size, weight: .bold)
                }
                if intent.contains(.emphasized) {
                    font = font.italic()
                }
            }
            if intent.contains(.strikethrough) {
                attributed[run.range].strikethroughStyle = .single
                runColor = t.textMuted
            }
            if run.link != nil {
                runColor = t.accent
                attributed[run.range].underlineStyle = .single
            }
            attributed[run.range].font = font
            attributed[run.range].foregroundColor = runColor
        }
        return Text(attributed)
    }
}

// MARK: - 流式生成指示条

/// 流式生成态脉冲指示与快速停止行：仅在生成进行中挂载。对应 Flutter `AgentStreamingPulseBar`。
struct AgentStreamingPulseBar: View {
    @Environment(\.filmlyTokens) private var t

    let onStop: () -> Void
    var statusText = "正在生成…"

    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(t.accent)
                .frame(width: 7, height: 7)
                .opacity(pulsing ? 1.0 : 0.35)
                .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulsing)
            Text(statusText)
                .font(.system(size: 12))
                .foregroundStyle(t.textMuted)
                .lineLimit(1)
                .padding(.leading, 7)
            Button(action: onStop) {
                HStack(spacing: 3) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 8, weight: .bold))
                    Text("停止生成")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(t.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(t.surface1))
                .overlay(Capsule().strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.leading, 10)
            .accessibilityIdentifier("agent_live_stop_button")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent_streaming_indicator")
        .onAppear { pulsing = true }
    }
}
