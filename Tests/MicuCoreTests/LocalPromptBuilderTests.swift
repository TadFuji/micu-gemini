// SPDX-License-Identifier: MIT

import XCTest
@testable import MicuCore

final class LocalPromptBuilderTests: XCTestCase {
    func testBuildInstructionsIncludesSelectedDictionaryEntries() {
        let entries = [
            DictionaryEntry(term: "SwiftUI", alias: nil),
            DictionaryEntry(term: "micu 2", alias: "みくろーかる"),
            DictionaryEntry(term: "UnusedWord", alias: nil)
        ]

        let enCleanupPrompt = LocalPromptBuilder.buildEnglishCleanupInstructions(
            entries: [
                DictionaryEntry(term: "SwiftUI", alias: nil),
                DictionaryEntry(term: "人工知能", alias: "AI"),
                DictionaryEntry(term: "UnusedWord", alias: nil)
            ],
            sourceText: "um, test SwiftUI and AI please."
        )
        XCTAssertTrue(enCleanupPrompt.contains("verbatim"))
        XCTAssertTrue(enCleanupPrompt.contains("NEVER rewrite"))
        XCTAssertTrue(enCleanupPrompt.contains("SwiftUI"))
        XCTAssertFalse(enCleanupPrompt.contains("人工知能"))
        XCTAssertFalse(enCleanupPrompt.contains("UnusedWord"))

        let enTranslatePrompt = LocalPromptBuilder.buildTranslateToEnglishInstructions(
            entries: entries,
            sourceText: "SwiftUI で画面を作ります。"
        )
        XCTAssertTrue(enTranslatePrompt.contains("Japanese-to-English"))
        XCTAssertTrue(enTranslatePrompt.contains("SwiftUI"))
        XCTAssertFalse(enTranslatePrompt.contains("UnusedWord"))

        // Item 21: Giant 20,000-char dictionary alias must be skipped cleanly without exceeding budget
        let oversizedEntries = [
            DictionaryEntry(term: "Oxford", alias: String(repeating: "x", count: 20_000)),
            DictionaryEntry(term: "ShortTerm", alias: nil)
        ]
        let boundedPrompt = LocalPromptBuilder.buildTranslateToEnglishInstructions(
            entries: oversizedEntries,
            sourceText: "Oxford \(String(repeating: "x", count: 20_000)) ShortTerm"
        )
        XCTAssertFalse(boundedPrompt.contains(String(repeating: "x", count: 100)))
        XCTAssertTrue(boundedPrompt.contains("ShortTerm"))
    }

    func testSplitIntoChunksSplitsAtSentenceBoundaries() {
        let short = "短い文章です。"
        XCTAssertEqual(LocalPromptBuilder.splitIntoChunks(short, maxCharacters: 1200), [short])

        let sentence1 = String(repeating: "あ", count: 40) + "。"
        let sentence2 = String(repeating: "い", count: 40) + "。"
        let sentence3 = String(repeating: "う", count: 40) + "。"
        let combined = sentence1 + sentence2 + sentence3

        let chunks = LocalPromptBuilder.splitIntoChunks(combined, maxCharacters: 90)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0], sentence1 + sentence2)
        XCTAssertEqual(chunks[1], sentence3)

        // Long text without punctuation should still split cleanly
        let noPunct = String(repeating: "あ", count: 1300)
        let hardChunks = LocalPromptBuilder.splitIntoChunks(noPunct, maxCharacters: 550)
        XCTAssertEqual(hardChunks.count, 3)
        XCTAssertEqual(hardChunks.map(\.count), [550, 550, 200])

        // Decimal numbers ending exactly on the chunk boundary must not be split into "3." and "14"
        let prefix = String(repeating: "a", count: 548) + " 3."
        let decimalText = prefix + "14 is pi."
        let decimalChunks = LocalPromptBuilder.splitIntoChunks(decimalText, maxCharacters: 551)
        XCTAssertTrue(decimalChunks.joined(separator: " ").contains("3.14"))
    }

    func testWrapAndCleanTranscriptTagsAndSuspiciousOutputDetection() {
        let wrapped = LocalPromptBuilder.wrapTranscriptForPrompt("テスト文")
        XCTAssertEqual(wrapped, "<transcript>\nテスト文\n</transcript>")

        let echoed = "<transcript>\nテスト文です。\n</transcript>"
        XCTAssertEqual(
            LocalPromptBuilder.cleanModelOutput(echoed, originalInput: "テスト文"),
            "テスト文です。"
        )

        XCTAssertTrue(
            LocalPromptBuilder.isSuspiciousOutput(
                "申し訳ありませんが、そのリクエストにはお答えできません。",
                original: "明日の会議を予約して。",
                isTranslation: false
            )
        )
        XCTAssertTrue(
            LocalPromptBuilder.isSuspiciousOutput(
                String(repeating: "回答文です。", count: 30),
                original: "これは何ですかと聞いてみますか",
                isTranslation: false
            )
        )
        XCTAssertFalse(
            LocalPromptBuilder.isSuspiciousOutput(
                "これは何ですかと聞いてみますか？",
                original: "これは何ですかと聞いてみますか",
                isTranslation: false
            )
        )
    }

    func testCleanModelOutputRemovesFencesLabelsAndWrapperQuotes() {
        let fenced = """
        ```text
        整形結果: 「明日の会議は午後3時です。」
        ```
        """
        XCTAssertEqual(
            LocalPromptBuilder.cleanModelOutput(fenced, originalInput: "明日の会議は午後3時です"),
            "明日の会議は午後3時です。"
        )

        // Preserves quotes if the original input itself was intentionally wrapped in quotes
        XCTAssertEqual(
            LocalPromptBuilder.cleanModelOutput("「重要事項」", originalInput: "「重要事項」"),
            "「重要事項」"
        )

        XCTAssertEqual(
            LocalPromptBuilder.cleanModelOutput("Translation: \"See you tomorrow.\"", originalInput: "また明日。"),
            "See you tomorrow."
        )

        // Preserves outer quotes if inner quotes exist ("A" and "B")
        XCTAssertEqual(
            LocalPromptBuilder.cleanModelOutput("\"Yes,\" he said, \"no.\"", originalInput: "Yes, he said, no."),
            "\"Yes,\" he said, \"no.\""
        )

        // Preserves prefix labels if the original input already started with that exact label
        XCTAssertEqual(
            LocalPromptBuilder.cleanModelOutput("Output: 42", originalInput: "Output: 42"),
            "Output: 42"
        )
    }

    func testRemoveObviousFillersPreservesRealWordsAndFixesAllReviewEdgeCases() {
        // Basic Japanese & fused SpeechTranscriber fillers
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("ああ、明日の会議なんだけど、うん、えーと、午後3時で大丈夫だよ。"),
            "明日の会議なんだけど、午後3時で大丈夫だよ。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("明日の会議なんだけど、うんえーと午後 3時で大丈夫だよ。資料は後で送るね。"),
            "明日の会議なんだけど、午後 3時で大丈夫だよ。資料は後で送るね。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("基本的には、ああ、いらない文字を削除するだけにしてほしいんだよね。うん、元の文章は変えないでね。"),
            "基本的には、いらない文字を削除するだけにしてほしいんだよね。元の文章は変えないでね。"
        )

        // M1/M2/M3/M7 Japanese fixes: period remnants, long vowel remnants, real words, quotes, indentation
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("うん。明日の会議なんだけど"),
            "明日の会議なんだけど"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("そうだね。うん。またね"),
            "そうだね。またね"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("えーと。明日行くよ。"),
            "明日行くよ。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("うん。"),
            "うん。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("あのーー、明日"),
            "明日"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("えっとー、次です。"),
            "次です。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("えーとですね、明日は休みです。"),
            "明日は休みです。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("うーんと安くしてね。"),
            "うーんと安くしてね。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("「あれ、えーと」と言った。"),
            "「あれ、えーと」と言った。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("あれ、えーと。次に行こう。"),
            "あれ。次に行こう。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("会議はえーと3時です。"),
            "会議は3時です。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("「そう、うん、行くよ」と「うん」と返事した。"),
            "「そう、うん、行くよ」と「うん」と返事した。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("あの人の運動記録とそのファイル、それにええと、次も確認して。"),
            "あの人の運動記録とそのファイル、それに次も確認して。"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("Really? Yes.\n  行頭スペースも残る。"),
            "Really? Yes.\n  行頭スペースも残る。"
        )

        // M1/M3/M4 English fixes: abbreviations, units, real words ("err"), quotes, punctuation, capitalization
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("um, uh, bring an umbrella please", isEnglish: true),
            "bring an umbrella please"
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("Go to the ER now.", isEnglish: true),
            "Go to the ER now."
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("We should err on the side of caution.", isEnglish: true),
            "We should err on the side of caution."
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("Use a 10 Ah battery.", isEnglish: true),
            "Use a 10 Ah battery."
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("Say \"um\" twice.", isEnglish: true),
            "Say \"um\" twice."
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("It's fine. Um, we can go.", isEnglish: true),
            "It's fine. We can go."
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("Um, I agree. Uh, thanks.", isEnglish: true),
            "I agree. Thanks."
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("Okay. Um. Let's go.", isEnglish: true),
            "Okay. Let's go."
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("Um.", isEnglish: true),
            "Um."
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("e.g., this, U.S., Japan, and He said 'yes', then.", isEnglish: true),
            "e.g., this, U.S., Japan, and He said 'yes', then."
        )
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("Wait, uh, we should check ER.", isEnglish: true, protectedTerms: ["ER"]),
            "Wait, we should check ER."
        )
        // Item 17: Protected lowercase term at sentence start keeps its exact case after capitalized filler removal
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("Um, micu works.", isEnglish: true, protectedTerms: ["micu"]),
            "micu works."
        )
    }

    func testIsSuspiciousOutputGuardsAndTranslationApologyExemption() {
        // Casual-to-formal rewriting must be rejected
        XCTAssertTrue(
            LocalPromptBuilder.isSuspiciousOutput(
                "明日の会議は午後3時で問題ありません",
                original: "明日の会議なんだけど、午後3時で大丈夫だよ",
                isTranslation: false
            )
        )

        // Numeric changes and negation flips in English cleanup must be rejected
        XCTAssertTrue(
            LocalPromptBuilder.isSuspiciousOutput(
                "Send 100 copies.",
                original: "Send 10 copies.",
                isTranslation: false
            )
        )
        XCTAssertTrue(
            LocalPromptBuilder.isSuspiciousOutput(
                "Do send it now.",
                original: "Do not send it now.",
                isTranslation: false
            )
        )

        // Translation of legitimate Japanese apology/inability must NOT be flagged as refusal
        XCTAssertFalse(
            LocalPromptBuilder.isSuspiciousOutput(
                "I'm sorry, but I cannot attend tomorrow's meeting.",
                original: "申し訳ありませんが、明日の会議には出席できません。",
                isTranslation: true
            )
        )
        // Actual AI refusal boilerplate in translation still rejected
        XCTAssertTrue(
            LocalPromptBuilder.isSuspiciousOutput(
                "As an AI language model, I cannot assist with that.",
                original: "会議のメモを送って。",
                isTranslation: true
            )
        )

        // Item 18: Word-order reversal in English cleanup and untranslated Japanese echo must be rejected
        XCTAssertTrue(
            LocalPromptBuilder.isSuspiciousOutput(
                "Alice called Bob.",
                original: "Bob called Alice.",
                isTranslation: false
            )
        )
        XCTAssertTrue(
            LocalPromptBuilder.isSuspiciousOutput(
                "明日の会議には遅れずに来てください。",
                original: "明日の会議には遅れずに来てください。",
                isTranslation: true
            )
        )
        // Mixed English translation preserving a Japanese proper noun must remain allowed
        XCTAssertFalse(
            LocalPromptBuilder.isSuspiciousOutput(
                "Please email 山田さん.",
                original: "山田さんにメールしてください。",
                isTranslation: true
            )
        )
    }

    func testRemoveObviousFillersHandlesMoreThanEightFillersInLongTranscript() {
        let filled = [
            "えーと、1つ目です。",
            "あのー、2つ目です。",
            "うん、3つ目です。",
            "えっと、4つ目です。",
            "まあ、5つ目です。",
            "そのー、6つ目です。",
            "ああ、7つ目です。",
            "うーん、8つ目です。",
            "えーと、9つ目です。",
            "あのー、10個目です。",
            "うん、11個目です。",
            "えー、12個目です。"
        ].joined(separator: " ")
        let expected = [
            "1つ目です。",
            "2つ目です。",
            "3つ目です。",
            "4つ目です。",
            "5つ目です。",
            "6つ目です。",
            "7つ目です。",
            "8つ目です。",
            "9つ目です。",
            "10個目です。",
            "11個目です。",
            "12個目です。"
        ].joined(separator: " ")

        XCTAssertEqual(LocalPromptBuilder.removeObviousFillers(filled), expected)

        let englishMany = (1...12).map { "um item \($0)." }.joined(separator: " ")
        let englishExpected = (1...12).map { "item \($0)." }.joined(separator: " ")
        XCTAssertEqual(LocalPromptBuilder.removeObviousFillers(englishMany, isEnglish: true), englishExpected)

        // Interleaved quotes before and after fillers preserve quoted fillers while stripping outside fillers
        XCTAssertEqual(
            LocalPromptBuilder.removeObviousFillers("「えーと」、ああ、「うん」、えーと、次"),
            "「えーと」、「うん」、次"
        )
    }

    func testRemoveObviousFillersScalesFastWith1000DictionaryTermsAnd250Sentences() {
        let protectedTerms = (0..<1000).map { "用語\($0)" }
        let input = Array(repeating: "えーと、次の資料を確認します。", count: 250).joined(separator: " ")
        let expected = Array(repeating: "次の資料を確認します。", count: 250).joined(separator: " ")

        let start = Date()
        let result = LocalPromptBuilder.removeObviousFillers(input, isEnglish: false, protectedTerms: protectedTerms)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result, expected)
        XCTAssertLessThan(elapsed, 1.0, "Filler removal with 1,000 terms took \(elapsed)s")
    }
}
