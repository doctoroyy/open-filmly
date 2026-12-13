import OpenFilmlyCore
import SwiftUI

#if os(macOS)
import AppKit
#endif

/// 底部统一悬浮 Composer（移植自 Flutter `AgentComposer`）：
/// - 输入 `/` 自动在上方弹出轻量斜杠命令面板；
/// - 底部内置克制的模式微标（点击快速前往 AI 服务配置页）；
/// - 运行中将发送按钮切换为「停止生成」按钮；
/// - 桌面端支持 `Enter` 发送、`Shift+Enter` 换行、`Esc` 停止生成，并兼容 `Cmd/Ctrl+Enter` 发送；
/// - iOS 适配底部安全区与键盘弹起空间压缩。
struct AgentComposer: View {
    @Environment(\.filmlyTokens) private var t

    @Binding var text: String
    let isRunning: Bool
    let hasApiKey: Bool
    let compactHeight: Bool
    var queuedPrompts: [String] = []
    let onSend: (String) -> Void
    let onStop: () -> Void
    let onTapModeBadge: () -> Void
    let onClearSession: () -> Void
    var onRemoveQueued: ((Int) -> Void)? = nil

    @FocusState private var inputFocused: Bool
    @State private var focusRequest = 0
    #if os(macOS)
    @State private var inputHeight: CGFloat = 0
    #endif

    private var isMobile: Bool { FilmlyMetrics.isMobilePlatform }
    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var slashMatches: [AgentSlashCommandSpec] { AgentSlashCommands.matchSuggestions(text) }
    private var maxLines: Int { compactHeight ? 3 : 5 }

    var body: some View {
        let hPad = FilmlyMetrics.pageHorizontalPadding(isMobile: isMobile)
        let matches = slashMatches

        VStack(spacing: 0) {
            if !queuedPrompts.isEmpty {
                AgentPromptQueueBar(prompts: queuedPrompts) { idx in
                    onRemoveQueued?(idx)
                }
                .padding(.bottom, 8)
            }
            if !matches.isEmpty && !isRunning {
                AgentSlashMenu(commands: matches, onSelect: handleSelectSlash)
                    .padding(.bottom, 8)
            }
            inputCard
        }
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .padding(.top, compactHeight ? 4 : 8)
        .padding(.horizontal, hPad)
        .padding(.bottom, isMobile ? (compactHeight ? 6 : 10) : 16)
    }

    private var inputCard: some View {
        VStack(spacing: compactHeight ? 4 : 8) {
            inputField
            actionRow
        }
        .padding(.top, compactHeight ? 6 : 10)
        .padding(.leading, 14)
        .padding(.bottom, compactHeight ? 6 : 8)
        .padding(.trailing, 10)
        .filmlyFloatingDecoration(radius: 18)
    }

    private var actionRow: some View {
        HStack(spacing: 0) {
            AgentModeBadge(hasApiKey: hasApiKey, onTap: onTapModeBadge)
            Spacer(minLength: 8)
            if !isMobile && !isRunning {
                Text("Enter 发送 · Shift+Enter 换行")
                    .font(.system(size: 11))
                    .foregroundStyle(t.textMuted)
                    .lineLimit(1)
                    .padding(.trailing, 10)
            }
            if isRunning {
                if hasText {
                    AgentActionCircleButton(
                        tooltip: "加入待发队列",
                        background: t.accent,
                        foreground: t.onAccent,
                        systemName: "text.badge.plus",
                        iconSize: 13,
                        isEnabled: true,
                        action: handleSubmit
                    )
                    .padding(.trailing, 8)
                    .accessibilityIdentifier("agent_queue_send_button")
                }
                AgentActionCircleButton(
                    tooltip: "停止生成 (Esc)",
                    background: t.primary,
                    foreground: t.onPrimary,
                    systemName: "stop.fill",
                    iconSize: 12,
                    isEnabled: true,
                    action: onStop
                )
                .accessibilityIdentifier("agent_stop_button")
            } else {
                AgentActionCircleButton(
                    tooltip: "发送",
                    background: hasText ? t.accent : t.surface2,
                    foreground: hasText ? t.onAccent : t.textMuted,
                    systemName: "arrow.up",
                    iconSize: 14,
                    isEnabled: hasText,
                    action: handleSubmit
                )
                .accessibilityIdentifier("agent_send_button")
            }
        }
    }

    // MARK: 输入框

    @ViewBuilder
    private var inputField: some View {
        #if os(macOS)
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text("输入问题，或键入 / 使用快捷指令…")
                    .font(.system(size: 14))
                    .foregroundStyle(t.textMuted)
                    .padding(.horizontal, 2)
                    .padding(.vertical, 4)
                    .allowsHitTesting(false)
            }
            AgentComposerTextView(
                text: $text,
                measuredHeight: $inputHeight,
                maxLines: maxLines,
                textColor: NSColor(t.textPrimary),
                cursorColor: NSColor(t.accent),
                focusRequest: focusRequest,
                onSubmit: handleSubmit,
                onEscape: {
                    guard isRunning else { return false }
                    onStop()
                    return true
                }
            )
            .frame(height: max(inputHeight, AgentComposerTextView.lineHeight + 8))
            .accessibilityIdentifier("agent_prompt_field")
        }
        .onAppear { focusRequest += 1 }
        #else
        TextField(
            "",
            text: $text,
            prompt: Text("输入问题，或键入 / 使用快捷指令…")
                .font(.system(size: 14))
                .foregroundColor(t.textMuted),
            axis: .vertical
        )
        .lineLimit(1...maxLines)
        .textFieldStyle(.plain)
        .font(.system(size: 14.5))
        .lineSpacing(14.5 * 0.25)
        .foregroundStyle(t.textPrimary)
        .tint(t.accent)
        .submitLabel(.send)
        .focused($inputFocused)
        .frame(minHeight: 21)
        .padding(.horizontal, 2)
        .padding(.vertical, 4)
        .onChange(of: text) { oldValue, newValue in
            // 多行输入框的「发送」键会插入换行：识别为提交并还原文本
            guard Self.isSingleNewlineInsertion(old: oldValue, new: newValue) else { return }
            text = oldValue
            handleSubmit()
        }
        .onKeyPress(.return, phases: .down) { press in
            // 外接键盘：Cmd/Ctrl+Enter 发送
            guard press.modifiers.contains(.command) || press.modifiers.contains(.control) else { return .ignored }
            handleSubmit()
            return .handled
        }
        .onKeyPress(.escape, phases: .down) { _ in
            guard isRunning else { return .ignored }
            onStop()
            return .handled
        }
        .onChange(of: focusRequest) { _, _ in inputFocused = true }
        .accessibilityIdentifier("agent_prompt_field")
        #endif
    }

    #if !os(macOS)
    /// `new` 是否恰好是在 `old` 的某个位置插入了一个换行。
    private static func isSingleNewlineInsertion(old: String, new: String) -> Bool {
        guard new.count == old.count + 1 else { return false }
        var oldIndex = old.startIndex
        var newIndex = new.startIndex
        while oldIndex < old.endIndex, old[oldIndex] == new[newIndex] {
            oldIndex = old.index(after: oldIndex)
            newIndex = new.index(after: newIndex)
        }
        guard new[newIndex] == "\n" else { return false }
        return new[new.index(after: newIndex)...] == old[oldIndex...]
    }
    #endif

    // MARK: 行为

    private func handleSubmit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        text = ""
        if trimmed == "/clear" {
            onClearSession()
            return
        }
        onSend(trimmed)
    }

    private func handleSelectSlash(_ item: AgentSlashCommandSpec) {
        if item.type == .clear {
            text = ""
            onClearSession()
            return
        }
        if AgentSlashCommands.shouldSendImmediately(item.type) {
            text = ""
            onSend(item.command)
            return
        }
        text = "\(item.command) "
        focusRequest += 1
    }
}

// MARK: - 斜杠命令浮层

/// 轻量斜杠命令提示浮层（双主题语义 Floating Surface）。移植自 Flutter `AgentSlashMenu`。
private struct AgentSlashMenu: View {
    @Environment(\.filmlyTokens) private var t

    let commands: [AgentSlashCommandSpec]
    let onSelect: (AgentSlashCommandSpec) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(commands.enumerated()), id: \.element.id) { index, spec in
                if index > 0 {
                    Rectangle().fill(t.divider).frame(height: 0.5).padding(.horizontal, 14)
                }
                AgentSlashCommandRow(spec: spec) { onSelect(spec) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .filmlyFloatingDecoration(radius: 14)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent_slash_menu")
    }
}

private struct AgentSlashCommandRow: View {
    @Environment(\.filmlyTokens) private var t

    let spec: AgentSlashCommandSpec
    let onTap: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 0) {
                Text(spec.command)
                    .font(.custom("Menlo", size: 13).weight(.bold))
                    .foregroundStyle(t.accent)
                Text(spec.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(t.textPrimary)
                    .padding(.leading, 8)
                Text(spec.description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(t.textMuted)
                    .lineLimit(1)
                    .padding(.leading, 10)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(hovered ? t.surface2 : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityIdentifier("agent_slash_item_\(spec.type.rawValue)")
    }
}

// MARK: - 模式微标与圆形操作按钮

private struct AgentModeBadge: View {
    @Environment(\.filmlyTokens) private var t

    let hasApiKey: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Circle()
                    .fill(hasApiKey ? t.success : t.textMuted)
                    .frame(width: 6, height: 6)
                Text(hasApiKey ? "模型已就绪" : "离线规则 · 配置 AI")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(t.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(t.surface2))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("agent_mode_badge")
    }
}

private struct AgentActionCircleButton: View {
    let tooltip: String
    let background: Color
    let foreground: Color
    let systemName: String
    let iconSize: CGFloat
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 34, height: 34)
                .background(Circle().fill(background))
                .contentShape(Circle())
                .animation(.easeInOut(duration: 0.14), value: isEnabled)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

// MARK: - macOS 原生多行输入

#if os(macOS)
/// 基于 `NSTextView` 的自增高输入框：精确处理 Enter / Shift+Enter / Cmd+Enter / Esc，
/// 且在输入法组词期间不拦截回车（对应 Flutter `_handleInputKeyEvent`）。
private struct AgentComposerTextView: NSViewRepresentable {
    static let fontSize: CGFloat = 14.5
    static let lineSpacing: CGFloat = 14.5 * 0.25
    static var lineHeight: CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize)
        return ceil(font.ascender - font.descender + font.leading) + lineSpacing
    }

    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    let maxLines: Int
    let textColor: NSColor
    let cursorColor: NSColor
    let focusRequest: Int
    let onSubmit: () -> Void
    let onEscape: () -> Bool

    final class KeyAwareTextView: NSTextView {
        var submitHandler: (() -> Void)?
        var escapeHandler: (() -> Bool)?

        override func keyDown(with event: NSEvent) {
            // 输入法组词选词期间不拦截，避免打断中文输入确认候选词
            guard !hasMarkedText() else {
                super.keyDown(with: event)
                return
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            switch event.keyCode {
            case 36, 76: // Return / 小键盘 Enter
                if flags.contains(.command) || flags.contains(.control) {
                    submitHandler?()
                } else if flags.contains(.shift) {
                    insertNewlineIgnoringFieldEditor(nil)
                } else if flags.contains(.option) {
                    super.keyDown(with: event)
                } else {
                    submitHandler?()
                }
            case 53: // Esc
                if escapeHandler?() != true {
                    super.keyDown(with: event)
                }
            default:
                super.keyDown(with: event)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AgentComposerTextView
        var lastFocusRequest = 0

        init(_ parent: AgentComposerTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if parent.text != textView.string {
                parent.text = textView.string
            }
            remeasure(textView)
        }

        @MainActor
        func remeasure(_ textView: NSTextView) {
            guard let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container).height
            let inset = textView.textContainerInset.height * 2
            let minHeight = AgentComposerTextView.lineHeight + inset
            let maxHeight = AgentComposerTextView.lineHeight * CGFloat(parent.maxLines) + inset
            let target = min(maxHeight, max(minHeight, ceil(used) + inset))
            if abs(parent.measuredHeight - target) > 0.5 {
                let binding = parent.$measuredHeight
                DispatchQueue.main.async { binding.wrappedValue = target }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true

        let textView = KeyAwareTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: 4)
        textView.textContainer?.lineFragmentPadding = 2
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityIdentifier("agent_prompt_field")
        applyStyle(to: textView)
        textView.string = text
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? KeyAwareTextView else { return }
        textView.submitHandler = onSubmit
        textView.escapeHandler = onEscape
        applyStyle(to: textView)
        if textView.string != text, !textView.hasMarkedText() {
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        context.coordinator.remeasure(textView)
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { [weak textView] in
                guard let textView else { return }
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    private func applyStyle(to textView: NSTextView) {
        let font = NSFont.systemFont(ofSize: Self.fontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = Self.lineSpacing
        textView.font = font
        textView.textColor = textColor
        textView.insertionPointColor = cursorColor
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph,
        ]
    }
}
#endif
