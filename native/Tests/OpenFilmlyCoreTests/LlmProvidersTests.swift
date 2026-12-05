import Foundation
import XCTest
@testable import OpenFilmlyCore

final class LlmProvidersTests: XCTestCase {
    func testAllElevenPresetsRouteToProperClientKindAndValidateKeys() throws {
        var providers: [String: LlmProviderConfig] = [:]
        for preset in LlmProviderPresets.all {
            providers[preset.id] = LlmProviderConfig(
                apiKey: preset.requiresApiKey ? "key-\(preset.id)" : "",
                baseUrl: preset.defaultBaseUrl.isEmpty ? "https://custom.llm.local/v1" : "",
                model: preset.defaultModel.isEmpty ? "custom-model" : ""
            )
        }
        let settings = LlmSettings(activeProviderId: "gemini", providers: providers)

        for preset in LlmProviderPresets.all {
            let client = try LlmClientFactory.buildClient(providerId: preset.id, settings: settings)
            XCTAssertEqual(client.providerId, preset.id)
            switch preset.kind {
            case .gemini:
                XCTAssertTrue(client is GeminiLlmClient)
            case .anthropic:
                XCTAssertTrue(client is AnthropicLlmClient)
            case .openaiCompatible:
                if preset.id == LlmProviderPresets.llamacpp.id {
                    XCTAssertTrue(client is EmbeddedLlamaLlmClient)
                } else {
                    XCTAssertTrue(client is OpenAICompatibleLlmClient)
                }
            }
        }

        // 未配置 API Key 应明确抛出 missingCredential
        let emptySettings = LlmSettings(activeProviderId: "openai", providers: [:])
        XCTAssertThrowsError(try LlmClientFactory.buildActiveClient(settings: emptySettings)) { err in
            guard case LlmClientError.missingCredential = err else {
                XCTFail("应抛出 missingCredential，实际：\(err)")
                return
            }
        }
    }

    func testOpenAICompleteStreamingToolCallsAndSecretRedaction() async throws {
        let nonStreamJson = """
        {
          "model": "gpt-4o-mini",
          "choices": [{
            "message": {
              "role": "assistant",
              "content": "将为您执行片库体检。",
              "tool_calls": [{
                "id": "call_1",
                "type": "function",
                "function": {"name": "audit_library", "arguments": "{}"}
              }]
            },
            "finish_reason": "tool_calls"
          }]
        }
        """
        let sseFrames: [Data] = [
            Data("data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\n".utf8),
            Data("data: {\"choices\":[{\"delta\":{\"content\":\"电影库\"},\"finish_reason\":\"stop\"}]}\n\n".utf8),
            Data("data: [DONE]\n\n".utf8),
        ]

        let transport = MockHTTPTransport(
            handler: { req in
                XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-secret-1234567890")
                return HTTPResponseData(statusCode: 200, body: Data(nonStreamJson.utf8))
            },
            streamHandler: { _ in (200, [:], sseFrames) }
        )

        let client = OpenAICompatibleLlmClient(apiKey: "sk-secret-1234567890", transport: transport)
        let response = try await client.complete(
            LlmRequest(messages: [LlmMessage(role: .user, text: "检查片库")])
        )
        XCTAssertEqual(response.text, "将为您执行片库体检。")
        XCTAssertEqual(response.toolCalls.first?.name, "audit_library")

        let stream = try await client.streamComplete(LlmRequest(messages: [LlmMessage(role: .user, text: "hi")]))
        var collected = ""
        for try await delta in stream {
            collected += delta.textDelta
        }
        XCTAssertEqual(collected, "你好电影库")

        let redacted = LlmSecretRedactor.sanitize("Failed Bearer sk-secret-1234567890 and AIzaSyDummySecretKey999", knownSecrets: ["sk-secret-1234567890"])
        XCTAssertFalse(redacted.contains("sk-secret-1234567890"))
        XCTAssertFalse(redacted.contains("AIzaSyDummySecretKey999"))
    }

    func testGeminiAndAnthropicProtocolsAndStreaming() async throws {
        // Gemini 协议校验
        let geminiJson = """
        {
          "candidates": [{
            "content": {
              "parts": [
                {"text": "已识别为《星际穿越》"},
                {"functionCall": {"name": "search_library", "args": {"query": "星际穿越"}}}
              ]
            },
            "finishReason": "STOP"
          }]
        }
        """
        let geminiTransport = MockHTTPTransport(
            handler: { req in
                XCTAssertTrue(req.url?.absoluteString.contains("generateContent?key=AIzaTestKey") == true)
                return HTTPResponseData(statusCode: 200, body: Data(geminiJson.utf8))
            },
            streamHandler: { _ in
                (200, [:], [Data("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"流式\"}]}}]}\n\n".utf8)])
            }
        )
        let gemini = GeminiLlmClient(apiKey: "AIzaTestKey", transport: geminiTransport)
        let gResp = try await gemini.complete(LlmRequest(messages: [LlmMessage(role: .user, text: "test")]))
        XCTAssertEqual(gResp.toolCalls.first?.name, "search_library")
        XCTAssertEqual(gResp.toolCalls.first?.decodedArguments()["query"] as? String, "星际穿越")

        var gStreamText = ""
        for try await d in try await gemini.streamComplete(LlmRequest(messages: [LlmMessage(role: .user, text: "hi")])) {
            gStreamText += d.textDelta
        }
        XCTAssertEqual(gStreamText, "流式")

        // Anthropic 协议校验
        let claudeJson = """
        {
          "model": "claude-3-5-sonnet-latest",
          "content": [
            {"type": "text", "text": "我将创建合集。"},
            {"type": "tool_use", "id": "toolu_1", "name": "build_smart_collection", "input": {"name": "高分", "query": "高分"}}
          ],
          "stop_reason": "tool_use"
        }
        """
        let claudeTransport = MockHTTPTransport(
            handler: { req in
                XCTAssertEqual(req.value(forHTTPHeaderField: "x-api-key"), "sk-ant-key")
                XCTAssertEqual(req.value(forHTTPHeaderField: "anthropic-version"), AnthropicLlmClient.apiVersion)
                return HTTPResponseData(statusCode: 200, body: Data(claudeJson.utf8))
            },
            streamHandler: { _ in
                (200, [:], [
                    Data("data: {\"type\":\"content_block_delta\",\"delta\":{\"text\":\"克劳德\"}}\n\n".utf8),
                    Data("data: {\"type\":\"message_stop\"}\n\n".utf8),
                ])
            }
        )
        let claude = AnthropicLlmClient(apiKey: "sk-ant-key", transport: claudeTransport)
        let cResp = try await claude.complete(LlmRequest(messages: [LlmMessage(role: .user, text: "合集")]))
        XCTAssertEqual(cResp.toolCalls.first?.name, "build_smart_collection")

        var cStreamText = ""
        for try await d in try await claude.streamComplete(LlmRequest(messages: [LlmMessage(role: .user, text: "hi")])) {
            cStreamText += d.textDelta
        }
        XCTAssertEqual(cStreamText, "克劳德")
    }
}
