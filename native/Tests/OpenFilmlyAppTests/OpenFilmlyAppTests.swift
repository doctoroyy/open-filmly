import Foundation
import OpenFilmlyCore
import SwiftUI
import XCTest
@testable import OpenFilmlyApp

final class OpenFilmlyAppTests: XCTestCase {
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
}
