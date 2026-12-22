import Foundation
import XCTest
@testable import OpenFilmlyCore

final class TmdbEndpointConfigTests: XCTestCase {
    func testEmptyKeyUsesBuiltInOpenFilmlyProxyByDefault() {
        let endpoint = TmdbEndpointConfig.resolve(apiKey: "   ", apiBaseUrl: "")
        XCTAssertTrue(endpoint.usingProxy)
        XCTAssertEqual(endpoint.baseUri.absoluteString, TmdbEndpointConfig.defaultProxyBaseUrl)
        XCTAssertEqual(endpoint.apiKey, TmdbEndpointConfig.proxySentinelApiKey)
    }

    func testEmptyKeyWithCustomMirrorUsesCustomMirrorAsProxy() {
        let endpoint = TmdbEndpointConfig.resolve(apiKey: nil, apiBaseUrl: "https://mirror.example/tmdb/3/")
        XCTAssertTrue(endpoint.usingProxy)
        XCTAssertEqual(endpoint.baseUri.absoluteString, "https://mirror.example/tmdb/3")
        XCTAssertEqual(endpoint.apiKey, TmdbEndpointConfig.proxySentinelApiKey)
    }

    func testUserProvidedKeyUsesDirectTmdbOrCustomMirror() {
        let direct = TmdbEndpointConfig.resolve(apiKey: " user-key ", apiBaseUrl: "")
        XCTAssertFalse(direct.usingProxy)
        XCTAssertEqual(direct.baseUri.absoluteString, TmdbMetadataService.defaultApiBaseUrl)
        XCTAssertEqual(direct.apiKey, "user-key")

        let custom = TmdbEndpointConfig.resolve(apiKey: "user-key", apiBaseUrl: "https://custom.example/3/")
        XCTAssertFalse(custom.usingProxy)
        XCTAssertEqual(custom.baseUri.absoluteString, "https://custom.example/3")
        XCTAssertEqual(custom.apiKey, "user-key")
    }
}
