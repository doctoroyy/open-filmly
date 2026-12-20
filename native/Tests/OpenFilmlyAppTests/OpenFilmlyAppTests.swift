import AVFoundation
import CoreVideo
import Foundation
import OpenFilmlyCore
import SwiftUI
import XCTest
#if os(macOS)
import AppKit
#endif
@testable import OpenFilmlyApp

final class OpenFilmlyAppTests: XCTestCase {
    @MainActor
    func testModelAccessChecksConsentEvenForBackgroundWorkAndQueuedPrompts() async throws {
        let state = AppState(inMemory: true)
        let oldSettings = LlmSettings(activeProviderId: "ollama", providers: ["ollama": .init()])
        state.config.llm = oldSettings
        let session = AgentSessionController(appState: state)
        XCTAssertTrue(session.hasApiKey)
        state.config.llm = LlmSettings(activeProviderId: "gemini", providers: [
            "gemini": .init(apiKey: "test-only", baseUrl: "https://\(UUID().uuidString).invalid")
        ])
        XCTAssertEqual(state.configAiAccess, .ready)
        XCTAssertTrue(state.contentAccess.needsConsent)
        XCTAssertNil(state.contentAccess.client)
        XCTAssertFalse(session.hasApiKey)
        XCTAssertEqual(session.modeLabel, "本地模式")
        state.entitlementStore.setSimulateLocked(true)
        XCTAssertFalse(state.contentAccess.needsConsent)
        XCTAssertNil(state.contentAccess.client)
        XCTAssertNil(state.contentAccess(for: oldSettings).client)
    }

    func testThemeTokensAndPreferencesMatchDesignSpec() {
        XCTAssertEqual(FilmlyThemePreference.fromStorage(nil), .dark)
        XCTAssertEqual(FilmlyThemePreference.fromStorage("light"), .light)
        XCTAssertEqual(FilmlyThemePreference.fromStorage("SYSTEM"), .system)

        XCTAssertTrue(FilmlyThemeTokens.cinemaDark.isDark)
        XCTAssertFalse(FilmlyThemeTokens.editorialLight.isDark)
        XCTAssertEqual(FilmlyThemeTokens.forScheme(.dark).isDark, true)
        XCTAssertEqual(FilmlyThemeTokens.forScheme(.light).isDark, false)
    }

    @MainActor
    func testAgentFollowUpAndRetryStayInTheirConversation() async throws {
        let suite = "agent.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let entitlement = ProEntitlementStore(userDefaults: defaults, defaultDebugUnlock: false)
        let state = AppState(entitlementStore: entitlement, inMemory: true)
        await state.bootstrap()
        await state.loadDemoLibraryManually()
        let session = AgentSessionController(appState: state)
        await session.sendMessage("/find 沙丘")
        let original = try XCTUnwrap(session.conversationId)
        XCTAssertEqual(session.messages.last?.items.first?.mediaId, "demo-dune2")
        await session.newSession()
        await session.retryLastMessage()
        XCTAssertNil(session.conversationId)
        XCTAssertTrue(session.messages.isEmpty)
        await session.sendMessage("取消收藏第一部")
        XCTAssertTrue(session.messages.last?.toolTraces.isEmpty == true)
        XCTAssertTrue(state.allMedia.contains { $0.id == "demo-dune2" && $0.isFavorite })
        await session.selectSession(original)
        await session.sendMessage("取消收藏第一部")
        XCTAssertEqual(session.messages.last?.items.first?.mediaId, "demo-dune2")
        XCTAssertTrue(state.allMedia.contains { $0.id == "demo-dune2" && !$0.isFavorite })
        await session.deleteSession(original)
        await session.retryLastMessage()
        XCTAssertNil(session.conversationId)
    }

    @MainActor
    func testAppStateSeededDemoWorkflowEndToEnd() async throws {
        let suite = "app.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let entitlement = ProEntitlementStore(userDefaults: defaults, defaultDebugUnlock: true)
        let appState = AppState(entitlementStore: entitlement, inMemory: true)

        // 手动初始化核心并装载演示片库
        await appState.bootstrap()
        await appState.loadDemoLibraryManually()

        XCTAssertFalse(appState.allMedia.isEmpty)
        XCTAssertFalse(appState.continueWatching.isEmpty)
        XCTAssertFalse(appState.smartCollections.isEmpty)
        XCTAssertTrue(appState.entitlementStore.isEntitled)

        // 验证主题切换 dark <-> light
        await appState.setTheme(.light)
        XCTAssertEqual(appState.themePreference, .light)
        XCTAssertEqual(appState.resolvedColorScheme, .light)

        await appState.setTheme(.dark)
        XCTAssertEqual(appState.themePreference, .dark)
        XCTAssertEqual(appState.resolvedColorScheme, .dark)

        // 验证 Ask Filmly 语义搜索
        let ask = await appState.askFilmly(query: "谁控制香料")
        XCTAssertEqual(ask.matchedMediaIds.first, "demo-dune2")
        XCTAssertFalse(ask.citations.isEmpty)

        // 验证防剧透伴看过滤大结局
        let dune = try XCTUnwrap(appState.allMedia.first { $0.id == "demo-dune2" })
        let safeCompanion = await appState.askCompanion(
            media: dune,
            question: "皇位和菲德罗萨大结局是什么",
            positionMs: 500_000,
            durationMs: 9_960_000,
            spoilerFree: true
        )
        XCTAssertTrue(safeCompanion.spoilerSafe)
        XCTAssertFalse(safeCompanion.answer.contains("皇位继承权"))

        // 验证 11 家 AI 服务商配置保存切换
        await appState.updateLlmProvider(
            providerId: "deepseek",
            providerConfig: LlmProviderConfig(apiKey: "ds-test-key", baseUrl: "", model: "deepseek-chat"),
            activate: true
        )
        XCTAssertEqual(appState.config.effectiveLlmSettings.activeProviderId, "deepseek")

        // 验证 Media Agent /rename -> 审批执行 -> 一键回滚
        await appState.sendAgentMessage("/rename")
        let renameRun = try XCTUnwrap(appState.pendingAgentRuns.first { $0.operation == .fixNaming })
        await appState.approveAgentRun(runId: renameRun.id)
        let renamedTitle = appState.allMedia.first { $0.id == "demo-dirty" }?.title
        XCTAssertEqual(renamedTitle, "Interstellar")

        await appState.rollbackAgentRun(runId: renameRun.id)
        let rolledBackTitle = appState.allMedia.first { $0.id == "demo-dirty" }?.title
        XCTAssertEqual(rolledBackTitle, "Interstellar.2014.2160p.UHD.BluRay.x265-WiKi")
    }

    @MainActor
    func testNativePlaybackEnginesInitializeAndLinkVLCKitCleanly() async throws {
        let av = AVPlayerPlaybackEngine()
        XCTAssertFalse(av.state.isPlaying)
        await av.setRate(1.5)
        XCTAssertEqual(av.state.rate, 1.5)
        await av.stop()

        let vlc = VLCKitPlaybackEngine()
        XCTAssertFalse(vlc.state.isPlaying)
        await vlc.setRate(1.25)
        XCTAssertEqual(vlc.state.rate, 1.25)
        await vlc.stop()
    }

    #if os(macOS)
    @MainActor
    func testMacOSDesktopVisualAcceptanceCaptureScreenshots() async throws {
        let suite = "app.macos.visual.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let entitlement = ProEntitlementStore(userDefaults: defaults, defaultDebugUnlock: true)
        let appState = AppState(entitlementStore: entitlement, inMemory: true)
        await appState.bootstrap()
        await appState.loadDemoLibraryManually()
        await appState.sendAgentMessage("/audit")

        let outputDir = URL(fileURLWithPath: "/Users/xiaoyu/.gemini/antigravity/brain/ec88c50f-62cc-496e-bae6-b5b8e2e0ecb9")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let windowSize = NSSize(width: 1280, height: 820)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden

        let hostingView = NSHostingView(
            rootView: AppShellView()
                .environment(appState)
                .frame(width: windowSize.width, height: windowSize.height)
        )
        hostingView.frame = NSRect(origin: .zero, size: windowSize)
        window.contentView = hostingView
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        @MainActor
        func settleAndCapture(_ filename: String) async throws {
            let isDark = appState.resolvedColorScheme != .light
            window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            for _ in 0..<4 {
                await Task.yield()
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            hostingView.layoutSubtreeIfNeeded()
            let bounds = hostingView.bounds
            guard let rep = hostingView.bitmapImageRepForCachingDisplay(in: bounds) else {
                XCTFail("无法创建 macOS 窗口位图缓存: \(filename)")
                return
            }
            hostingView.cacheDisplay(in: bounds, to: rep)
            guard let pngData = rep.representation(using: .png, properties: [:]) else {
                XCTFail("无法编码 PNG: \(filename)")
                return
            }
            XCTAssertGreaterThan(pngData.count, 5_000, "截图文件过小，疑似空白渲染: \(filename)")
            try pngData.write(to: outputDir.appendingPathComponent(filename))
        }

        // 1. 暗夜桌面首页（原版 212pt 侧边栏 + 继续观看 + 收藏/电影/电视剧横滑海报架）
        await appState.setTheme(.dark)
        appState.selectMacSidebar(.home)
        try await settleAndCapture("native_macos_dark_home.png")

        // 2. 暗夜「电影」货架网格页
        appState.selectMacSidebar(.shelf(.movie))
        try await settleAndCapture("native_macos_dark_movies.png")

        // 3. 暗夜桌面作品详情页
        if let firstMovie = appState.allMedia.first {
            appState.selectMacSidebar(.home)
            appState.pushDestination(.mediaDetail(firstMovie.id))
            try await settleAndCapture("native_macos_dark_detail.png")
        }

        // 4. 暗夜桌面资源源中心
        appState.selectMacSidebar(.sources)
        try await settleAndCapture("native_macos_dark_sources.png")

        // 5. 暗夜桌面 Filmly Agent 工作台（含 /audit 体检输出）
        appState.selectMacSidebar(.agent)
        try await settleAndCapture("native_macos_dark_agent.png")

        // 6. 暗夜桌面系统设置
        appState.selectMacSidebar(.settings)
        try await settleAndCapture("native_macos_dark_config.png")

        // 7. 暗夜桌面 11 家多模型 AI 服务商设置
        appState.selectMacSidebar(.aiSettings)
        try await settleAndCapture("native_macos_dark_ai_settings.png")

        // 8. 暗夜桌面 AI Pro 买断权益页
        appState.selectMacSidebar(.paywall)
        try await settleAndCapture("native_macos_dark_paywall.png")

        // 9. 暖纸浅色桌面首页（验证浅色侧边栏与陶土红选中态）
        await appState.setTheme(.light)
        appState.selectMacSidebar(.home)
        try await settleAndCapture("native_macos_light_home.png")
    }

    @MainActor
    func testRealVlcKitPlaybackOverSmbProxyReportsDurationAndPlaysCleanly() async throws {
        // 生成真实 2 秒 640x360 H.264 MP4 测试片源并经由 512KB 本地流式代理喂给 VLCKit 真核解码
        let tempMp4 = FileManager.default.temporaryDirectory.appendingPathComponent("vlc_smoke_\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: tempMp4) }
        try await TempFileRangeSource.createRealH264SampleVideo(at: tempMp4, durationSeconds: 2.0)

        let rangeSource = TempFileRangeSource(url: tempMp4)
        let proxy = LocalHttpRangeProxyServer(source: rangeSource)
        try await proxy.start()

        let streamUrl = await proxy.urlFor(sourceId: tempMp4.path, displayName: "smoke.mp4")
        let resolvedUrl = try XCTUnwrap(streamUrl)
        let source = PlaybackSource(uri: resolvedUrl, sourceKind: .smb, prefersVlcEngine: true)

        let vlc = VLCKitPlaybackEngine()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        // AppKit 默认 isReleasedWhenClosed = true，Swift ARC 作用域结束叠加 close() 会触发 objc_release 双重释放崩溃
        window.isReleasedWhenClosed = false
        let videoHostView = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        videoHostView.wantsLayer = true
        window.contentView = videoHostView
        window.orderBack(nil)

        vlc.attachDrawable(videoHostView)
        try await vlc.open(source: source, startPositionMs: 0)
        await vlc.play()

        var gotDuration = false
        for _ in 0..<80 {
            if vlc.state.durationMs >= 1500 {
                gotDuration = true
                break
            }
            if vlc.state.errorMessage != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertNil(vlc.state.errorMessage, "VLCKit 真实解码不应报错: \(vlc.state.errorMessage ?? "")")
        XCTAssertTrue(gotDuration, "VLCKit 应在 8 秒内解析出真实 MP4 时长 (>=1500ms), 实际=\(vlc.state.durationMs)")
        await vlc.teardown()
        await proxy.stop()
        window.orderOut(nil)
        window.close()
    }
    #endif
}

#if os(macOS)
private actor TempFileRangeSource: RangeSource {
    private let url: URL

    init(url: URL) {
        self.url = url
    }

    func length(of sourceId: String) async throws -> Int64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.size] as? NSNumber)?.int64Value ?? 0
    }

    func read(sourceId: String, start: Int64, end: Int64) async throws -> Data {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        try fh.seek(toOffset: UInt64(max(0, start)))
        let len = max(0, Int(end - start + 1))
        return try fh.read(upToCount: len) ?? Data()
    }

    static func createRealH264SampleVideo(at url: URL, durationSeconds: Double) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320,
            AVVideoHeightKey: 180,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                kCVPixelBufferWidthKey as String: 320,
                kCVPixelBufferHeightKey as String: 180,
            ]
        )
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let fps: Int32 = 15
        let totalFrames = Int(durationSeconds * Double(fps))
        for frameIndex in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 320, 180, kCVPixelFormatType_32ARGB, nil, &pixelBuffer)
            if let pb = pixelBuffer {
                adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frameIndex), timescale: fps))
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }
}
#endif
