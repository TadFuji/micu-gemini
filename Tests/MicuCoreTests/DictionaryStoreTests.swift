// SPDX-License-Identifier: MIT

import XCTest
@testable import MicuCore

final class DictionaryStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("micu-2-dict-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testParseIgnoresCommentsAndBlankLinesAndDeduplicatesPreservingOrder() {
        let input = """
        # コメント行
          \u{20}
          SwiftUI \u{20}
        みくあぷり => MicuApp
        # 途中コメント
        SwiftUI
        => micu 2
        壊れた行 =>  \u{20}
        Obsidian
        """

        let entries = DictionaryStore.parse(text: input)
        XCTAssertEqual(entries, [
            DictionaryEntry(term: "SwiftUI", alias: nil),
            DictionaryEntry(term: "MicuApp", alias: "みくあぷり"),
            DictionaryEntry(term: "micu 2", alias: nil),
            DictionaryEntry(term: "Obsidian", alias: nil)
        ])
    }

    func testParseLimitsToSharedCapacity() {
        let lines = (1...5200).map { "Term\($0)" }.joined(separator: "\n")
        let entries = DictionaryStore.parse(text: lines)
        XCTAssertEqual(entries.count, 5000)
        XCTAssertEqual(entries.first?.term, "Term1")
        XCTAssertEqual(entries.last?.term, "Term5000")
    }

    func testEnsureDefaultFileExistsCreatesZeroEntryTemplateWithoutLegacy() throws {
        let fileURL = tempDir.appendingPathComponent("nested/dictionary.txt")
        let store = DictionaryStore(fileURL: fileURL, legacyMigrationURL: nil)

        try store.ensureDefaultFileExists()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertFalse(store.migratedFromLegacy)

        let entries = try store.loadEntries()
        XCTAssertEqual(entries.count, 0)
    }

    func testLegacyMigrationCopiesExistingDictionaryOnce() throws {
        let legacyURL = tempDir.appendingPathComponent("legacy/dictionary.txt")
        try FileManager.default.createDirectory(at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "SwiftUI\nみく => micu\n".write(to: legacyURL, atomically: true, encoding: .utf8)

        let targetURL = tempDir.appendingPathComponent("local/dictionary.txt")
        let store = DictionaryStore(fileURL: targetURL, legacyMigrationURL: legacyURL)

        let entries = try store.loadEntries()
        XCTAssertTrue(store.migratedFromLegacy)
        XCTAssertEqual(entries, [
            DictionaryEntry(term: "SwiftUI", alias: nil),
            DictionaryEntry(term: "micu", alias: "みく")
        ])
    }

    func testApplyLocalReplacementsUsesLongestAliasFirstWithoutChaining() {
        let entries = [
            DictionaryEntry(term: "山田", alias: "やま"),
            DictionaryEntry(term: "山田太郎", alias: "やまだたろう"),
            DictionaryEntry(term: "xyz", alias: "abc"),
            DictionaryEntry(term: "123", alias: "xy")
        ]

        let output = DictionaryStore.applyLocalReplacements(to: "やまだたろうさんと abc xy", entries: entries)
        XCTAssertEqual(output, "山田太郎さんと xyz 123")
    }

    func testApplyLocalReplacementsIsIdempotentWhenTargetContainsAlias() {
        let entries = [
            DictionaryEntry(term: "micu 2", alias: "micu"),
            DictionaryEntry(term: "ChatGPT", alias: "GPT"),
            DictionaryEntry(term: "API（説明）", alias: "API")
        ]

        let firstPass = DictionaryStore.applyLocalReplacements(to: "micu と GPT と API を試す", entries: entries)
        XCTAssertEqual(firstPass, "micu 2 と ChatGPT と API（説明） を試す")

        let secondPass = DictionaryStore.applyLocalReplacements(to: firstPass, entries: entries)
        XCTAssertEqual(secondPass, firstPass)

        let thirdPass = DictionaryStore.applyLocalReplacements(to: secondPass, entries: entries)
        XCTAssertEqual(thirdPass, firstPass)
    }

    func testApplyLocalReplacementsRespectsASCIIWordBoundaries() {
        let entries = [
            DictionaryEntry(term: "人工知能", alias: "AI")
        ]

        let output = DictionaryStore.applyLocalReplacements(
            to: "PAID plan uses AI and email with AI2 or AI.",
            entries: entries
        )
        XCTAssertEqual(output, "PAID plan uses 人工知能 and email with AI2 or 人工知能.")
    }

    func testSelectPromptEntriesPrioritizesMatchedAliasesAndTermsWithinBudget() {
        var entries: [DictionaryEntry] = [
            DictionaryEntry(term: "UnrelatedPlain", alias: nil),
            DictionaryEntry(term: "OtherRule", alias: "ほか"),
            DictionaryEntry(term: "GitHub", alias: nil),
            DictionaryEntry(term: "micu 2", alias: "みくろーかる")
        ]
        for i in 1...100 {
            entries.append(DictionaryEntry(term: "Extra\(i)", alias: nil))
        }

        let selected = DictionaryStore.selectPromptEntries(
            for: "今日はみくろーかるで github を確認します。",
            from: entries,
            maxCount: 5
        )
        XCTAssertEqual(selected.count, 5)
        XCTAssertEqual(selected[0], DictionaryEntry(term: "micu 2", alias: "みくろーかる"))
        XCTAssertEqual(selected[1], DictionaryEntry(term: "GitHub", alias: nil))
        XCTAssertEqual(selected[2], DictionaryEntry(term: "OtherRule", alias: "ほか"))
    }

    func testAppendTermAndCacheInvalidation() throws {
        let fileURL = tempDir.appendingPathComponent("dictionary.txt")
        let store = DictionaryStore(fileURL: fileURL, legacyMigrationURL: nil)

        XCTAssertTrue(try store.appendTerm("SwiftUI"))
        XCTAssertTrue(try store.appendTerm("やまだ => 山田"))
        XCTAssertFalse(try store.appendTerm("SwiftUI"))
        XCTAssertFalse(try store.appendTerm("# comment"))
        XCTAssertFalse(try store.appendTerm("Alpha\nBeta"))

        let entries = try store.loadEntries()
        XCTAssertEqual(entries, [
            DictionaryEntry(term: "SwiftUI", alias: nil),
            DictionaryEntry(term: "山田", alias: "やまだ")
        ])
    }

    func testEnglishSafeEntriesExcludesJapaneseScriptTargets() {
        let entries = [
            DictionaryEntry(term: "人工知能", alias: "AI"),
            DictionaryEntry(term: "山田太郎", alias: "やまだ"),
            DictionaryEntry(term: "micu 2", alias: "みく"),
            DictionaryEntry(term: "SwiftUI", alias: nil),
            DictionaryEntry(term: "𠮷", alias: "Topic")
        ]

        let safe = DictionaryStore.englishSafeEntries(from: entries)
        XCTAssertEqual(safe, [
            DictionaryEntry(term: "micu 2", alias: "みく"),
            DictionaryEntry(term: "SwiftUI", alias: nil)
        ])
    }

    func testApplyLocalReplacementsMatchesKatakanaMixedKanaAndKanjiReadingsIdempotently() {
        let entries = [
            DictionaryEntry(term: "渡邊", alias: "わたなべ"),
            DictionaryEntry(term: "Gemini", alias: "じぇみに"),
            DictionaryEntry(term: "Nano Banana", alias: "なのばなな"),
            DictionaryEntry(term: "Muse", alias: "みゅーず"),
            DictionaryEntry(term: "Antigravity", alias: "あんちぐらびてぃ"),
            DictionaryEntry(term: "Threads", alias: "すれっず"),
            DictionaryEntry(term: "Micu", alias: "みく"),
            DictionaryEntry(term: "YOSHIDA Lab", alias: "よしだらぼ")
        ]

        let input = "わた鍋です。吉田ラボでジエミニとなのバナナとミューズとアンチグラビティとスレッズとミクを使います。"
        let expected = "渡邊です。YOSHIDA LabでGeminiとNano BananaとMuseとAntigravityとThreadsとMicuを使います。"

        let first = DictionaryStore.applyLocalReplacements(to: input, entries: entries, allowKanjiReadingMatch: true)
        XCTAssertEqual(first, expected)

        // Must be strictly idempotent
        let second = DictionaryStore.applyLocalReplacements(to: first, entries: entries, allowKanjiReadingMatch: true)
        XCTAssertEqual(second, expected)

        // Supports inline separators (space / middle dot) and variant kanji with identical reading when opted in
        let spacedInput = "渡辺さんとナノ・バナナと吉田 ラボ"
        XCTAssertEqual(
            DictionaryStore.applyLocalReplacements(to: spacedInput, entries: entries, allowKanjiReadingMatch: true),
            "渡邊さんとNano BananaとYOSHIDA Lab"
        )

        // 2-character kana alias ("みく") must NOT replace unrelated Kanji words ("未来" -> みらい, not みく anyway; also check homophone kanji guard)
        let kanjiGuardEntries = [DictionaryEntry(term: "Micu", alias: "みく")]
        XCTAssertEqual(DictionaryStore.applyLocalReplacements(to: "ミクを使う", entries: kanjiGuardEntries), "Micuを使う")
    }

    func testSpeechRecognitionHintsIncludesKatakanaForJapaneseAliases() {
        let entries = [
            DictionaryEntry(term: "Gemini", alias: "じぇみに"),
            DictionaryEntry(term: "Threads", alias: "すれっず"),
            DictionaryEntry(term: "SwiftUI", alias: nil)
        ]

        let jaHints = DictionaryStore.speechRecognitionHints(from: entries, isJapanese: true)
        XCTAssertTrue(jaHints.contains("Gemini"))
        XCTAssertTrue(jaHints.contains("ジェミニ"))
        XCTAssertTrue(jaHints.contains("スレッズ"))

        let enHints = DictionaryStore.speechRecognitionHints(from: entries, isJapanese: false)
        XCTAssertFalse(enHints.contains("ジェミニ"))

        // Item 21: Early entry's Katakana alias stays inside first 100 hints even with 100+ terms
        var manyEntries = [DictionaryEntry(term: "Zeke", alias: "じーく")]
        for idx in 1...100 {
            manyEntries.append(DictionaryEntry(term: "Term\(idx)", alias: nil))
        }
        let cappedHints = Array(DictionaryStore.speechRecognitionHints(from: manyEntries, isJapanese: true).prefix(100))
        XCTAssertTrue(cappedHints.contains("Zeke"))
        XCTAssertTrue(cappedHints.contains("ジーク"))
        for limit in [-1, 0, 1, 2, 3, 99, 100, 101, 500] {
            let expected = Array(DictionaryStore.speechRecognitionHints(from: manyEntries, isJapanese: true).prefix(max(0, limit)))
            XCTAssertEqual(DictionaryStore.speechRecognitionHints(from: manyEntries, isJapanese: true, limit: limit), expected)
        }
        let duplicates = [DictionaryEntry(term: "Gemini", alias: "じぇみに"), DictionaryEntry(term: "Gemini", alias: "じぇみに"), DictionaryEntry(term: "Other")]
        XCTAssertEqual(DictionaryStore.speechRecognitionHints(from: duplicates, isJapanese: true, limit: 3), ["Gemini", "ジェミニ", "Other"])
    }

    func testReadingIndexPreservesExactRelaxedPriorityAndKanjiOption() {
        let entries = [DictionaryEntry(term: "Gemini", alias: "じぇみに"),
                       DictionaryEntry(term: "Exact", alias: "じえみに"),
                       DictionaryEntry(term: "Coffee", alias: "こーひー"),
                       DictionaryEntry(term: "齋藤", alias: "さいとう"),
                       DictionaryEntry(term: "First", alias: "ぎっとはぶ"),
                       DictionaryEntry(term: "Second", alias: "ぎっとはぶ")]
        for (input, expected) in [("ジェミニを使う", "Geminiを使う"), ("ジエミニを使う", "Exactを使う"),
                                  ("珈琲とコーヒー", "珈琲とCoffee"), ("さいとうさん", "齋藤さん"),
                                  ("ギットハブで作業", "Firstで作業"), ("ジェミニジエミニ", "ジェミニジエミニ")] {
            XCTAssertEqual(DictionaryStore.applyLocalReplacements(to: input, entries: entries), expected)
        }
        XCTAssertEqual(DictionaryStore.applyLocalReplacements(to: "斎藤に連絡", entries: entries, allowKanjiReadingMatch: true), "齋藤に連絡")
    }

    func testUnifiedScoringPrefersLongestAndExactReadingAndProtectsCompoundKanji() {
        // Item 16: Exact reading beats relaxed reading regardless of registration order
        let order1 = [
            DictionaryEntry(term: "Gemini", alias: "じぇみに"),
            DictionaryEntry(term: "ExactName", alias: "じえみに")
        ]
        let order2 = Array(order1.reversed())
        XCTAssertEqual(DictionaryStore.applyLocalReplacements(to: "ジエミニを使う", entries: order1), "ExactNameを使う")
        XCTAssertEqual(DictionaryStore.applyLocalReplacements(to: "ジエミニを使う", entries: order2), "ExactNameを使う")

        // Longest reading span wins even when shorter term appears first
        let bananaEntries = [
            DictionaryEntry(term: "Banana", alias: "ばなな"),
            DictionaryEntry(term: "Nano Banana", alias: "なのばなな")
        ]
        XCTAssertEqual(DictionaryStore.applyLocalReplacements(to: "ナノばななを使う", entries: bananaEntries), "Nano Bananaを使う")

        // Kanji reading replacement is opt-in (off by default) and respects compound kanji boundaries when enabled
        let kaishaEntries = [DictionaryEntry(term: "ACME", alias: "かいしゃ")]
        let sentence = "私は会社に行きます。会社員です。"
        XCTAssertEqual(DictionaryStore.applyLocalReplacements(to: sentence, entries: kaishaEntries), sentence)
        XCTAssertEqual(
            DictionaryStore.applyLocalReplacements(to: sentence, entries: kaishaEntries, allowKanjiReadingMatch: true),
            "私はACMEに行きます。会社員です。"
        )
    }

    func testAtomicSameSizeSameMtimeReplacementInvalidatesFingerprintAndCache() throws {
        let fileURL = tempDir.appendingPathComponent("dictionary.txt")
        let store = DictionaryStore(fileURL: fileURL, legacyMigrationURL: nil)
        let fixedDate = Date(timeIntervalSince1970: 1_765_700_000)

        try "Alpha\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: fileURL.path)
        XCTAssertEqual(try store.loadEntries().map(\.term), ["Alpha"])
        let fp1 = store.currentFileFingerprint()

        // Replace atomically with exact same byte length ("Bravo\n" == 6 bytes) and exact same mtime
        let tempReplacement = tempDir.appendingPathComponent("replacement.txt")
        try "Bravo\n".write(to: tempReplacement, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: tempReplacement.path)
        _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempReplacement)

        let fp2 = store.currentFileFingerprint()
        XCTAssertNotEqual(fp1, fp2)
        XCTAssertEqual(try store.loadEntries().map(\.term), ["Bravo"])
    }
}
