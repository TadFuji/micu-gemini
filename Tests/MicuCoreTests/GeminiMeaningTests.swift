import XCTest
@testable import MicuCore

private actor MeaningTransport: HTTPTransport {
    private let transcript: String
    private let polished: String
    private(set) var requestCount = 0

    init(transcript: String, polished: String) {
        self.transcript = transcript
        self.polished = polished
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requestCount += 1
        let object: [String: Any] = requestCount == 1
            ? ["output_text": transcript]
            : ["candidates": [["content": ["parts": [["text": polished]]]]]]
        let data = try JSONSerialization.data(withJSONObject: object)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (data, response)
    }
}

final class GeminiMeaningTests: XCTestCase {
    private func assertOutput(
        transcript: String, polished: String, expected: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        try Data("RIFF-test".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let transport = MeaningTransport(transcript: transcript, polished: polished)
        let pipeline = GeminiPipeline(apiKey: "test", transport: transport)
        let outcome = try await pipeline.execute(
            audioFileURL: url, mode: .normal, settings: AppSettings(), entries: []
        )

        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 2, file: file, line: line)
        XCTAssertEqual(outcome.rawText, transcript, file: file, line: line)
        XCTAssertEqual(outcome.finalText, expected,
                       "文字起こし: \(transcript) / 整形の提案: \(polished)",
                       file: file, line: line)
    }

    private func assertRejected(
        _ transcript: String, _ polished: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await assertOutput(transcript: transcript, polished: polished, expected: transcript,
                               file: file, line: line)
    }

    func testPreservesSpeakersAndRecipients() async throws {
        try await assertRejected("僕が明日の会議に参加します。", "私が明日の会議に参加します。")
        try await assertRejected("田中さんが佐藤さんに資料を送ります。", "佐藤さんが田中さんに資料を送ります。")
        try await assertRejected("僕から彼女に連絡します。", "彼女から僕に連絡します。")
    }

    func testPreservesNegationWithinUtterance() async throws {
        try await assertRejected("会議には参加しませんが、資料は送ります。", "会議には参加しますが、資料は送ります。")
        try await assertRejected("資料を送らずに、会議に参加します。", "資料を送って、会議に参加します。")
        try await assertRejected("資料は送らず、メールは送ってください。", "資料は送って、メールは送らないでください。")
    }

    func testPreservesTimeAndUnits() async throws {
        try await assertOutput(transcript: "開始は午後 3時、いや4時半でお願いします。",
                               polished: "開始は午後 4時半でお願いします。",
                               expected: "開始は午後3時、いや4時半でお願いします。")
        try await assertRejected("集合は午前9時です。", "集合は午後9時です。")
        try await assertRejected("会議は午後3時半からです。", "会議は午後3時からです。")
        try await assertRejected("面接は午後3時からです。", "面接は午後3時半からです。")
        try await assertRejected("資料を5部お願いします。", "資料を5冊お願いします。")
        try await assertRejected("担当者は3人です。", "担当者は3社です。")
    }

    func testPreservesNumericMeaningWithUnchangedDigits() async throws {
        try await assertRejected("候補は一、二、三です。", "候補は一二三です。")
        try await assertRejected("予算は十、二十万円です。", "予算は十二十万円です。")
        try await assertRejected("予算は3万円以下です。", "予算は3万円以上です。")
        try await assertRejected("この申請は1回まで可能です。", "この申請は1回ずつ可能です。")
        try await assertRejected("参加者は3人だけです。", "参加者は3人以上です。")
    }

    func testPreservesQuestion() async throws {
        try await assertRejected("明日の会議に参加できますか？", "明日の会議に参加できます。")
        try await assertRejected("明日来る？", "明日来る。")
    }

    func testPreservesQuotedSpeech() async throws {
        try await assertRejected("彼は「明日は行かない」と言いました。", "彼は「明日は行く」と言いました。")
        try await assertRejected("「すぐ送ります」と伝えてください。", "「すぐ送ります」と伝えました。")
        try await assertRejected("「資料を天賦する」と書いてありました。", "「資料を添付する」と書いてありました。")
    }

    func testPreservesDevicesAndActions() async throws {
        try await assertRejected("新しいMacを購入します。", "新しいiPhoneを購入します。")
        try await assertRejected("Macで作成し、iPhoneで確認します。", "iPhoneで作成し、Macで確認します。")
    }

    func testPreservesMaterialDetails() async throws {
        try await assertRejected("ここで、はきものを脱いでください。", "ここでは、きものを脱いでください。")
        try await assertRejected("明日までに資料と請求書を送ってください。", "明日までに資料を送ってください。")
        try await assertRejected("この案はまだ検討中です。", "この案は検討中です。")
        try await assertRejected("明日は会議に参加して、その後に会場を確認します。", "明日は会議に参加します。")
    }

    func testAcceptsPunctuationFillerRemovalAndClearHomophoneCorrection() async throws {
        try await assertOutput(
            transcript: "明日の会議は予定通り開催します",
            polished: "明日の会議は予定通り開催します。",
            expected: "明日の会議は予定通り開催します。"
        )
        try await assertOutput(
            transcript: "えーと、明日の会議は予定通り開催します",
            polished: "明日の会議は予定通り開催します。",
            expected: "明日の会議は予定通り開催します。"
        )
        try await assertOutput(
            transcript: "資料を天賦してください",
            polished: "資料を添付してください。",
            expected: "資料を添付してください。"
        )
        try await assertOutput(
            transcript: "僕がMacで資料を作成します",
            polished: "僕がMacで資料を作成します。",
            expected: "僕がMacで資料を作成します。"
        )
    }
}
