import Foundation
import XCTest
@testable import OpenFilmlyCore

final class LlmContentAccessTests: XCTestCase {
    private let domain = "filmly.consent.tests.\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: domain)!

    override func tearDown() {
        defaults.removePersistentDomain(forName: domain)
        super.tearDown()
    }

    private func access(_ id: String, url: String = "", key: String = "sample-key",
                        entitled: Bool = true) -> LlmContentAccess {
        let config = LlmProviderConfig(apiKey: key, baseUrl: url, model: "sample")
        let settings = LlmSettings(activeProviderId: id, providers: [id: config])
        return LlmContentAccess(settings: settings, entitled: entitled, defaults: defaults)
    }

    func testConsentIsBoundToTheSelectedServiceAndEndpoint() {
        defaults.set(true, forKey: "filmly.ai_third_party_consent.v1")
        let original = access("gemini", url: "https://media.example/api")
        XCTAssertTrue(original.needsConsent)
        XCTAssertTrue(original.recipient.contains("media.example"))
        XCTAssertNil(original.client)
        original.accept()
        XCTAssertFalse(original.needsConsent)
        XCTAssertEqual(access("gemini", url: "https://media.example/api", key: "rotated").client?.providerId, "gemini")
        XCTAssertNil(access("gemini", url: "https://other.example/api").client)
        XCTAssertNil(access("gemini", url: "https://media.example/proxy").client)
        XCTAssertNil(access("openai", url: "https://media.example/api").client)
        XCTAssertFalse(String(describing: defaults.persistentDomain(forName: domain)).contains("sample-key"))
    }

    func testLockedAndUnconfiguredCannotUseClientOrGrantConsent() {
        for unavailable in [access("gemini", entitled: false), access("gemini", key: "")] {
            XCTAssertFalse(unavailable.needsConsent)
            unavailable.accept()
            XCTAssertNil(unavailable.client)
        }
        XCTAssertNil(access("gemini").client)
        let cloud = access("gemini")
        cloud.accept()
        XCTAssertNotNil(cloud.client)
        XCTAssertNil(access("gemini", entitled: false).client)
        XCTAssertNil(access("llamacpp", entitled: false).client)
    }

    func testOnlyDeviceLocalDestinationsBypassConsent() {
        for local in [access("llamacpp"), access("llamacpp", url: "embedded://model"), access("ollama"),
                      access("ollama", url: "http://127.0.0.1:11434"), access("ollama", url: "http://[::1]:11434")] {
            XCTAssertFalse(local.needsConsent)
            XCTAssertNotNil(local.client)
        }
        for remote in [access("ollama", url: "https://localhost.example"),
                       access("llamacpp", url: "http://192.168.1.2:8080/v1"),
                       access("custom", url: "https://user:private@host.example/api?secret=test"),
                       access("gemini", url: "https://localhost"), access("ollama", url: "invalid")] {
            XCTAssertTrue(remote.needsConsent)
            XCTAssertNil(remote.client)
            XCTAssertFalse(remote.recipient.contains("private"))
            XCTAssertFalse(remote.recipient.contains("secret"))
        }
    }
}
