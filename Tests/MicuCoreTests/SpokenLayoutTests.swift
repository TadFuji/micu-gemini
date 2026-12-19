// SPDX-License-Identifier: MIT
import XCTest
@testable import MicuCore

final class SpokenLayoutTests: XCTestCase {
    func testLayoutDescriptionIsNotDiscarded() {
        for text in ["読みやすくします。改行、必要です。", "説明です。新しい段落、必要でした。", "説明です。改行、必要ありません。"] {
            XCTAssertEqual(SpokenLayout.apply(text), text)
        }
        XCTAssertEqual(SpokenLayout.apply("挨拶です。改行、明日は休みです。"), "挨拶です。\n明日は休みです。")
    }
    func testExplicitLineAndParagraph() {
        XCTAssertEqual(SpokenLayout.apply("お世話になっております。改行、明日の会議の件です。"), "お世話になっております。\n明日の会議の件です。")
        XCTAssertEqual(SpokenLayout.apply("本日の予定です。新しい段落、資料を準備します。"), "本日の予定です。\n\n資料を準備します。")
        XCTAssertEqual(SpokenLayout.apply("1個です。改行、10個です。改行、以上です。"), "1個です。\n10個です。\n以上です。")
    }

    func testExplicitNumberedList() {
        XCTAssertEqual(SpokenLayout.apply("箇条書き、一つ目、牛乳、二つ目、卵、三つ目、パン。"), "・牛乳\n・卵\n・パン。")
        XCTAssertEqual(SpokenLayout.apply("箇条書き、1つ目、りんご10個、2つ目、卵を買います。"), "・りんご10個\n・卵を買います。")
    }

    func testConservativeNegativesAndProtectedTerms() {
        for input in ["牛乳、卵、パン。", "改行について説明します。", "ここで改行しないでください。", "文章です。改行、しないでください。", "文章です。改行、とは何ですか。", "「文章です。改行、次です。」", "箇条書きにしてください。牛乳、卵。"] {
            XCTAssertEqual(SpokenLayout.apply(input), input)
        }
        let input = "文章です。改行、次です。"
        XCTAssertEqual(SpokenLayout.apply(input, protectedTerms: ["改行"]), input)
        let list = "箇条書き、一つ目、牛乳、二つ目、卵。"
        XCTAssertEqual(SpokenLayout.apply(list, protectedTerms: ["箇条書き"]), list)
        XCTAssertEqual(SpokenLayout.apply(list, protectedTerms: ["牛乳"]), "・牛乳\n・卵。")
    }

    func testSpeechPunctuationVariations() {
        XCTAssertEqual(SpokenLayout.apply("本日の予定です。新しい段落資料を準備します。"), "本日の予定です。\n\n資料を準備します。")
        XCTAssertEqual(SpokenLayout.apply("箇条書き、 1つ目、牛乳、 2つ目、卵 3つ目、パン。"), "・牛乳\n・卵\n・パン。")
        XCTAssertEqual(SpokenLayout.apply("これは説明です。新しい段落の意味です。"), "これは説明です。新しい段落の意味です。")
    }

    func testSpokenNextLineAndOrdinalLimits() {
        XCTAssertEqual(SpokenLayout.apply("挨拶です。次の行明日の予定です。"), "挨拶です。\n明日の予定です。")
        XCTAssertEqual(SpokenLayout.apply("挨拶です。次の行へ明日の予定です。"), "挨拶です。\n明日の予定です。")
        for input in ["説明です。次の行を見てください。", "説明です。次の行で確認します。"] { XCTAssertEqual(SpokenLayout.apply(input), input) }
        let four = "箇条書き、 1つ目、牛乳、 2つ目、卵、 3つ目、パン、 4つ目、りんご。"
        XCTAssertEqual(SpokenLayout.apply(four), "・牛乳\n・卵\n・パン\n・りんご。")
        let ten = "箇条書き、" + (1...10).map { "\($0)つ目、項目\($0)" }.joined(separator: "、") + "。"
        XCTAssertEqual(SpokenLayout.apply(ten).split(separator: "\n").count, 10)
        let eleven = "箇条書き、" + (1...11).map { "\($0)つ目、項目\($0)" }.joined(separator: "、") + "。"
        XCTAssertEqual(SpokenLayout.apply(eleven), eleven)
        let skipped = "箇条書き、一つ目、牛乳、三つ目、卵。"
        XCTAssertEqual(SpokenLayout.apply(skipped), skipped)
        let ambiguous = "箇条書き、一つ目、牛乳、二つ目、卵 4つ目の話。"
        XCTAssertEqual(SpokenLayout.apply(ambiguous), ambiguous)
    }

    func testUndelimitedCommandsDoNotEatOrdinaryWords() {
        for input in ["会議が終わりました。次の行動は未定です。", "会議です。次の行程を決めます。", "会議です。次の行事を決めます。", "会議です。次の行先を決めます。", "会議です。次の行へ移動します。", "会議です。次の行へ進む。", "会議です。次の行。", "会議です。新しい段落から始めます。", "会議です。改行、。"] {
            XCTAssertEqual(SpokenLayout.apply(input), input)
        }
        XCTAssertEqual(SpokenLayout.apply("お世話になっております。次の行へ明日の会議の件です。"), "お世話になっております。\n明日の会議の件です。")
        XCTAssertEqual(SpokenLayout.apply("予定です。新しい段落資料を準備します。"), "予定です。\n\n資料を準備します。")
    }

    func testSentenceWithoutRecognizedPauseUsesWordBoundaries() {
        XCTAssertEqual(SpokenLayout.apply("こんにちは。次の行来週はお休みです。"), "こんにちは。\n来週はお休みです。")
        XCTAssertEqual(SpokenLayout.apply("お疲れ様です。新しい段落会議は午後3時です。"), "お疲れ様です。\n\n会議は午後3時です。")
        XCTAssertEqual(SpokenLayout.apply("以上です。次の行、ではまた。"), "以上です。\nではまた。")
        for text in ["練習です。次の行政手続きです。", "説明です。次の行為は禁止です。", "練習です。次の行から読みます。",
                     "手順です。新しい段落番号を追加します。", "手順です。次の行へ進んでください。", "手順です。次の行、   。"] {
            XCTAssertEqual(SpokenLayout.apply(text), text)
        }
    }

    func testIdempotent() {
        for text in ["文章です。改行、次です。", "箇条書き、一つ目、牛乳、二つ目、卵。"] {
            let once = SpokenLayout.apply(text)
            XCTAssertEqual(SpokenLayout.apply(once), once)
        }
    }
}
