import XCTest
@testable import MicuCore

final class ExplicitValueCorrectionTests: XCTestCase {
    func testOnlyDiscardIdenticalRepeatedHourBeforeExplicitRepair() {
        let input = "開始は午後 3 3時いやえとね。午後 4時半で。お願いします。"
        XCTAssertEqual(ExplicitValueCorrection.apply(input, protectedTerms: []), "開始は午後4時半でお願いします。")
        for value in ["開始は午後 3 3時です。", "開始は午後 3 4時いや午後 5時でお願いします。",
                      "開始は午後 3時いや午後 4 4時半でお願いします。", "開始は午後 3 3時いや午後 5時にしないでください。"] {
            XCTAssertEqual(ExplicitValueCorrection.apply(value, protectedTerms: []), value)
        }
    }

    func testInterjectionsBetweenCompleteTimes() {
        for marker in ["いやえとね。", "、いや、えーとね、", "いやね。", "いやと", "。いや、えっと、"] {
            let input = "明日の予約ですが、開始は午後 3時" + marker + "午後 4時半で。お願いします。場所は同じです。"
            let actual = ExplicitValueCorrection.apply(input, protectedTerms: [])
            XCTAssertEqual(actual, "明日の予約ですが、開始は午後4時半でお願いします。場所は同じです。")
            XCTAssertEqual(ExplicitValueCorrection.apply(input, protectedTerms: ["午後 3時"]), input)
        }
        for input in [
            "「予約は午後3時いやえとね。午後4時半で。お願いします。」",
            "開始は午後3時いやね。4時半でお願いします。", "開始は3時いやえとね。4時にしないでください。",
            "予約は3時。いや、明日は4時でお願いします。", "開始は3時。終了は4時でお願いします。",
            "予約は午後3時いやえとね。\n午後4時半でお願いします。", "時間は3時いや4時半でお願いしますか？"
        ] {
            XCTAssertEqual(ExplicitValueCorrection.apply(input, protectedTerms: []), input)
        }
    }

    func testPastAndContrastStatementsAreNotMergedWithNewRequests() {
        for input in [
            "前回は3時。やっぱり4時でお願いします。",
            "去年の開始は午後3時。いや、午後4時でお願いします。",
            "先日の予約は3時。やっぱり4時にします。",
            "以前は3時いや4時に変更してください。",
            "一方、前者は3時。やっぱり4時でお願いします。",
            "一方、開始は3時。やっぱり4時でお願いします。",
            "前回は、開始は3時。やっぱり4時でお願いします。",
            "比較対象の開始は3時。やっぱり4時でお願いします。",
        ] {
            XCTAssertEqual(ExplicitValueCorrection.apply(input, protectedTerms: []), input)
        }
        let input = "今回の予約は3時。やっぱり4時でお願いします。"
        XCTAssertEqual(ExplicitValueCorrection.apply(input, protectedTerms: []), "今回の予約は4時でお願いします。")
    }

    func testExplicitValuesAndPreservation() {
        let cases = [
            ("こんにちは。現在 42歳じゃなかった現在 43歳です。", "こんにちは。現在43歳です。"),
            ("会議は午後 3時いや午後 4時でお願いします。", "会議は午後4時でお願いします。"),
            ("僕は現在３１才じゃなかった。現在 ３２ 才です。", "僕は現在３２才です。"),
            ("私は42歳ではなくて43歳です。集合は17時、いや、17時 30分にします。", "私は43歳です。集合は17時30分にします。"),
            ("来週ですが、開始は午後3時、いや、午後4時半でお願いします。", "来週ですが、開始は午後4時半でお願いします。"),
            ("時間は午後3時いや4時でお願いします。", "時間は午後3時いや4時でお願いします。"),
            ("開始は3時いや25時にします。", "開始は3時いや25時にします。"),
            ("父は42歳じゃなかった。現在私は43歳です。", "父は42歳じゃなかった。現在私は43歳です。"),
            ("今は19歳じゃなくて20歳ですか？", "今は19歳じゃなくて20歳ですか？"),
            ("友人は42歳、私は43歳です。", "友人は42歳、私は43歳です。"),
            ("42歳じゃなかったかもしれない。", "42歳じゃなかったかもしれない。"),
            ("会議は3時か4時でお願いします。", "会議は3時か4時でお願いします。"),
            ("会議は3時いや4時にしないでください。", "会議は3時いや4時にしないでください。"),
            ("「現在42歳じゃなかった現在43歳です。」", "「現在42歳じゃなかった現在43歳です。」"),
            ("現在42歳いや43歳いや44歳です。", "現在42歳いや43歳いや44歳です。"),
            ("会議は3時いや4時です。面談は5時いや6時です。", "会議は3時いや4時です。面談は5時いや6時です。")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(ExplicitValueCorrection.apply(input, protectedTerms: []), expected, input)
        }
        let text = "現在42歳いや43歳です。"
        XCTAssertEqual(ExplicitValueCorrection.apply(text, protectedTerms: ["42歳"]), text)
    }
}
