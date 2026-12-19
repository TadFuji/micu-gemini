// SPDX-License-Identifier: MIT

import XCTest
@testable import MicuCore

private final class MockTransport: HTTPTransport, @unchecked Sendable {
    var capturedRequests: [URLRequest] = []
    var nextHandler: ((URLRequest) throws -> (Data, URLResponse))?

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        capturedRequests.append(request)
        if let nextHandler {
            return try nextHandler(request)
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!
        return (Data("{}".utf8), response)
    }
}

final class GeminiClientTests: XCTestCase {
    func testBuildTranscribeRequestStructureWithVocabularyAndLanguage() throws {
        let client = GeminiClient()
        let audioBytes = Data([0x52, 0x49, 0x46, 0x46])
        let request = try client.buildTranscribeRequest(
            audioData: audioBytes,
            mimeType: "audio/wav",
            languageCodes: ["ja-JP"],
            customVocabulary: ["micu", "山田"],
            apiKey: "test-key"
        )

        XCTAssertEqual(request.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/interactions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gemini-transcribe-1")
        XCTAssertEqual(json["store"] as? Bool, false)

        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        XCTAssertEqual(input.count, 1)
        XCTAssertEqual(input[0]["type"] as? String, "audio")
        XCTAssertEqual(input[0]["mime_type"] as? String, "audio/wav")
        XCTAssertEqual(input[0]["data"] as? String, audioBytes.base64EncodedString())

        let genConfig = try XCTUnwrap(json["generation_config"] as? [String: Any])
        let transConfig = try XCTUnwrap(genConfig["transcription_config"] as? [String: Any])
        XCTAssertEqual(transConfig["mode"] as? String, "smart")
        XCTAssertEqual(transConfig["language_codes"] as? [String], ["ja-JP"])
        XCTAssertEqual(transConfig["custom_vocabulary"] as? [String], ["micu", "山田"])
    }

    func testBuildTranscribeRequestOmitsEmptyLanguageAndVocabAndCapsAt1000() throws {
        let client = GeminiClient()
        let emptyReq = try client.buildTranscribeRequest(
            audioData: Data([0x01]),
            mimeType: "audio/wav",
            languageCodes: [],
            customVocabulary: [],
            apiKey: "test-key"
        )
        let emptyJson = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(emptyReq.httpBody)) as? [String: Any])
        let emptyGen = try XCTUnwrap(emptyJson["generation_config"] as? [String: Any])
        let emptyTrans = try XCTUnwrap(emptyGen["transcription_config"] as? [String: Any])
        XCTAssertNil(emptyTrans["language_codes"])
        XCTAssertNil(emptyTrans["custom_vocabulary"])

        let overVocab = (1...1200).map { "Word\($0)" }
        let cappedReq = try client.buildTranscribeRequest(
            audioData: Data([0x01]),
            mimeType: "audio/wav",
            languageCodes: ["ja-JP"],
            customVocabulary: overVocab,
            apiKey: "test-key"
        )
        let cappedJson = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(cappedReq.httpBody)) as? [String: Any])
        let cappedGen = try XCTUnwrap(cappedJson["generation_config"] as? [String: Any])
        let cappedTrans = try XCTUnwrap(cappedGen["transcription_config"] as? [String: Any])
        let vocab = try XCTUnwrap(cappedTrans["custom_vocabulary"] as? [String])
        XCTAssertEqual(vocab.count, 1000)
        XCTAssertEqual(vocab.last, "Word1000")
    }

    func testExtractInteractionTextSupportsOutputTextStepsAndOutputs() throws {
        let directData = Data(#"{"output_text": "こんにちは、山田さん。"}"#.utf8)
        XCTAssertEqual(try GeminiClient.extractInteractionText(from: directData), "こんにちは、山田さん。")

        let stepsData = Data(#"""
        {
          "steps": [
            {"type": "thought", "content": [{"type": "thought", "text": "thinking..."}]},
            {"type": "model_output", "content": [{"type": "text", "text": "明日の会議は14時からです。"}]}
          ]
        }
        """#.utf8)
        XCTAssertEqual(try GeminiClient.extractInteractionText(from: stepsData), "明日の会議は14時からです。")

        let outputsData = Data(#"""
        {
          "outputs": [
            {"type": "thought", "text": "internal"},
            {"type": "text", "text": "テスト出力です。"}
          ]
        }
        """#.utf8)
        XCTAssertEqual(try GeminiClient.extractInteractionText(from: outputsData), "テスト出力です。")
    }

    func testExtractInteractionTextThrowsOnErrorJSON() {
        let errorData = Data(#"{"error": {"message": "Invalid audio payload"}}"#.utf8)
        XCTAssertThrowsError(try GeminiClient.extractInteractionText(from: errorData)) { error in
            XCTAssertEqual(error as? GeminiClientError, .badRequest(""))
        }
    }

    func testPolishRequestIncludesDictionaryEntriesAndParsesCandidate() async throws {
        let transport = MockTransport()
        transport.nextHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let payload = #"{"candidates":[{"content":{"parts":[{"text":"山田さん、明日の会議よろしくお願いします。"}]}}]}"#
            return (Data(payload.utf8), response)
        }

        let client = GeminiClient(transport: transport)
        let entries = [
            DictionaryEntry(term: "山田", alias: "やまだ"),
            DictionaryEntry(term: "micu", alias: nil)
        ]

        let polished = try await client.polish(
            text: "えーと、やまださん、明日の会議よろしくお願いします",
            entries: entries,
            model: "gemini-3.5-flash-lite",
            apiKey: "test-key"
        )

        XCTAssertEqual(polished, "山田さん、明日の会議よろしくお願いします。")
        let req = try XCTUnwrap(transport.capturedRequests.first)
        XCTAssertEqual(req.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent")

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
        let sys = try XCTUnwrap(json["systemInstruction"] as? [String: Any])
        let parts = try XCTUnwrap(sys["parts"] as? [[String: Any]])
        let promptText = try XCTUnwrap(parts.first?["text"] as? String)
        XCTAssertTrue(promptText.contains("やまだ"))
        XCTAssertTrue(promptText.contains("山田"))
        XCTAssertTrue(promptText.contains("micu"))
    }

    func testVerifyAPIKeyUsesModelsGetEndpoint() async throws {
        let transport = MockTransport()
        let client = GeminiClient(transport: transport)

        try await client.verifyAPIKey("my-secret-key")
        let req = try XCTUnwrap(transport.capturedRequests.first)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models/gemini-transcribe-1")
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-goog-api-key"), "my-secret-key")
    }

    func testExtractInteractionUsageFromSnakeCaseAndFallback() {
        let fullData = Data(#"""
        {
          "output_text": "テスト",
          "usage": {
            "total_input_tokens": 125,
            "total_output_tokens": 42,
            "total_thought_tokens": 15,
            "total_tokens": 182
          }
        }
        """#.utf8)
        XCTAssertEqual(
            GeminiClient.extractInteractionUsage(from: fullData),
            TokenUsage(inputTokens: 125, outputTokens: 42, thoughtTokens: 15, totalTokens: 182)
        )

        let shortKeyData = Data(#"""
        {
          "usage": {
            "input_tokens": 80,
            "output_tokens": 20
          }
        }
        """#.utf8)
        XCTAssertEqual(
            GeminiClient.extractInteractionUsage(from: shortKeyData),
            TokenUsage(inputTokens: 80, outputTokens: 20, thoughtTokens: 0, totalTokens: 100)
        )
    }

    func testExtractGenerateContentUsageAndPolishWithUsage() async throws {
        let metadataData = Data(#"""
        {
          "candidates": [{"content": {"parts": [{"text": "整形済み"}]}}],
          "usageMetadata": {
            "promptTokenCount": 310,
            "candidatesTokenCount": 45,
            "thoughtsTokenCount": 12,
            "totalTokenCount": 367
          }
        }
        """#.utf8)
        XCTAssertEqual(
            GeminiClient.extractGenerateContentUsage(from: metadataData),
            TokenUsage(inputTokens: 310, outputTokens: 45, thoughtTokens: 12, totalTokens: 367)
        )

        let transport = MockTransport()
        transport.nextHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (metadataData, response)
        }
        let client = GeminiClient(transport: transport)
        let result = try await client.polishWithUsage(
            text: "元のテキスト",
            entries: [],
            model: "gemini-3.5-flash-lite",
            apiKey: "test-key"
        )
        XCTAssertEqual(result.text, "整形済み")
        XCTAssertEqual(result.usage.totalTokens, 367)
    }

    func testBuildTranscribeRequestUsesWithoutEscapingSlashes() throws {
        let client = GeminiClient()
        // 0xFF, 0xFF, 0xFF -> Base64 "////"
        let request = try client.buildTranscribeRequest(
            audioData: Data([0xFF, 0xFF, 0xFF]),
            mimeType: "audio/m4a",
            languageCodes: ["ja-JP"],
            customVocabulary: [],
            apiKey: "test-key"
        )
        let bodyString = String(data: try XCTUnwrap(request.httpBody), encoding: .utf8) ?? ""
        XCTAssertTrue(bodyString.contains("\"////\""))
        XCTAssertFalse(bodyString.contains("\\/"))
        XCTAssertTrue(request.assumesHTTP3Capable)
    }

    func testBuildPolishRequestOmitsTemperatureAndSetsModelAwareThinkingLevel() throws {
        let client = GeminiClient()

        let liteReq = try client.buildPolishRequest(
            text: "テスト",
            entries: [],
            model: "gemini-3.5-flash-lite",
            apiKey: "test-key"
        )
        let liteJson = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(liteReq.httpBody)) as? [String: Any])
        let liteGen = try XCTUnwrap(liteJson["generationConfig"] as? [String: Any])
        XCTAssertNil(liteGen["temperature"])
        let liteThinking = try XCTUnwrap(liteGen["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(liteThinking["thinkingLevel"] as? String, "minimal")

        let v4Req = try client.buildPolishRequest(
            text: "テスト",
            entries: [],
            model: "gemini-4-hydrogen",
            apiKey: "test-key"
        )
        let v4Json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(v4Req.httpBody)) as? [String: Any])
        let v4Gen = try XCTUnwrap(v4Json["generationConfig"] as? [String: Any])
        let v4Thinking = try XCTUnwrap(v4Gen["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(v4Thinking["thinkingLevel"] as? String, "low")

        let v25Req = try client.buildPolishRequest(
            text: "テスト",
            entries: [],
            model: "gemini-2.5-flash-lite",
            apiKey: "test-key"
        )
        let v25Json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(v25Req.httpBody)) as? [String: Any])
        XCTAssertNil(v25Json["generationConfig"])
    }

    func testBuildPolishRequestEnglishModePromptAndThinkingLevel() throws {
        let client = GeminiClient()
        let entries = [
            DictionaryEntry(term: "Yamada", alias: "やまだ"),
            DictionaryEntry(term: "micu", alias: nil)
        ]

        let req = try client.buildPolishRequest(
            text: "えーと、やまださんに明日の会議について連絡したいです",
            entries: entries,
            model: "gemini-3.5-flash-lite",
            apiKey: "test-key",
            mode: .english
        )

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
        let sys = try XCTUnwrap(json["systemInstruction"] as? [String: Any])
        let parts = try XCTUnwrap(sys["parts"] as? [[String: Any]])
        let promptText = try XCTUnwrap(parts.first?["text"] as? String)
        XCTAssertTrue(promptText.contains("English"))
        XCTAssertTrue(promptText.contains("NEVER answer"))
        XCTAssertTrue(promptText.contains("やまだ"))
        XCTAssertTrue(promptText.contains("Yamada"))
        XCTAssertTrue(promptText.contains("micu"))

        let gen = try XCTUnwrap(json["generationConfig"] as? [String: Any])
        let thinking = try XCTUnwrap(gen["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinking["thinkingLevel"] as? String, "minimal")
    }

    func testPolishWithUsageEnglishModeReturnsEnglishAndThrowsOnEmptyCandidate() async throws {
        let successData = Data(#"""
        {
          "candidates": [{"content": {"parts": [{"text": "I would like to contact Yamada about tomorrow's meeting."}]}}],
          "usageMetadata": {
            "promptTokenCount": 120,
            "candidatesTokenCount": 14,
            "totalTokenCount": 134
          }
        }
        """#.utf8)

        let transport = MockTransport()
        transport.nextHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (successData, response)
        }

        let client = GeminiClient(transport: transport)
        let result = try await client.polishWithUsage(
            text: "えーと、明日の会議の件で山田さんに連絡したいです",
            entries: [],
            model: "gemini-3.5-flash-lite",
            apiKey: "test-key",
            mode: .english
        )
        XCTAssertEqual(result.text, "I would like to contact Yamada about tomorrow's meeting.")
        XCTAssertEqual(result.usage.totalTokens, 134)

        let emptyTransport = MockTransport()
        emptyTransport.nextHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"candidates":[{"content":{"parts":[{"text":"   "}]}}]}"#.utf8), response)
        }
        let emptyClient = GeminiClient(transport: emptyTransport)
        do {
            _ = try await emptyClient.polishWithUsage(
                text: "日本語テスト",
                entries: [],
                model: "gemini-3.5-flash-lite",
                apiKey: "test-key",
                mode: .english
            )
            XCTFail("Expected invalidResponse error when English output is empty")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testHTTPErrorStatusMappingsAndTransportFailures() async {
        struct StubTransportError: LocalizedError {
            var errorDescription: String? { "connection timed out" }
        }

        let cases: [(Int, String?, GeminiClientError)] = [
            (401, nil, .unauthorized),
            (403, #"{"error":{"message":"permission denied"}}"#, .forbidden("")),
            (404, nil, .modelNotFound(GeminiClient.transcribeModel)),
            (429, nil, .rateLimited),
            (500, nil, .serverError(500)),
            (400, #"{"error":{"message":"bad payload"}}"#, .badRequest(""))
        ]

        for (statusCode, body, expectedError) in cases {
            let transport = MockTransport()
            transport.nextHandler = { request in
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: statusCode,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (Data((body ?? "{}").utf8), response)
            }
            let client = GeminiClient(transport: transport)
            do {
                try await client.verifyAPIKey("test-key")
                XCTFail("Expected error \(expectedError) for HTTP \(statusCode)")
            } catch let error as GeminiClientError {
                XCTAssertEqual(error, expectedError)
                XCTAssertFalse((error.errorDescription ?? "").isEmpty)
            } catch {
                XCTFail("Unexpected error type for HTTP \(statusCode): \(error)")
            }
        }

        let networkTransport = MockTransport()
        networkTransport.nextHandler = { _ in
            throw StubTransportError()
        }
        let networkClient = GeminiClient(transport: networkTransport)
        do {
            _ = try await networkClient.transcribeWithUsage(
                audioData: Data([0x01]),
                languageCodes: ["ja-JP"],
                customVocabulary: [],
                apiKey: "test-key"
            )
            XCTFail("Expected networkError")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .networkError("接続できませんでした"))
            XCTAssertFalse((error.errorDescription ?? "").isEmpty)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let nonHTTPTransport = MockTransport()
        nonHTTPTransport.nextHandler = { request in
            let response = URLResponse(
                url: request.url!,
                mimeType: nil,
                expectedContentLength: 0,
                textEncodingName: nil
            )
            return (Data(), response)
        }
        let nonHTTPClient = GeminiClient(transport: nonHTTPTransport)
        do {
            try await nonHTTPClient.verifyAPIKey("test-key")
            XCTFail("Expected invalidResponse for non-HTTPURLResponse")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .invalidResponse)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testEmptyAndWhitespaceAPIKeyThrowsMissingAPIKeyWithoutNetworkCall() async {
        let transport = MockTransport()
        let client = GeminiClient(transport: transport)

        for key in ["", "   \n\t  "] {
            do {
                _ = try await client.transcribeWithUsage(
                    audioData: Data([0x01]),
                    languageCodes: [],
                    customVocabulary: [],
                    apiKey: key
                )
                XCTFail("Expected missingAPIKey for transcribeWithUsage")
            } catch let error as GeminiClientError {
                XCTAssertEqual(error, .missingAPIKey)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }

            do {
                _ = try await client.polishWithUsage(
                    text: "sample input",
                    entries: [],
                    model: "gemini-3.5-flash-lite",
                    apiKey: key
                )
                XCTFail("Expected missingAPIKey for polishWithUsage")
            } catch let error as GeminiClientError {
                XCTAssertEqual(error, .missingAPIKey)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }

            do {
                try await client.verifyAPIKey(key)
                XCTFail("Expected missingAPIKey for verifyAPIKey")
            } catch let error as GeminiClientError {
                XCTAssertEqual(error, .missingAPIKey)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }

        XCTAssertTrue(transport.capturedRequests.isEmpty)
    }

    func testExtractGenerateContentTextFiltersThoughtTrueParts() throws {
        let payload = Data(#"""
        {
          "candidates": [
            {
              "content": {
                "parts": [
                  {"thought": true, "text": "internal chain of thought"},
                  {"thought": false, "text": "Visible "},
                  {"text": "output."},
                  {"thought": true, "text": " trailing thought"}
                ]
              }
            }
          ]
        }
        """#.utf8)

        XCTAssertEqual(try GeminiClient.extractGenerateContentText(from: payload), "Visible output.")

        let thoughtOnlyPayload = Data(#"""
        {
          "candidates": [
            {
              "content": {
                "parts": [
                  {"thought": true, "text": "only hidden thinking"}
                ]
              }
            }
          ]
        }
        """#.utf8)
        XCTAssertEqual(try GeminiClient.extractGenerateContentText(from: thoughtOnlyPayload), "")
    }

    func testPolishWithUsageEmptyInputShortcutSkipsTransport() async throws {
        let transport = MockTransport()
        let client = GeminiClient(transport: transport)

        for emptyInput in ["", "   \n\t  "] {
            let result = try await client.polishWithUsage(
                text: emptyInput,
                entries: [DictionaryEntry(term: "AppTerm", alias: "appterm")],
                model: "gemini-3.5-flash-lite",
                apiKey: "test-key"
            )
            XCTAssertEqual(result, PolishResult(text: "", usage: .zero))
        }

        XCTAssertTrue(transport.capturedRequests.isEmpty)
    }

    func testBuildPolishSystemPromptPrioritizesAliasesAndCapsAt300Entries() {
        let plainEntries = (1...260).map { DictionaryEntry(term: "PlainTerm\($0)", alias: nil) }
        let aliasEntries = (1...80).map { DictionaryEntry(term: "AliasTarget\($0)", alias: "aliasSource\($0)") }
        let combined = plainEntries + aliasEntries

        let normalPrompt = GeminiClient.buildPolishSystemPrompt(entries: combined, mode: .normal)
        XCTAssertTrue(normalPrompt.contains("AliasTarget1"))
        XCTAssertTrue(normalPrompt.contains("AliasTarget80"))
        XCTAssertTrue(normalPrompt.contains("PlainTerm1"))
        XCTAssertTrue(normalPrompt.contains("PlainTerm220"))
        XCTAssertFalse(normalPrompt.contains("PlainTerm221"))
        XCTAssertFalse(normalPrompt.contains("PlainTerm260"))

        let englishPrompt = GeminiClient.buildPolishSystemPrompt(entries: combined, mode: .english)
        XCTAssertTrue(englishPrompt.contains("AliasTarget1"))
        XCTAssertTrue(englishPrompt.contains("AliasTarget80"))
        XCTAssertTrue(englishPrompt.contains("PlainTerm220"))
        XCTAssertFalse(englishPrompt.contains("PlainTerm221"))
    }
}
