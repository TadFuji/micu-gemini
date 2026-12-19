// SPDX-License-Identifier: MIT
import Foundation
import XCTest
import MicuCore

final class DictatedRangeTests: XCTestCase {
    let original = "今日はタイプレスを使う"
    let edited = "今日はTypelessを使う"
    private func caret(_ index: Int) -> NSRange { NSRange(location: index, length: 0) }

    func testSelectedTextAndNonBMPPrefix() throws {
        let prefix = "🍏 ".utf16.count
        var span = try XCTUnwrap(DictatedRange(original: original, beforeCount: prefix + 6,
                                               selection: NSRange(location: prefix, length: 4)))
        let end = caret(prefix + original.utf16.count)
        XCTAssertEqual(span.range(count: prefix + 2 + original.utf16.count, selection: end),
                       NSRange(location: prefix, length: original.utf16.count))
        XCTAssertNil(span.observe(original, selection: end, elapsed: 0.1))
        XCTAssertTrue(span.confirmed)
        let cursor = caret(prefix + "今日はTypeless".utf16.count)
        XCTAssertNil(span.observe(edited, selection: cursor, elapsed: 1))
        XCTAssertNil(span.observe(edited, selection: cursor, elapsed: 2))
        XCTAssertEqual(span.observe(edited, selection: cursor, elapsed: 3), .init(term: "Typeless", alias: "タイプレス"))
        XCTAssertNil(span.observe(edited, selection: end, elapsed: 31))
        XCTAssertNil(span.observe(edited, selection: caret(prefix + 1), elapsed: 5))
        XCTAssertNil(span.range(count: 100, selection: cursor))
        XCTAssertNil(span.range(count: 10, selection: caret(0)))
        XCTAssertNil(span.range(count: 10, selection: NSRange(location: 6, length: 1)))
    }

    func testRetypeStandaloneWord() throws {
        var span = try XCTUnwrap(DictatedRange(original: "タイプレス", beforeCount: 2, selection: caret(1)))
        XCTAssertFalse(span.temporarilyEmpty(count: 2, selection: caret(1)))
        XCTAssertNil(span.observe("タイプレス", selection: caret(6), elapsed: 0.1))
        XCTAssertTrue(span.temporarilyEmpty(count: 2, selection: caret(1)))
        XCTAssertFalse(span.temporarilyEmpty(count: 2, selection: caret(0)))
        XCTAssertFalse(span.temporarilyEmpty(count: 1, selection: caret(1)))
        span.resetPending()
        XCTAssertNil(span.observe("Typeless", selection: caret(9), elapsed: 3))
        XCTAssertEqual(span.observe("Typeless", selection: caret(9), elapsed: 5), .init(term: "Typeless", alias: "タイプレス"))
    }

    func testMismatchTimeoutUndoAndMissingConfirmation() throws {
        var span = try XCTUnwrap(DictatedRange(original: original, beforeCount: 0, selection: caret(0)))
        let end = caret(original.utf16.count)
        XCTAssertNil(span.observe("今日はタイプミスを使う", selection: end, elapsed: 0.1))
        XCTAssertFalse(span.confirmed)
        XCTAssertNil(span.observe(original, selection: end, elapsed: 1.2))
        XCTAssertFalse(span.confirmed)
        XCTAssertNil(span.observe(original, selection: end, elapsed: 0.5))
        XCTAssertTrue(span.confirmed)
        XCTAssertNil(span.observe(edited, selection: end, elapsed: 1))
        XCTAssertNil(span.observe(original, selection: end, elapsed: 2))
        XCTAssertNil(span.observe(edited, selection: end, elapsed: 3))
        XCTAssertNil(DictatedRange(original: original, beforeCount: 1, selection: caret(NSNotFound)))
        XCTAssertNil(DictatedRange(original: original, beforeCount: 1, selection: .init(location: 1, length: Int.max)))
    }
}
