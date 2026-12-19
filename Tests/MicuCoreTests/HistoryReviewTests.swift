// SPDX-License-Identifier: MIT
import XCTest
@testable import MicuCore

final class HistoryReviewTests: XCTestCase {
    func testEditsAreLocalAndCombinedInSpeakingOrder() {
        var state = HistoryReview()
        let a = HistoryItem(rawText: "えーと、最初。", finalText: "最初。")
        let b = HistoryItem(rawText: "次。", finalText: "次。")
        state.append(a)
        state.append(b)
        XCTAssertEqual(state.selectedID, a.id)
        state.select(b.id)
        state.edit("先頭。", for: a.id)
        state.check(b.id, true)
        state.check(a.id, true)
        XCTAssertEqual(state.selectedID, b.id)
        XCTAssertEqual(state.combined, "先頭。\n次。")
        XCTAssertEqual(state.items, [b, a])
        state.edit(a.finalText, for: a.id)
        XCTAssertFalse(state.isEdited(a.id))
        state.edit(" \n", for: b.id)
        XCTAssertEqual(state.checked, [a.id])
        state.uncheckAll()
        XCTAssertEqual(state.combined, "")
    }

    func testSearchIncludesRawDeliveredAndDraft() {
        var state = HistoryReview()
        let a = HistoryItem(rawText: "タイプレス", finalText: "Typeless")
        let b = HistoryItem(rawText: "違う", finalText: "別の文章")
        state.append(a)
        state.append(b)
        state.select(b.id)
        state.check(b.id, true)
        state.edit("編集済み", for: a.id)
        for query in ["たいぷれす", "ﾀｲﾌﾟﾚｽ", " ＴＹＰＥＬＥＳＳ ", "編集"] {
            state.search(query)
            XCTAssertEqual(state.matching, [a])
            XCTAssertEqual(state.selectedID, a.id)
            XCTAssertTrue(state.checked.isEmpty)
        }
        state.search("該当なし")
        XCTAssertNil(state.selectedID)
        XCTAssertTrue(state.matching.isEmpty)
        state.search("")
        XCTAssertEqual(state.selectedID, b.id)
    }

    func testEditingAwaySearchTermDoesNotLoseFocusOrLeaveHiddenChecks() {
        var state = HistoryReview()
        let a = HistoryItem(rawText: "りんご", finalText: "りんご")
        let b = HistoryItem(rawText: "バナナ", finalText: "バナナ")
        state.append(a)
        state.append(b)
        state.edit("バナナ", for: a.id)
        state.search("バナナ")
        state.check(a.id, true)
        state.edit("いちご", for: a.id)
        XCTAssertEqual(state.selectedID, a.id)
        XCTAssertTrue(state.matching.contains(a))
        state.select(b.id)
        XCTAssertEqual(state.matching, [b])
        XCTAssertTrue(state.checked.isEmpty)
        XCTAssertEqual(state.combined, "")
    }

    func testEvictionAndClearDiscardAllDrafts() {
        var state = HistoryReview()
        let a = HistoryItem(rawText: "テスト", finalText: "テスト")
        state.append(a)
        state.edit("覚えない", for: a.id)
        state.check(a.id, true)
        for i in 1...10 { state.append(HistoryItem(rawText: "\(i)", finalText: "\(i)")) }
        XCTAssertEqual(state.items.count, 10)
        XCTAssertEqual(state.selectedID, state.items.first?.id)
        XCTAssertTrue(state.checked.isEmpty)
        state.edit("遅延", for: a.id)
        XCTAssertEqual(state.draft(for: a.id), "")
        state.search("10")
        let last = state.items[0].id
        state.edit("10件", for: last)
        state.check(last, true)
        state.clear()
        XCTAssertTrue(state.query.isEmpty && state.items.isEmpty && state.checked.isEmpty)
        XCTAssertNil(state.selectedID)
        XCTAssertEqual(state.draft(for: last), "")
    }

    func testOnlySingleSpellingCorrectionInNormalModeCanBeLearned() {
        var state = HistoryReview()
        for mode in [DictationMode.normal, .english] {
            let item = HistoryItem(rawText: "えー、今日はタイプレスを使う。", finalText: "今日はタイプレスを使う。", mode: mode)
            state.append(item)
            state.edit("今日はTypelessを使う。", for: item.id)
            XCTAssertEqual(state.candidate(for: item.id), mode == .normal ? DictionaryEntry(term: "Typeless", alias: "タイプレス") : nil)
            state.edit("明日はTypelessを使う。", for: item.id)
            XCTAssertNil(state.candidate(for: item.id))
        }
    }
}
