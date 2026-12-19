// SPDX-License-Identifier: MIT

import XCTest
@testable import MicuCore

final class JapaneseCorrectionsTests: XCTestCase {
    private func format(
        _ text: String, terms: [String] = [], enabled: Bool = true, proposal: String? = nil
    ) async throws -> String {
        try await JapaneseFormatting.format(
            text, protectedTerms: terms, allowCorrections: enabled, using: proposal.map(Proposal.init)
        )
    }

    func testContextualRepairsWithoutModel() async throws {
        for (raw, expected) in [
            ("音声認識の制度を上げたいです", "音声認識の精度を上げたいです"),
            ("資料をメールに天ぷしてください。", "資料をメールに添付してください。"),
            ("先ほどのメールに変身しました。", "先ほどのメールに返信しました。"),
            ("会議の日程を調製してください", "会議の日程を調整してください"),
            ("この文章を読みやすく成形してください。", "この文章を読みやすく整形してください。"),
            ("段落の行末に開業を追加します。", "段落の行末に改行を追加します。"),
            ("この文章のご自脱字を修正してください。それから開業もお願いします。",
             "この文章の誤字脱字を修正してください。\nそれから改行もお願いします。"),
            ("請求書の見額は 36,000円のままです。", "請求書の金額は36,000円のままです。"),
            ("資料を明日までによくってください", "資料を明日までに送ってください"),
            ("前後の分脈を確認する", "前後の文脈を確認する"),
            ("開始時間を午後 3時に偏光してください", "開始時間を午後3時に変更してください"),
            ("会議室の温度を図ってください。", "会議室の温度を測ってください。"),
            ("期限を守る必用があります。", "期限を守る必要があります。"),
            ("機器の導入を見当します。", "機器の導入を検討します。"),
            ("書類の提出機嫌は今週の金曜日です。", "書類の提出期限は今週の金曜日です。"),
            ("申請書に署名して辺送してください", "申請書に署名して返送してください")
        ] {
            let result = try await format(raw)
            XCTAssertEqual(result, expected, raw)
            let repeated = try await format(result)
            XCTAssertEqual(repeated, expected, "second pass")
        }
    }

    func testLegitimateHomophonesAndEmphasisArePreserved() async throws {
        for text in [
            "海外書籍の翻訳制度を改善する。", "新しい制度を確認してください。", "天賦の才能があります。",
            "会社紹介の本文に開業を追加してください。", "『誤字脱字』を確認しました。次に、開業もお願いします。",
            "受付の機嫌が悪い日でした。", "解決を図ってください。", "見当がつかないです。",
            "薬を調製してください。", "樹脂を成形してください。", "猫に変身します。", "電源に接続します。",
            "あのドキドキを忘れない。", "ハラハラを楽しむ。", "私が私がと手を挙げる。", "一人一人を大切に。",
            "彼は構成を確認した。それからの人生は順調だった。"
        ] {
            let result = try await format(text)
            XCTAssertEqual(result.replacingOccurrences(of: "\n", with: ""), text)
        }
    }

    func testLocalSentenceBoundariesAndTopicTransitions() async throws {
        let input = "いつもお世話になっております資料をお送りしますご確認くださいそれから来週の予定を教えてください"
        let output = try await format(input)
        XCTAssertEqual(output, "いつもお世話になっております。資料をお送りします。ご確認ください。\nそれから来週の予定を教えてください。")
        let query = try await format("会議は午後 3時 30分からですか ？")
        XCTAssertEqual(query, "会議は午後3時30分からですか？")
        let quoted = "「次は受付です次に会場です」と言いました。それからの人生が変わりました。"
        let unchanged = try await format(quoted)
        XCTAssertEqual(unchanged, quoted)
    }

    func testExplicitWeekdayRepairButNoGuessAboutNumbersDatesOrNegations() async throws {
        let repaired = try await format("会議は火曜日、いや、水曜日の午前 10時からです。")
        XCTAssertEqual(repaired, "会議は水曜日の午前10時からです。")
        let weekday = try await format("来週の火曜じゃなくて金曜でお願いします。")
        XCTAssertEqual(weekday, "来週の金曜でお願いします。")
        for text in [
            "12月1日の火曜、いや水曜です。", "12月1日は火曜、いや水曜です。", "三月十日は火曜いや水曜です。",
            "会議は火曜日いや水曜日ではありません。", "会議は火曜、いや水曜かもしれません。",
            "午後3時いや午後4時からです。", "参加費は300円いや400円です。", "佐藤さんいや鈴木さんに伝えて。"
        ] {
            let output = try await format(text)
            XCTAssertEqual(output, text)
        }
    }

    func testOnlyExplicitObjectRestartsAreCollapsed() async throws {
        for text in ["会議の資料を、資料を共有してください。", "会議の資料資料を共有してください。"] {
            let output = try await format(text)
            XCTAssertEqual(output, "会議の資料を共有してください。")
        }
    }

    func testProtectsQuotesDictionaryAndOffsetsAfterDifferentLengthEdits() async throws {
        let raw = "🎤文章のご自脱字を直す。「文章を成形する」“資料を天賦する”\u{60}音声認識の制度を上げる\u{60}。メールに変身します。日程を調製する。"
        let result = try await format(raw, terms: ["変身"])
        XCTAssertEqual(result, "🎤文章の誤字脱字を直す。「文章を成形する」“資料を天賦する”\u{60}音声認識の制度を上げる\u{60}。メールに変身します。日程を調整する。")
    }

    func testOnDeviceVerbProposalRequiresReadingAndImmediateContext() async throws {
        let input = "🔊会議の予定を偏光してください"
        let proposal = "🔊会議の予定を変更してください。"
        let corrected = try await format(input, proposal: proposal)
        XCTAssertEqual(corrected, proposal)
        let guarded = try await format(input, terms: ["偏光"], proposal: proposal)
        XCTAssertEqual(guarded, input)
        let off = try await format(input, enabled: false, proposal: proposal)
        XCTAssertEqual(off, input)
        for (text, guess) in [
            ("予定を確認してください", "予定を変更してください"),
            ("光の向きを偏光してください", "光の向きを変更してください"),
            ("書類を届けた後、警官に変装します", "書類を届けた後、警官に返送します"),
            ("メールを確認したら、主人公が猫に変身します", "メールを確認したら、主人公が猫に返信します"),
            ("会議の予定を偏光しないでください", "会議の予定を変更してください"),
            ("会議の予定を偏光しかできない", "会議の予定を変更しかできない")
        ] {
            let output = try await format(text, proposal: guess)
            XCTAssertEqual(output, text, guess)
        }
    }

    func testUnlistedCompoundsRequireTheSameReadingAndAnAction() async throws {
        let input = "納品前に原稿の校成をお願いします。"
        let corrected = "納品前に原稿の校正をお願いします。"
        let output = try await format(input, proposal: corrected)
        XCTAssertEqual(output, corrected)
        for (text, guess) in [
            (input, "納品前に原稿の校閲をお願いします。"),
            (input, "納品前に原稿の確認をお願いします。"),
            ("校成さんに原稿を渡します。", "校正さんに原稿を渡します。"),
            ("「原稿の校成をお願いします」と書いて。", "「原稿の校正をお願いします」と書いて。"),
            ("サイトの構成をお願いします。", "サイトの校正をお願いします。"),
            ("納品前に原稿の校成をお願いします。", "納品前に原稿の校正をお願いしません。")
        ] {
            let rejected = try await format(text, proposal: guess)
            XCTAssertEqual(rejected, text, guess)
        }
    }

    func testRejectsMeaningChangingPunctuationAndUnsafeRewrite() async throws {
        for (raw, model) in [
            ("明日の会議には参加しません", "明日の会議には参加し。ません"),
            ("明日は出席しません", "明日は出席しま、せん"),
            ("今日は提出しないでください", "今日は提出し、ないでください"),
            ("この資料は必要ですが送らないでください", "この資料は必要です。が送らないでください"),
            ("ここではきものをぬいでください", "ここで、はきものをぬいでください"),
            ("ここではきものをぬいでください", "ここでは、きものをぬいでください"),
            ("集合は午後3時いや午後4時です", "集合は午後3時です。"),
            ("今日は晴れです明日は雨です", "今日は晴れです。明日は雪です。")
        ] {
            let output = try await format(raw, proposal: model)
            XCTAssertEqual(output, raw, model)
        }
    }

    func testDisabledCorrectionsKeepLocalFormattingAndPunctuation() async throws {
        let raw = "明日は明日は 9時に資料を天賦します"
        let polished = "明日は9時に資料を天賦します。"
        let output = try await format(raw, enabled: false, proposal: polished)
        XCTAssertEqual(output, polished)
        let weekday = try await format("会議は火曜いや水曜です。", enabled: false)
        XCTAssertEqual(weekday, "会議は火曜いや水曜です。")
    }

    func testOnlyLocalRepairsSurviveAnUnsafeProposal() async throws {
        let output = try await format("見積書の見額は 36,000円です。", proposal: "見積書の金額は35,000円です。")
        XCTAssertEqual(output, "見積書の金額は36,000円です。")
    }
}

private struct Proposal: TextPolishing {
    let output: String
    func polishJapanese(text: String, allowCorrections: Bool) async throws -> String { output }
    func polishEnglish(text: String, entries: [DictionaryEntry]) async throws -> String { XCTFail(); return "" }
    func translateToEnglish(text: String, entries: [DictionaryEntry]) async throws -> String { XCTFail(); return "" }
}
