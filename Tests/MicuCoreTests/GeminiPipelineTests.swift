import XCTest
@testable import MicuCore

private actor PipelineTransport: HTTPTransport {
    var requests: [URLRequest] = []
    let transcript: String
    let polished: String
    let status: Int
    init(_ transcript: String, _ polished: String = "", status: Int = 200) {
        self.transcript = transcript; self.polished = polished; self.status = status
    }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let first = requests.count == 1
        let object: [String: Any] = request.url?.path == "/v1beta/interactions"
            ? ["output_text": first ? transcript : polished, "usage": ["total_input_tokens": 12, "total_output_tokens": 3]]
            : ["candidates": [["content": ["parts": [["text": polished]]]]], "usageMetadata": ["promptTokenCount": 8]]
        let data = try JSONSerialization.data(withJSONObject: object)
        return (data, HTTPURLResponse(url: request.url!, statusCode: first ? 200 : status, httpVersion: nil, headerFields: nil)!)
    }
    func bodies() -> [String] { requests.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) } }
}

final class GeminiPipelineTests: XCTestCase {
    private func audio() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        try Data("RIFF-test".utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func testNoHintsOrLocallyCorrectedTextAreSentAndLearningApplied() async throws {
        let transport = PipelineTransport("Githubを使います", "Githubを使います。")
        let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
        let outcome = try await pipeline.execute(audioFileURL: audio(), mode: .normal, settings: AppSettings(), entries: [DictionaryEntry(term: "秘密用語")], learnedEntries: [DictionaryEntry(term: "GitHub", alias: "Github")])
        XCTAssertEqual(outcome.finalText, "GitHubを使います。")
        let bodies = await transport.bodies()
        XCTAssertEqual(bodies.count, 2)
        XCTAssertFalse(bodies.joined().contains("秘密用語"))
        XCTAssertFalse(bodies.joined().contains("GitHub"))
        XCTAssertTrue(bodies[1].contains("Github"))
        XCTAssertEqual(pipeline.usageRecord?.transcribeUsage.inputTokens, 12)
        XCTAssertEqual(pipeline.usageRecord?.polishUsage?.inputTokens, 8)
    }
    func testLegacyDictionaryConsentDoesNotSendSharedHintsUntilReenabled() async throws {
        let name = "micu-gemini-consent-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data(#"{"sendDictionaryHints":true}"#.utf8), forKey: "dev.micu.gemini.app.settings")
        let entries = [DictionaryEntry(term: "ManualSecret", alias: "ManualAlias")]
        let learned = [DictionaryEntry(term: "LearnedSecret", alias: "LearnedAlias")]
        let terms = ["ManualSecret", "ManualAlias", "LearnedSecret", "LearnedAlias"]

        for consent in [false, true, false] {
            let settings = AppSettings.load(from: defaults)
            XCTAssertEqual(settings.sendDictionaryHints, consent)
            let transport = PipelineTransport("資料を確認します", "資料を確認します。")
            _ = try await GeminiPipeline(apiKey: "test", transport: transport).execute(
                audioFileURL: audio(), mode: .normal, settings: settings,
                entries: entries, learnedEntries: learned)
            let requests = await transport.requests
            XCTAssertEqual(requests.map { $0.url?.path },
                           ["/v1beta/interactions", "/v1beta/models/gemini-3.5-flash-lite:generateContent"])
            let bodies = await transport.bodies()
            XCTAssertEqual(bodies.count, 2)
            for (index, body) in bodies.enumerated() {
                for term in terms {
                    let isTranscriptionAlias = index == 0 && term.hasSuffix("Alias")
                    XCTAssertEqual(body.contains(term), consent && !isTranscriptionAlias, term)
                }
            }
            var updated = settings
            updated.sendDictionaryHints = !consent
            updated.save(to: defaults)
        }
    }

    func testFastModeMakesOneCallAndAppliesLocalLayout() async throws {
        let transport = PipelineTransport("挨拶です。改行、明日は休みです。")
        let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
        var settings = AppSettings(); settings.fastJapaneseInput = true
        let outcome = try await pipeline.execute(audioFileURL: audio(), mode: .normal, settings: settings, entries: [])
        XCTAssertTrue(outcome.finalText.contains("\n"))
        let bodies = await transport.bodies(); XCTAssertEqual(bodies.count, 1)
    }

    func testSkipOnlyFinishedRepliesWithHintsOff() async throws {
        for (input, hints, count) in [("ありがとうございます。", false, 1), ("ありがとうございます。", true, 2),
                                      ("資料を天賦します。", false, 2), ("大丈夫ですか？", false, 2)] {
            let transport = PipelineTransport(input, input)
            var settings = AppSettings()
            settings.sendDictionaryHints = hints
            let outcome = try await GeminiPipeline(apiKey: "test", transport: transport)
                .execute(audioFileURL: audio(), mode: .normal, settings: settings, entries: [])
            let requests = await transport.requests
            XCTAssertEqual(requests.count, count)
            XCTAssertEqual(outcome.wasPolished, count == 2)
        }
    }

    func testHesitantStartsAndProtectedRepetitions() async throws {
        for (input, expected) in [
            ("お疲れ様です。えっと、明日明日の会議です。", "お疲れ様です。明日の会議です。"),
            ("えーと、来週来週の予定です。", "来週の予定です。"),
            ("すごくすごく大切です。明日明後日は休みです。", "すごくすごく大切です。明日明後日は休みです。"),
            ("「はい。えっと、明日明日の会議です。」", "「はい。えっと、明日明日の会議です。」"),
            ("今月今月の表紙です。", "今月今月の表紙です。")
        ] {
            let result = try await JapaneseFormatting.format(input, protectedTerms: ["今月今月"], using: nil)
            XCTAssertEqual(result, expected)
        }
    }
    func testPolishFailureIsExplicitAndKeepsUsage() async throws {
        let transport = PipelineTransport("こんにちは", status: 429)
        let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
        do {
            _ = try await pipeline.execute(audioFileURL: audio(), mode: .normal, settings: AppSettings(), entries: [])
            XCTFail("expected failure")
        } catch { XCTAssertEqual(error as? GeminiClientError, .rateLimited) }
        XCTAssertEqual(pipeline.usageRecord?.transcribeUsage.inputTokens, 12)
    }

    func testLongDictationChecksEveryPartBeforeReturningAndKeepsUsage() async throws {
        let file = try audio()
        var wav = Data("RIFF".utf8)
        func appendWord(_ number: UInt32) {
            wav.append(contentsOf: withUnsafeBytes(of: number.littleEndian) { Array($0) })
        }
        let size: UInt32 = 121 * 32000
        appendWord(36 + size)
        wav.append(Data("WAVEfmt ".utf8))
        [16, 0x10001, 16000, 32000, 0x100002].forEach(appendWord)
        wav.append(Data("data".utf8))
        appendWord(size)
        wav.append(Data(repeating: 1, count: 60 * 32000))
        wav.append(Data(repeating: 0, count: 32000))
        wav.append(Data(repeating: 2, count: 60 * 32000))
        try wav.write(to: file)
        for fail in [false, true] {
            let transport = PipelineTransport("僕が送ります。", "弟は送りません。", status: fail ? 429 : 200)
            let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
            do {
                let result = try await pipeline.execute(audioFileURL: file, mode: .normal,
                    settings: AppSettings(fastJapaneseInput: true), entries: [])
                XCTAssertFalse(fail)
                XCTAssertEqual(result.finalText, "僕が送ります。\n\n弟は送りません。")
                XCTAssertEqual(result.rawText, result.finalText)
            } catch {
                XCTAssertTrue(fail)
                XCTAssertEqual(error as? GeminiClientError, .rateLimited)
            }
            let requests = await transport.requests
            XCTAssertEqual(requests.map { $0.url!.path }, ["/v1beta/interactions", "/v1beta/interactions"])
            XCTAssertEqual(pipeline.usageRecord?.transcribeUsage.inputTokens, fail ? 12 : 24)
            XCTAssertEqual(try Data(contentsOf: file), wav)
        }
        let empty = PipelineTransport("前の文です。", "  ")
        let pipeline = GeminiPipeline(apiKey: "test", transport: empty)
        do {
            _ = try await pipeline.execute(audioFileURL: file, mode: .normal, settings: AppSettings(), entries: [])
            XCTFail("An incomplete answer must not reach the input field")
        } catch {
            XCTAssertEqual(error as? LocalDictationError, .incompleteTranscript)
            XCTAssertEqual(pipeline.usageRecord?.transcribeUsage.inputTokens, 24)
        }
    }
    func testInventedNumbersAreRejected() async throws {
        let transport = PipelineTransport("費用は3万円です", "費用は4万円です。")
        let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
        let outcome = try await pipeline.execute(audioFileURL: audio(), mode: .normal, settings: AppSettings(), entries: [])
        XCTAssertTrue(outcome.finalText.contains("3万円"))
        XCTAssertFalse(outcome.finalText.contains("4万円"))
    }
    func testLatestQuantityCorrectionIsKept() async throws {
        let transport = PipelineTransport("リンゴ 5個、バナナジュッフサやっぱりリンゴは10個", "リンゴ10個、バナナ10房")
        let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
        let outcome = try await pipeline.execute(audioFileURL: audio(), mode: .normal, settings: AppSettings(), entries: [])
        XCTAssertEqual(outcome.finalText, "リンゴ10個、バナナ10房")
    }

    func testPublishedFruitExamplesWithOfflineGemini() async throws {
        let samples: [(String, String, [String])] = [
            ("りんごを5個、バナナを2房。やっぱり、りんごは10個",
             "りんごを10個、バナナを2房。", ["りんごを10個、バナナを2房。", "りんごを10個、バナナを2房"]),
            ("リンゴを5個、バナナを2房。やっぱりリンゴは10個。",
             "リンゴを10個、バナナを2房。", ["リンゴを10個、バナナを2房。"]),
            ("リンゴを5個、バナナを2房。あっ、やっぱりリンゴは10個にしてください。",
             "リンゴを10個、バナナを2房でお願いします。",
             ["リンゴを10個、バナナを2房でお願いします。", "リンゴを10個、バナナを2房にしてください。"]),
            ("リンゴを5個、バナナを2房。あっ、やっぱりリンゴは10個にしてください",
             "リンゴを10個、バナナを2房でお願いします。",
             ["リンゴを10個、バナナを2房でお願いします", "リンゴを10個、バナナを2房にしてください",
              "リンゴを10個、バナナを2房でお願いします。", "リンゴを10個、バナナを2房にしてください。"])
        ]
        let file = try audio()
        for (input, polished, accepted) in samples {
            // Gemini can either supply the corrected wording or simply echo the transcript.
            for response in [polished, input] {
                let transport = PipelineTransport(input, response)
                let pipeline = GeminiPipeline(apiKey: "local-test", transport: transport)
                let outcome = try await pipeline.execute(audioFileURL: file, mode: .normal, settings: AppSettings(), entries: [])
                XCTAssertEqual(outcome.rawText, input)
                if input.hasSuffix("10個"), response == polished {
                    XCTAssertEqual(outcome.finalText, polished)
                } else {
                    XCTAssertTrue(accepted.contains(outcome.finalText), "Input: \(input), response: \(response), result: \(outcome.finalText)")
                }
            }
        }
    }

    func testQuantityRepairPreservesOtherNumbersAndProtectedTerms() async throws {
        let input = "りんごを5個、バナナを2房。やっぱりりんごは10個。"
        let corrected = "りんごを10個、バナナを2房。"
        let file = try audio()
        for response in ["りんごを10個、バナナを3房。", "りんごを5個、バナナを2房。", "りんごを10個。"] {
            let transport = PipelineTransport(input, response)
            let outcome = try await GeminiPipeline(apiKey: "local-test", transport: transport).execute(
                audioFileURL: file, mode: .normal, settings: AppSettings(), entries: [])
            XCTAssertEqual(outcome.finalText, corrected, "Response: \(response)")
        }

        for term in ["りんご", "5個", "バナナ"] {
            let transport = PipelineTransport(input, corrected)
            let outcome = try await GeminiPipeline(apiKey: "local-test", transport: transport).execute(
                audioFileURL: file, mode: .normal, settings: AppSettings(), entries: [DictionaryEntry(term: term)])
            XCTAssertEqual(outcome.finalText, input, term)
        }

        let transport = PipelineTransport(input, corrected)
        let disabled = try await GeminiPipeline(apiKey: "local-test", transport: transport).execute(
            audioFileURL: file, mode: .normal, settings: AppSettings(enableJapaneseCorrections: false), entries: [])
        XCTAssertEqual(disabled.finalText, input)
    }

    func testGeminiCannotRemoveAmbiguousQuantityAcrossSentences() async throws {
        let cases = [
            ("リンゴを5個、バナナを2房。明日はリンゴを10個。", "リンゴを10個、バナナを2房。"),
            ("「リンゴを5個、バナナを2房。やっぱりリンゴは10個。」", "「リンゴを10個、バナナを2房。」"),
            ("リンゴを5個、バナナを2房。やっぱりリンゴは10箱。", "リンゴを10箱、バナナを2房。"),
            ("リンゴを5個、バナナを2房。やっぱりリンゴは10個追加。", "リンゴを10個、バナナを2房。"),
            ("リンゴを5個、リンゴを3個。やっぱりリンゴは10個。", "リンゴを10個。")
        ]
        let file = try audio()
        for (input, response) in cases {
            let transport = PipelineTransport(input, response)
            let outcome = try await GeminiPipeline(apiKey: "local-test", transport: transport).execute(
                audioFileURL: file, mode: .normal, settings: AppSettings(), entries: [])
            XCTAssertEqual(outcome.finalText, input)
        }
    }
    func testHintsOptInAndEnglishMode() async throws {
        let transport = PipelineTransport("こんにちは", "Hello.")
        let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
        var settings = AppSettings(); settings.sendDictionaryHints = true
        let outcome = try await pipeline.execute(audioFileURL: audio(), mode: .english, settings: settings, entries: [DictionaryEntry(term: "Widget")])
        XCTAssertEqual(outcome.finalText, "Hello.")
        let bodies = await transport.bodies()
        XCTAssertEqual(bodies.count, 2)
        XCTAssertTrue(bodies[0].contains("Widget")); XCTAssertTrue(bodies[1].contains("Widget"))
    }
    func testInvalidModelIsRejectedBeforeUploadingAudio() async throws {
        let transport = PipelineTransport("こんにちは")
        let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
        var settings = AppSettings(); settings.polishModel = "../evil"
        do { _ = try await pipeline.execute(audioFileURL: audio(), mode: .normal, settings: settings, entries: []); XCTFail() } catch { }
        let bodies = await transport.bodies(); XCTAssertTrue(bodies.isEmpty)
    }

    func testTimeCorrectionAcceptsOnlyUnambiguousFinalTime() async throws {
        for (input, response, expected) in [
            ("会議は3時、いや4時です。", "会議は4時です。", "会議は4時です。"),
            ("会議は3時、いや4時半です。", "会議は4時半です。", "会議は4時半です。"),
            ("会議は3時、いや4時15分です。", "会議は4時15分です。", "会議は4時15分です。"),
            ("前回は3時、やっぱり4時でお願いします。", "前回は4時でお願いします。", "3時"),
            ("会議は3時、いや4時です。", "会議は5時です。", "3時"),
            ("会議は3時、いや4時かもしれません。", "会議は4時です。", "3時"),
            ("「3時、いや4時」", "「4時」", "3時"),
        ] {
            let transport = PipelineTransport(input, response)
            let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
            let result = try await pipeline.execute(audioFileURL: audio(), mode: .normal, settings: AppSettings(), entries: [])
            XCTAssertTrue(result.finalText.contains(expected), result.finalText)
        }
    }

    func testCancelledStageNeverStartsItsNetworkRequest() async throws {
        for cancelAtPolish in [false, true] {
            let transport = PipelineTransport("こんにちは", "こんにちは。")
            let file = try audio()
            let task = Task {
                try await GeminiPipeline(apiKey: "test", transport: transport).execute(
                    audioFileURL: file, mode: .normal, settings: AppSettings(), entries: [],
                    onStageChange: { phase in
                        if case .transcribing = phase, cancelAtPolish { return }
                        withUnsafeCurrentTask { $0?.cancel() }
                    })
            }
            do {
                _ = try await task.value
                XCTFail("expected cancellation")
            } catch is CancellationError {}
            let bodies = await transport.bodies()
            XCTAssertEqual(bodies.count, cancelAtPolish ? 1 : 0)
        }
    }

    func testNormalModeKeepsQuotedWordsAndNegativeMeaning() async throws {
        for (input, response) in [
            ("参加できません。", "参加できます。"),
            ("対応します。", "対応しません。"),
            ("「資料を天賦する」と書いてある。", "「資料を添付する」と書いてある。")
        ] {
            let transport = PipelineTransport(input, response)
            let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
            let result = try await pipeline.execute(audioFileURL: audio(), mode: .normal, settings: AppSettings(), entries: [])
            XCTAssertEqual(result.finalText, input)
        }
    }

    func testEnglishAlwaysUsesGeminiEvenInFastMode() async throws {
        let transport = PipelineTransport("また明日。", "Translation: \"See you tomorrow.\"")
        let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
        let result = try await pipeline.execute(audioFileURL: audio(), mode: .english,
                                                settings: AppSettings(fastJapaneseInput: true), entries: [])
        XCTAssertEqual(result.finalText, "See you tomorrow.")
        let requests = await transport.requests
        XCTAssertEqual(requests.compactMap { $0.url?.host }, Array(repeating: "generativelanguage.googleapis.com", count: 2))
        XCTAssertEqual(requests.first?.url?.path, "/v1beta/interactions")
        XCTAssertEqual(requests.last?.url?.path, "/v1beta/models/gemini-3.5-flash-lite:generateContent")
    }

    func testGeminiOnlyUsesDedicatedSettings() throws {
        let name = "micu-gemini-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var legacy = AppSettings(triggerKey: .rightCommand)
        legacy.sendDictionaryHints = true
        defaults.set(try JSONEncoder().encode(legacy), forKey: "dev.micu2.app.settings")
        let fresh = AppSettings.load(from: defaults)
        XCTAssertEqual(fresh.triggerKey, .rightOption)
        XCTAssertFalse(fresh.sendDictionaryHints)
        fresh.save(to: defaults)
        XCTAssertNotNil(defaults.data(forKey: "dev.micu.gemini.app.settings"))
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: XCTUnwrap(defaults.data(forKey: "dev.micu2.app.settings"))), legacy)
    }

    func testGeminiIgnoresInputEchoAndRejectsTruncation() throws {
        let data = Data(#"{"status":"completed","steps":[{"type":"user_input","content":[{"text":"非表示"}]},{"type":"model_output","content":[{"type":"text","text":"こんにちは"}]}]}"#.utf8)
        XCTAssertEqual(try GeminiClient.extractInteractionText(from: data), "こんにちは")
        for status in ["failed", "in_progress", "cancelled", "incomplete"] {
            let partial = Data(#"{"status":"\#(status)","output_text":"途中"}"#.utf8)
            XCTAssertThrowsError(try GeminiClient.extractInteractionText(from: partial))
        }
        for reason in ["MAX_TOKENS", "SAFETY", "OTHER"] {
            let partial = Data(#"{"candidates":[{"finishReason":"\#(reason)","content":{"parts":[{"text":"途中"}]}}]}"#.utf8)
            XCTAssertThrowsError(try GeminiClient.extractGenerateContentText(from: partial))
        }
    }
}
