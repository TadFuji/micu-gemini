// SPDX-License-Identifier: MIT
import XCTest
@testable import MicuCore

final class QuantityCorrectionTests: XCTestCase {
    func testPhoneticCountersAndMissingStop() {
        let samples = [
            ("買い物です。リンゴ5個、バナナをふたふさ。牛乳を1本あ、やっぱりリンゴは10個にしてください。午前10時に出発。", "買い物です。リンゴ10個、バナナを2房、牛乳を1本でお願いします。午前10時に出発。"),
            ("買い物です。リンゴを5個、バナナをふたふさ牛乳を1本あやっぱりリンゴは10個にしてください。午前10時に出発。", "買い物です。リンゴを10個、バナナを2房、牛乳を1本でお願いします。午前10時に出発。"),
            ("買い物のメモです。りんごを 5個、バナナをふたふさ、牛乳を 1本あやっぱりリンゴは 10個にしてください。", "買い物のメモです。りんごを10個、バナナを2房、牛乳を1本でお願いします。"),
            ("予定です。みかんを3個、ぶどうをみふさ、パンを1袋、やっぱりみかんは4個にしてください。", "予定です。みかんを4個、ぶどうを3房、パンを1袋でお願いします。"),
            ("買い物です。りんご5個、バナナふたふさ。あ、やっぱりバナナは3房にしてください。", "買い物です。りんご5個、バナナ3房でお願いします。")
        ]
        for (input, expected) in samples {
            XCTAssertEqual(QuantityCorrection.correctingLists(in: input, protectedTerms: []), expected)
        }
        for input in [
            "りんご5個、ぶどうをじゅうごふさ、牛乳を1本あやっぱりりんごは10個にしてください。",
            "りんご5個、バナナをふたふさ。翌日は牛乳を1本あやっぱりりんごは10個にしてください。",
            "りんご5個、バナナをふたふさ。りんごを1個あやっぱりりんごは10個にしてください。",
            "りんご5個、バナナをふたふさ。牛乳を1本あやっぱりりんごは10箱にしてください。",
            "「りんご5個、バナナふたふさあやっぱりりんごは10個にしてください。」",
            "りんご5個、バナナふたふさあやっぱりりんごは10個追加してください。",
            "りんご5個、りんご3個あやっぱりりんごは10個にしてください。",
            "りんご5個、バナナふたふさ\nあやっぱりりんごは10個にしてください。"
        ] {
            XCTAssertEqual(QuantityCorrection.correctingLists(in: input, protectedTerms: []), input)
        }
    }
    func testEmbeddedListRespectsTermsAndOriginalCompleteRequests() async throws {
        let text = "みかん2個、ぶどうをふたふさ。牛乳を1本あ、やっぱりみかんは3個にしてください。"
        let locked = try await JapaneseFormatting.format(text, protectedTerms: ["牛乳"], using: nil)
        XCTAssertEqual(locked, text)
        let disabled = try await JapaneseFormatting.format(text, protectedTerms: [], allowCorrections: false, using: nil)
        XCTAssertEqual(disabled, text)
        let direct = "みかん2個、ぶどう2房、やっぱりみかんは3個に変更してください。"
        let result = try await JapaneseFormatting.format(direct, protectedTerms: [], using: nil)
        XCTAssertEqual(result, "みかん3個、ぶどう2房に変更してください。")
    }
    func testListFollowedByExplicitRequest() {
        let cases = [
            ("買い物です。りんごを5個、バナナを2房、牛乳を1本。あ、やっぱり、りんごは10個にしてください。以上です。", "買い物です。りんごを10個、バナナを2房、牛乳を1本でお願いします。以上です。"),
            ("鉛筆3本、ノート2冊。やっぱりノートは4冊でお願いします。", "鉛筆3本、ノート4冊でお願いします。"),
            ("鉛筆3本、ノート2冊。やっぱりノートは4冊に変更してください。", "鉛筆3本、ノート4冊に変更してください。"),
            ("りんご5個、りんご3個。やっぱりりんごは10個にしてください。", "りんご5個、りんご3個。やっぱりりんごは10個にしてください。"),
            ("りんご5個、バナナ2房。やっぱりりんごは10個追加してください。", "りんご5個、バナナ2房。やっぱりりんごは10個追加してください。"),
            ("「りんご5個、バナナ2房。やっぱりりんごは10個にしてください。」", "「りんご5個、バナナ2房。やっぱりりんごは10個にしてください。」"),
            ("りんご5個、バナナ2房。\nやっぱりりんごは10個にしてください。", "りんご5個、バナナ2房。\nやっぱりりんごは10個にしてください。"),
            ("りんご5個。やっぱりりんごは10個にしてください。", "りんご5個。やっぱりりんごは10個にしてください。"),
            ("りんご5個、バナナ2房。やっぱりりんごは10個にしてください。やっぱりバナナは3房にしてください。", "りんご5個、バナナ2房。やっぱりりんごは10個にしてください。やっぱりバナナは3房にしてください。")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(QuantityCorrection.correctingLists(in: input, protectedTerms: []), expected)
        }
        let text = "りんご5個、バナナ2房。やっぱりりんごは10個にしてください。"
        XCTAssertEqual(QuantityCorrection.correctingLists(in: text, protectedTerms: ["りんご"]), text)
    }
    func testCorrectionsAndPreservation() async throws {
        let cases = [
            ("リンゴ 5個、バナナジュッフサやっぱりリンゴは10個", "リンゴ10個、バナナ10房"),
            ("りんご 5個、バナナじゅうふさ、やっぱりりんごは 10個。", "りんご10個、バナナ10房。"),
            ("鉛筆3本、ノート2冊、やっぱりノートは4冊。", "鉛筆3本、ノート4冊。"),
            ("リンゴ5個、リンゴ3個、やっぱりリンゴは10個", "リンゴ5個、リンゴ3個、やっぱりリンゴは10個"),
            ("リンゴ5個、やっぱりリンゴは10箱", "リンゴ5個、やっぱりリンゴは10箱"),
            ("リンゴ5個、やっぱりリンゴは10個追加", "リンゴ5個、やっぱりリンゴは10個追加"),
            ("「リンゴ5個、やっぱりリンゴは10個」", "「リンゴ5個、やっぱりリンゴは10個」"),
            ("送料500円、やっぱり送料は100円", "送料500円、やっぱり送料は100円")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(QuantityCorrection.apply(input), expected)
        }
        let input = cases[0].0
        let disabled = try await JapaneseFormatting.format(input, protectedTerms: [], allowCorrections: false, using: nil)
        XCTAssertEqual(disabled, input)
        let protected = try await JapaneseFormatting.format(input, protectedTerms: ["リンゴ"], using: nil)
        XCTAssertEqual(protected, input)
        let enabled = try await JapaneseFormatting.format(input, protectedTerms: [], using: nil)
        XCTAssertEqual(enabled, cases[0].1)
    }
    func testQuantityRegressionCasesAreIdempotent() {
        let corrections = [
            ("りんご5個、バナナ十ふさ、やっぱりりんごは10個でお願いします。", "りんご10個、バナナ10房でお願いします。"),
            ("りんご5個、バナナ10ふさ、やっぱりりんごは10個に変更してください。", "りんご10個、バナナ10房に変更してください。"),
            ("リンゴ5個、バナナ10房、やっぱりリンゴは10個", "リンゴ10個、バナナ10房"),
            ("リンゴ5個、バナナ10房、やっぱりバナナは3房。", "リンゴ5個、バナナ3房。"),
            ("鉛筆3本、ノート2冊、消しゴム1個、やっぱりノートは4冊。", "鉛筆3本、ノート4冊、消しゴム1個。"),
            ("みかん５個、バナナ３房、やっぱりミカンは１０個。", "みかん１０個、バナナ３房。"),
            ("牛乳二本、卵五個、やっぱり卵は十個。", "牛乳二本、卵十個。"),
            ("りんごを5個、バナナを10房、やっぱりりんごは10個にしてください。", "りんごを10個、バナナを10房にしてください。")
        ]
        let preserved = [
            "リンゴ5個、リンゴ10個", "リンゴ5個、バナナ10房、やっぱりリンゴはあと10個追加で。",
            "リンゴ5個、やっぱりリンゴは10個？", "青リンゴ5個、やっぱりリンゴは10個",
            "リンゴ5個、やっぱりリンゴは10個ではない。", "「リンゴ5個、やっぱりリンゴは10個」と話した",
            "リンゴ5個。やっぱりリンゴは10個。", "リンゴ5個、やっぱりリンゴは10個かもしれない",
            "リンゴ5個、やっぱりリンゴは10個、やっぱりリンゴは2個", "りんごバナナ10房、やっぱりりんごは10個。",
            "リンゴ5個、バナナ10房、やっぱりみかんは2個。", "りんご5個、バナナジューさ、やっぱりりんごは10個。",
            "リンゴ5個、やっぱりリンゴは10.5個。", "薬5錠、やっぱり薬は10錠。"
        ]
        for (input, expected) in corrections + preserved.map({ ($0, $0) }) {
            let actual = QuantityCorrection.apply(input)
            XCTAssertEqual(actual, expected, "Input: \(input)")
            XCTAssertEqual(QuantityCorrection.apply(actual), actual, "Input: \(input)")
        }
    }

    func testPublishedFruitExamplesAndSpeechBoundaryVariations() {
        let samples: [(String, [String])] = [
            ("りんごを5個、バナナを2房。やっぱり、りんごは10個",
             ["りんごを10個、バナナを2房", "りんごを10個、バナナを2房。"]),
            ("りんごを5個、バナナを2房。やっぱりりんごは10個。",
             ["りんごを10個、バナナを2房。"]),
            ("リンゴを5個、バナナを2房。あっ、やっぱりリンゴは10個にしてください。",
             ["リンゴを10個、バナナを2房でお願いします。", "リンゴを10個、バナナを2房にしてください。"]),
            ("リンゴを5個、バナナを2房。あっ、やっぱりリンゴは10個にしてください",
             ["リンゴを10個、バナナを2房でお願いします", "リンゴを10個、バナナを2房にしてください",
              "リンゴを10個、バナナを2房でお願いします。", "リンゴを10個、バナナを2房にしてください。"]),
            ("りんごを5個、バナナを2房、あ、やっぱり、りんごは10個。",
             ["りんごを10個、バナナを2房。"]),
            ("りんごを 5個、バナナを 2房。　あっ、 やっぱり、 りんごは 10個。",
             ["りんごを10個、バナナを2房。"]),
            ("鉛筆を3本、ノートを2冊。やっぱりノートは4冊。",
             ["鉛筆を3本、ノートを4冊。"])
        ]
        for (input, accepted) in samples {
            let result = JapaneseFormatting.correctExplicitRepairs(input, protectedTerms: [])
            XCTAssertTrue(accepted.contains(result), "Input: \(input) -> \(result)")
            XCTAssertEqual(JapaneseFormatting.correctExplicitRepairs(result, protectedTerms: []), result)
        }
    }

    func testShortCrossSentenceCorrectionRetainsAmbiguousLists() {
        let cases = [
            "リンゴを5個、バナナを2房。やっぱりリンゴは10個。じゃなくて8個にしてください。",
            "リンゴを5個、バナナを2房。やっぱりリンゴは10個。追加でお願いします。",
            "リンゴを5個、明日はリンゴを2個。やっぱりリンゴは10個。",
            "リンゴを5個、追加でリンゴを2個。やっぱりリンゴは10個。",
            "リンゴを5個、バナナを2房。明日はリンゴを10個。",
            "リンゴを5個、バナナを2房。明日はやっぱりリンゴを10個。",
            "リンゴを5個、バナナを2房。リンゴを10個。",
            "「リンゴを5個、バナナを2房。やっぱりリンゴは10個。」",
            "リンゴを5個、バナナを2房。やっぱりリンゴは10箱。",
            "リンゴを5個、バナナを2房。やっぱりリンゴは10個追加。",
            "りんごを5個、リンゴを3個。やっぱりリンゴは10個。",
            "リンゴを5個、バナナを2房。やっぱりリンゴは10個？",
            "リンゴを5個、バナナを2房。\nやっぱりリンゴは10個。",
            "リンゴを5個、バナナを2房。やっぱりリンゴは10個。やっぱりバナナは3房。"
        ]
        for input in cases {
            let result = JapaneseFormatting.correctExplicitRepairs(input, protectedTerms: [])
            XCTAssertEqual(result, input)
            XCTAssertEqual(JapaneseFormatting.correctExplicitRepairs(result, protectedTerms: []), result)
        }

        let input = "りんごを5個、バナナを2房。あっ、やっぱりりんごは10個。"
        for term in ["りんご", "5個", "バナナ"] {
            XCTAssertEqual(JapaneseFormatting.correctExplicitRepairs(input, protectedTerms: [term]), input, term)
        }
    }

}
