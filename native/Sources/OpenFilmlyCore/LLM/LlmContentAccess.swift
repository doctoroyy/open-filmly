import CryptoKit
import Foundation

/// Controls whether a configured model may receive library content or conversations.
/// A connection test uses a fixed probe and does not grant access to user content.
public struct LlmContentAccess {
    private let settings: LlmSettings
    private let available: Bool
    private let defaults: UserDefaults
    private static let key = "filmly.ai_third_party_consent.v2"

    public init(settings: LlmSettings, entitled: Bool, defaults: UserDefaults = .standard) {
        self.settings = settings
        self.available = entitled && settings.hasActiveProviderConfigured
        self.defaults = defaults
    }

    private var endpoint: String {
        settings.resolveCredential(settings.activeProviderId)?.baseUrl ?? ""
    }

    private var host: String {
        URLComponents(string: endpoint)?.host?.lowercased() ?? ""
    }

    private var onDevice: Bool {
        let id = settings.activeProviderId
        guard LlmProviderPresets.isLocalProvider(id) else { return false }
        if id == LlmProviderPresets.llamacpp.id && endpoint.hasPrefix("embedded://") { return true }
        return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
    }

    /// Do not persist URLs, which can include credentials or private network names.
    private var scope: Data {
        Data(SHA256.hash(data: Data("\(settings.activeProviderId)\n\(endpoint)".utf8)))
    }

    public var recipient: String {
        let name = LlmProviderPresets.byIdOrCustom(settings.activeProviderId).displayName
        return host.isEmpty ? name : "\(name) · \(host)"
    }

    public var needsConsent: Bool {
        available && !onDevice && defaults.data(forKey: Self.key) != scope
    }

    public func accept() {
        guard needsConsent else { return }
        defaults.set(scope, forKey: Self.key)
    }

    public var client: LlmClient? {
        guard available, !needsConsent else { return nil }
        return try? LlmClientFactory.buildActiveClient(settings: settings)
    }
}
