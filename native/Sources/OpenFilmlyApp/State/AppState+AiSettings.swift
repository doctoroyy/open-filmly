import Foundation
import OpenFilmlyCore

/// AI 服务设置页的持久化操作（对应 Flutter `_saveAndActivate` / `_clearProvider`）。
public enum AiSettingsPersistenceError: LocalizedError {
    case storageNotReady

    public var errorDescription: String? {
        switch self {
        case .storageNotReady: return "配置存储尚未就绪，请稍后重试"
        }
    }
}

@MainActor
public extension AppState {
    /// 保存指定服务商凭证并设为当前激活服务商；Gemini 同步写回旧版 `geminiApiKey` 字段。
    func saveLlmCredentialAndActivate(providerId: String, credential: LlmProviderConfig) async throws {
        guard let configRepo else { throw AiSettingsPersistenceError.storageNotReady }
        let updated = try await configRepo.updateAppConfig { cfg in
            var llm = cfg.effectiveLlmSettings
            llm.providers[providerId] = credential
            llm.activeProviderId = providerId
            cfg.llm = llm
            if providerId == LlmProviderPresets.gemini.id {
                cfg.geminiApiKey = credential.apiKey
            }
        }
        config = updated
    }

    /// 清除指定服务商的已保存凭证；若它是当前激活项，则回退到下一个已配置的服务商（都没有时回退 Gemini）。
    func clearLlmProviderCredential(providerId: String) async throws {
        guard let configRepo else { throw AiSettingsPersistenceError.storageNotReady }
        let updated = try await configRepo.updateAppConfig { cfg in
            let current = cfg.effectiveLlmSettings
            var nextProviders = current.providers
            nextProviders.removeValue(forKey: providerId)

            var nextActive = current.activeProviderId
            if nextActive == providerId {
                let remaining = LlmSettings(activeProviderId: nextActive, providers: nextProviders)
                nextActive = remaining.configuredProviderIds.first ?? LlmProviderPresets.gemini.id
            }

            cfg.llm = LlmSettings(activeProviderId: nextActive, providers: nextProviders)
            if providerId == LlmProviderPresets.gemini.id {
                cfg.geminiApiKey = ""
            }
        }
        config = updated
    }
}
