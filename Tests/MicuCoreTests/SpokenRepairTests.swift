// SPDX-License-Identifier: MIT
import XCTest
@testable import MicuCore

final class SpokenRepairTests: XCTestCase {
    func testRepairProfileOnlyWhenIntroductionEstablishesSameSubject() {
        let intro = "こんにちは。山田花子です。"
        let cases = [
            ("仙台市で生まれました。仙台市に住んでいます。新潟市で生まれました。", "仙台市に住んでいます。新潟市で生まれました。"),
            ("北海道函館市で生まれました北海道函館市に住んで。います。青森県。弘前市で生まれました。", "北海道函館市に住んでいます。青森県弘前市で生まれました。"),
            ("札幌市で生まれました、いや、今は札幌市に暮らしています。旭川市で生まれました。", "今は札幌市に暮らしています。旭川市で生まれました。")
        ]
        for (raw, expected) in cases {
            let actual = JapaneseFormatting.correctExplicitRepairs(intro + raw, protectedTerms: ["山田花子"])
            XCTAssertEqual(actual, intro + expected)
            XCTAssertEqual(JapaneseFormatting.correctExplicitRepairs(actual, protectedTerms: []), actual)
            XCTAssertEqual(JapaneseFormatting.correctExplicitRepairs(raw, protectedTerms: []), raw)
        }
        for raw in [
            "仙台市で生まれました。仙台市に住んでいます。新潟市で生まれましたか？",
            "仙台市で生まれました。仙台市に住んでいます。新潟市で生まれたわけではありません。",
            "仙台市で生まれました。仙台市に住んでいます。息子は新潟市で生まれました。",
            "富山県で生まれました。富山県に住んでいます。富山県高岡市で生まれました。",
            "仙台市で生まれました。東京に住んでいます。新潟市で生まれました。"
        ] {
            XCTAssertEqual(JapaneseFormatting.correctExplicitRepairs(intro + raw, protectedTerms: []), intro + raw)
        }
        let quoted = "『" + intro + cases[0].0 + "』"
        XCTAssertEqual(JapaneseFormatting.correctExplicitRepairs(quoted, protectedTerms: []), quoted)
        let locked = intro + cases[0].0
        XCTAssertEqual(JapaneseFormatting.correctExplicitRepairs(locked, protectedTerms: ["仙台市"]), locked)
    }

    func testBirthplacesAtDifferentAdministrativeLevelsMayBothBeTrue() {
        let intro = "こんにちは。山田です。"
        for facts in [
            "横浜市で生まれました。横浜市に住んでいます。神奈川県で生まれました。",
            "神奈川県で生まれました。神奈川県に住んでいます。横浜市で生まれました。",
            "横浜市で生まれました。横浜市に住んでいます。中区で生まれました。",
            "横浜市で生まれました。横浜市に住んでいます。山下町で生まれました。",
        ] {
            let input = intro + facts
            XCTAssertEqual(SpokenIntroduction.correctingBirthplace(input, protectedTerms: []), input)
            XCTAssertEqual(JapaneseFormatting.correctExplicitRepairs(input, protectedTerms: []), input)
        }
        let explicit = intro + "横浜市で生まれました、いや、横浜市に住んでいます。神奈川県で生まれました。"
        XCTAssertEqual(SpokenIntroduction.correctingBirthplace(explicit, protectedTerms: []),
                       intro + "横浜市に住んでいます。神奈川県で生まれました。")
    }

    func testIndependentRepairsAndCorrectionSwitch() async throws {
        let input = "佐々木です。予約は午後3時、いや午後4時半にします。鉛筆5本、用紙2枚。やっぱり鉛筆は3本にしてください。見積書は送らないでください。"
        let expected = "佐々木です。予約は午後4時半にします。鉛筆3本、用紙2枚でお願いします。見積書は送らないでください。"
        XCTAssertEqual(JapaneseFormatting.correctExplicitRepairs(input, protectedTerms: ["佐々木"]), expected)
        let actual = try await JapaneseFormatting.format(input, protectedTerms: ["佐々木"], using: nil)
        XCTAssertEqual(actual, expected)
        let disabled = try await JapaneseFormatting.format(input, protectedTerms: [], allowCorrections: false, using: nil)
        XCTAssertEqual(disabled, input)
    }
}
