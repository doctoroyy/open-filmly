import OpenFilmlyCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - 平台与排版辅助

enum MediaDetailPlatform {
    /// 对应 Flutter `PlatformCapabilities.isMobile`（iOS / iPadOS 走沉浸式移动布局）。
    static var isMobile: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    /// Flutter `MediaQuery.sizeOf(context).height` 的近似：当前屏幕 / 窗口高度。
    @MainActor
    static var viewportHeight: CGFloat {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
        return window?.bounds.height ?? 800
        #else
        return NSApp.keyWindow?.contentLayoutRect.height ?? NSApp.mainWindow?.frame.height ?? 800
        #endif
    }

    @MainActor
    static func lightImpact() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
}

extension View {
    /// 还原 Flutter 的文本行盒：行高 = 字号 × `multiple`。
    ///
    /// Flutter 侧是 Material 3，没有显式写 `height` 的 `Text` 会继承默认行高 1.43，
    /// 所以这里的默认值也是 1.43；源码里显式写了 `height` 的地方传入对应倍数。
    /// 行与行之间补足差值，首行之上、末行之下各补半个差值，单行文本的占位高度也与 Flutter 一致。
    func mediaDetailLineHeight(fontSize: CGFloat, multiple: CGFloat = 1.43) -> some View {
        let extra = max(0, fontSize * multiple - MediaDetailTextMetrics.naturalLineHeight(fontSize))
        return lineSpacing(extra).padding(.vertical, extra / 2)
    }

    /// 单行文本专用：把行盒压到比系统自然行高更矮的 `字号 × multiple`
    ///（Flutter 源码里显式写了 `height: 1.1` 之类的徽章文字），文字在盒内垂直居中。
    func mediaDetailTightLine(fontSize: CGFloat, multiple: CGFloat) -> some View {
        frame(height: fontSize * multiple)
    }

    /// Material 3 默认字距：没有显式写 `letterSpacing` 的文本继承 0.25。
    /// 作用于整棵子树，`Text` 上显式写的 `.tracking(...)` 优先。
    func mediaDetailDefaultTracking() -> some View {
        tracking(0.25)
    }
}

/// Material 图标与 SF Symbol 的字面尺寸不同：Material 的 `size` 是含留白的方框，
/// 这里把符号放进同样大小的方框里，并按视觉重量收一点字号。
struct MediaDetailIcon: View {
    let systemName: String
    let size: CGFloat
    var weight: Font.Weight = .semibold
    var scale: CGFloat = 0.74

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * scale, weight: weight))
            // Material 的 auto_fix_high 魔法棒是「左下 → 右上」，SF 的魔法棒方向相反，水平镜像后与原版一致。
            .scaleEffect(x: systemName == MediaDetailSymbol.rematch ? -1 : 1, y: 1)
            .frame(width: size, height: size)
    }
}

enum MediaDetailSymbol {
    /// 「修正影片匹配」（Material `auto_fix_high_rounded`）。
    static let rematch = "wand.and.stars"
}

/// 系统字体在 SwiftUI `Text` 里的自然行高（按字号缓存）。
///
/// 不同字号的自然行高并不是固定倍数（macOS 上 11pt 是 14、13pt 是 16、18pt 是 21），
/// 还原 Flutter 行高时要减去的是这个实测值，而不是一个估算的 1.2 倍。
@MainActor
enum MediaDetailTextMetrics {
    private static var cache: [CGFloat: CGFloat] = [:]

    static func naturalLineHeight(_ fontSize: CGFloat) -> CGFloat {
        if let hit = cache[fontSize] { return hit }
        #if canImport(UIKit)
        let value = UIFont.systemFont(ofSize: fontSize).lineHeight
        #else
        let probe = NSHostingView(rootView: Text("永A").font(.system(size: fontSize)).fixedSize())
        let measured = probe.fittingSize.height
        let value = measured > 0 ? measured : fontSize * 1.2
        #endif
        cache[fontSize] = value
        return value
    }
}

// MARK: - 触感缩放（FilmlyTapScale）

/// 轻量按压缩放反馈，对应 Flutter `FilmlyTapScale`（120ms easeOutCubic）。
struct MediaDetailPressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 带按压缩放与（移动端）轻触感的点击容器。`action` 为 `nil` 时不可点也不缩放。
struct MediaDetailTapScale<Label: View>: View {
    var pressedScale: CGFloat = 0.96
    let action: (() -> Void)?
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button {
            guard let action else { return }
            MediaDetailPlatform.lightImpact()
            action()
        } label: {
            label()
        }
        .buttonStyle(MediaDetailPressStyle(pressedScale: action == nil ? 1 : pressedScale))
        .allowsHitTesting(action != nil)
    }
}

// MARK: - 加载指示器（FilmlyLoadingIndicator）

/// iOS 用系统菊花，其余平台用品牌强调色细线圆环。
struct MediaDetailSpinner: View {
    @Environment(\.filmlyTokens) private var t
    var radius: CGFloat = 12
    var color: Color?

    #if !os(iOS)
    @State private var spinning = false
    #endif

    var body: some View {
        #if os(iOS)
        ProgressView()
            .progressViewStyle(.circular)
            .tint(color ?? t.textSecondary)
            .scaleEffect(radius / 10)
            .frame(width: radius * 2, height: radius * 2)
        #else
        Circle()
            .trim(from: 0.08, to: 0.78)
            .stroke(color ?? t.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .frame(width: radius * 2, height: radius * 2)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
            .onAppear { spinning = true }
        #endif
    }
}

// MARK: - 错误态（FilmlyErrorState）

struct MediaDetailErrorState: View {
    @Environment(\.filmlyTokens) private var t
    let message: String
    var compact = false
    var onRetry: (() -> Void)?

    var body: some View {
        if compact {
            HStack(spacing: 0) {
                MediaDetailIcon(systemName: "exclamationmark.circle", size: 20, weight: .regular, scale: 0.82)
                    .foregroundStyle(t.textMuted)
                Text(message)
                    .font(.system(size: 13))
                    .mediaDetailLineHeight(fontSize: 13)
                    .foregroundStyle(t.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                if let onRetry {
                    MediaDetailTapScale(pressedScale: 0.97, action: onRetry) {
                        Text("重试")
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(-0.2)
                            .foregroundStyle(t.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                    }
                }
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 12)
        } else {
            VStack(spacing: 0) {
                MediaDetailIcon(systemName: "exclamationmark.circle", size: 32, weight: .regular, scale: 0.82)
                    .foregroundStyle(t.textMuted)
                    .frame(width: 72, height: 72)
                    .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(t.surface2))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                    )
                Text("出错了")
                    .font(.system(size: 18, weight: .bold))
                    .tracking(-0.3)
                    .mediaDetailLineHeight(fontSize: 18)
                    .foregroundStyle(t.textPrimary)
                    .padding(.top, 18)
                Text(message)
                    .font(.system(size: 14))
                    .mediaDetailLineHeight(fontSize: 14, multiple: 1.5)
                    .foregroundStyle(t.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(.top, 8)
                if let onRetry {
                    MediaDetailTapScale(pressedScale: 0.97, action: onRetry) {
                        HStack(spacing: 8) {
                            MediaDetailIcon(systemName: "arrow.clockwise", size: 18)
                            Text("重试")
                                .font(.system(size: 14, weight: .semibold))
                                .tracking(-0.2)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(t.onAccent)
                        .padding(.horizontal, 18)
                        .frame(height: 44)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.accent))
                    }
                    .padding(.top, 20)
                }
            }
            .padding(.vertical, 48)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - 卡片阴影（FilmlyThemeTokens.cardShadow）

extension View {
    /// 对应 Flutter `t.cardShadow`：深色 `#000 24% / blur 16 / y 6`，浅色 `#1A1714 5% / blur 12 / y 3`。
    func mediaDetailCardShadow(_ t: FilmlyThemeTokens) -> some View {
        shadow(
            color: t.isDark ? Color(argb: 0x3D00_0000) : Color(argb: 0x0D1A_1714),
            radius: t.isDark ? 8 : 6,
            x: 0,
            y: t.isDark ? 6 : 3
        )
    }
}

// MARK: - 横向列表裁剪

/// 只在水平方向按容器边缘裁剪、垂直方向向外放宽的裁剪形状。
private struct MediaDetailHorizontalClipShape: Shape {
    var verticalBleed: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: 0, dy: -verticalBleed))
    }
}

extension View {
    /// 横向滚动列表专用：左右仍按页面留白处裁剪（与 Flutter 的 ListView 视口一致），
    /// 但上下放宽，卡片投影与悬停上浮不会被滚动容器切出一条硬边。
    func mediaDetailHorizontalScrollClip(verticalBleed: CGFloat = 28) -> some View {
        scrollClipDisabled()
            .clipShape(MediaDetailHorizontalClipShape(verticalBleed: verticalBleed))
    }
}

// MARK: - 多级回退网络图片（_FallbackNetworkImage）

#if canImport(UIKit)
typealias MediaDetailPlatformImage = UIImage
#elseif canImport(AppKit)
typealias MediaDetailPlatformImage = NSImage
#endif

/// 已解码图片的进程内缓存：再次进入详情页或横向列表回滚时同步命中，不再闪占位图。
private final class MediaDetailDecodedImageCache: @unchecked Sendable {
    static let shared = MediaDetailDecodedImageCache()
    private let cache = NSCache<NSString, MediaDetailPlatformImage>()

    private init() {
        cache.countLimit = 160
    }

    func image(forKey key: String) -> MediaDetailPlatformImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: MediaDetailPlatformImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

private struct MediaDetailImageBox: @unchecked Sendable {
    let image: MediaDetailPlatformImage?
}

/// 按候选地址顺序加载的封面图：前一个失败自动尝试下一个，全部失败后再试本地文件，最后落到占位。
/// 网络请求统一走 `FilmlyImageCache`（系统 `URLSession` + 磁盘缓存 + 降采样）。
struct MediaDetailFallbackImage<Placeholder: View>: View {
    let candidates: [String]
    var localFallbackPath: String?
    var alignment: Alignment = .center
    var maxPixelSize: Int = 780
    /// 参数为 `true` 表示全部候选都已失败（或根本没有可用地址），`false` 表示仍在加载。
    let placeholder: (Bool) -> Placeholder

    @State private var image: MediaDetailPlatformImage?
    @State private var didFail: Bool

    init(
        candidates: [String],
        localFallbackPath: String? = nil,
        alignment: Alignment = .center,
        maxPixelSize: Int = 780,
        @ViewBuilder placeholder: @escaping (Bool) -> Placeholder
    ) {
        self.candidates = candidates
        self.localFallbackPath = localFallbackPath
        self.alignment = alignment
        self.maxPixelSize = maxPixelSize
        self.placeholder = placeholder
        // 内存已命中时首帧直接绘制，跳过淡入。
        let cached = candidates.first.flatMap {
            MediaDetailDecodedImageCache.shared.image(forKey: Self.cacheKey($0, maxPixelSize))
        }
        _image = State(initialValue: cached)
        let hasLocal = !(localFallbackPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        _didFail = State(initialValue: candidates.isEmpty && !hasLocal)
    }

    private static func cacheKey(_ source: String, _ maxPixelSize: Int) -> String {
        "\(source)#\(maxPixelSize)"
    }

    private var loadKey: String {
        candidates.joined(separator: "\n") + "|" + (localFallbackPath ?? "") + "|\(maxPixelSize)"
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                placeholder(didFail)
                    .frame(width: geo.size.width, height: geo.size.height)
                if let image {
                    platformImage(image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: alignment)
                        .clipped()
                        .transition(.opacity)
                }
            }
        }
        .task(id: loadKey) { await load() }
    }

    private func platformImage(_ image: MediaDetailPlatformImage) -> Image {
        #if canImport(UIKit)
        return Image(uiImage: image)
        #else
        return Image(nsImage: image)
        #endif
    }

    private func load() async {
        for candidate in candidates {
            let key = Self.cacheKey(candidate, maxPixelSize)
            if let hit = MediaDetailDecodedImageCache.shared.image(forKey: key) {
                image = hit
                return
            }
            guard let url = URL(string: candidate) else { continue }
            let limit = maxPixelSize
            guard let data = try? await FilmlyImageCache.shared.loadImageData(from: url, maxPixelSize: limit),
                  let decoded = await Self.decode(data) else {
                if Task.isCancelled { return }
                continue
            }
            MediaDetailDecodedImageCache.shared.store(decoded, forKey: key)
            present(decoded)
            return
        }

        if let local = await loadLocalFallback() {
            present(local)
            return
        }
        if !Task.isCancelled {
            image = nil
            didFail = true
        }
    }

    private func present(_ decoded: MediaDetailPlatformImage) {
        guard !Task.isCancelled else { return }
        didFail = false
        if image == nil {
            withAnimation(.easeOut(duration: 0.12)) { image = decoded }
        } else {
            image = decoded
        }
    }

    /// 仅当回退路径是本地文件（不是网络地址 / TMDB 相对路径）且文件存在时才使用。
    private func loadLocalFallback() async -> MediaDetailPlatformImage? {
        guard let path = localFallbackPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty,
              MediaDetailLibrary.networkImageUrl(path) == nil else { return nil }
        let key = Self.cacheKey(path, maxPixelSize)
        if let hit = MediaDetailDecodedImageCache.shared.image(forKey: key) { return hit }
        // 将 FileManager.fileExists 检查移入后台线程，不阻塞主线程。
        let exists = await Task.detached(priority: .userInitiated) {
            FileManager.default.fileExists(atPath: path)
        }.value
        guard exists else { return nil }
        let limit = maxPixelSize
        guard let data = try? await FilmlyImageCache.shared.loadImageData(
            from: URL(fileURLWithPath: path),
            maxPixelSize: limit
        ), let decoded = await Self.decode(data) else { return nil }
        MediaDetailDecodedImageCache.shared.store(decoded, forKey: key)
        return decoded
    }

    /// 在后台线程解码（并预先完成位图解压），避免大图首次上屏时卡主线程。
    private static func decode(_ data: Data) async -> MediaDetailPlatformImage? {
        await Task.detached(priority: .userInitiated) {
            #if canImport(UIKit)
            let decoded = UIImage(data: data)
            return MediaDetailImageBox(image: decoded?.preparingForDisplay() ?? decoded)
            #else
            return MediaDetailImageBox(image: NSImage(data: data))
            #endif
        }.value.image
    }
}

// MARK: - 自动换行布局（Wrap）

/// 对应 Flutter `Wrap(spacing:, runSpacing:)`，行内垂直居中。
struct MediaDetailFlowLayout: Layout {
    var spacing: CGFloat = 6
    var runSpacing: CGFloat = 6

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if !current.indices.isEmpty, needed > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = rows(maxWidth: maxWidth, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + runSpacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(maxWidth: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + runSpacing
        }
    }
}

// MARK: - 内容自适应高度的底部弹层（showModalBottomSheet + mainAxisSize.min）

private struct MediaDetailHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct MediaDetailBodyHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 高度随内容收缩、超过 `maxHeight` 后内部滚动的容器（Flutter `Flexible(SingleChildScrollView)`）。
struct MediaDetailShrinkScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: () -> Content

    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: MediaDetailBodyHeightKey.self, value: geo.size.height)
                    }
                )
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(contentHeight, maxHeight))
        .onPreferenceChange(MediaDetailBodyHeightKey.self) { value in
            if abs(value - contentHeight) > 0.5 { contentHeight = value }
        }
    }
}

/// 底部弹层骨架：顶部拖拽条 + 固定头部 + 可滚动正文 + 固定底部。
/// 高度随内容收缩，超过屏幕高度的 `maxHeightFraction` 后正文区域内部滚动。
struct MediaDetailBottomSheet<Header: View, ScrollBody: View, Footer: View>: View {
    @Environment(\.filmlyTokens) private var t

    let maxHeightFraction: CGFloat
    /// 桌面端面板的最大宽度（Material 3 底部弹层默认上限 640）。
    var desktopWidth: CGFloat = 640
    @ViewBuilder let header: () -> Header
    @ViewBuilder let scrollBody: () -> ScrollBody
    @ViewBuilder let footer: () -> Footer

    @State private var bodyHeight: CGFloat = 0
    @State private var totalHeight: CGFloat = 0
    @State private var chromeHeight: CGFloat = 120

    private var maxTotalHeight: CGFloat {
        MediaDetailPlatform.viewportHeight * maxHeightFraction
    }

    private var bodyFrameHeight: CGFloat {
        min(bodyHeight, max(80, maxTotalHeight - chromeHeight))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(t.surface3)
                .frame(width: 36, height: 4)
                .frame(maxWidth: .infinity)
            header()
            ScrollView {
                scrollBody()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: MediaDetailBodyHeightKey.self, value: geo.size.height)
                        }
                    )
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: bodyFrameHeight)
            footer()
        }
        .padding(EdgeInsets(top: 10, leading: 20, bottom: 20, trailing: 20))
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: MediaDetailHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(MediaDetailBodyHeightKey.self) { value in
            if abs(value - bodyHeight) > 0.5 { bodyHeight = value }
        }
        .onPreferenceChange(MediaDetailHeightKey.self) { value in
            if abs(value - totalHeight) > 0.5 { totalHeight = value }
            let chrome = value - bodyFrameHeight
            if chrome > 0, abs(chrome - chromeHeight) > 0.5 { chromeHeight = chrome }
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(max(120, totalHeight))])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(22)
        .presentationBackground(t.surface1)
        #else
        .frame(maxWidth: desktopWidth)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous)
                .fill(t.surface1)
        )
        .shadow(color: t.floatingShadowColor, radius: 14, x: 0, y: -2)
        #endif
    }
}

// MARK: - 桌面端窗口内浮层（showDialog / showModalBottomSheet）

#if !os(iOS)
enum MediaDetailDesktopModalPlacement {
    case center
    case bottom
}

/// 桌面端的模态浮层：半透明遮罩 + 居中对话框或贴底面板。点击遮罩或按 Esc 关闭。
struct MediaDetailDesktopModalLayer<Panel: View>: View {
    let placement: MediaDetailDesktopModalPlacement
    let barrierOpacity: Double
    let onDismiss: () -> Void
    @ViewBuilder let panel: () -> Panel

    var body: some View {
        ZStack(alignment: placement == .bottom ? .bottom : .center) {
            Color.black.opacity(barrierOpacity)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
                .accessibilityIdentifier("detail_modal_barrier")

            // Esc 关闭（面板自身没有取消按钮时兜底）。
            Button(action: onDismiss) { EmptyView() }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)

            panel()
                .padding(placement == .bottom ? 0 : 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }
}
#endif
