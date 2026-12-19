// SPDX-License-Identifier: MIT
import AppKit
import MicuInputBridge
import XCTest

final class PaletteInsertionTests: XCTestCase {
    @MainActor func testMissingMarkedRangeIsNotAComposition() {
        XCTAssertFalse(PaletteInsertion.hasComposition(NSRange(location: NSNotFound, length: NSNotFound)))
        XCTAssertFalse(PaletteInsertion.hasComposition(NSRange(location: 0, length: 0)))
        XCTAssertTrue(PaletteInsertion.hasComposition(NSRange(location: 0, length: 4)))
    }

    @MainActor func testJapaneseAndMultilineInsertAtCaretAndReplaceSelection() {
        _ = NSApplication.shared
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 350, height: 120))
        view.isRichText = false
        view.string = "前後"
        view.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertTrue(PaletteInsertion.insert("日本語。\nHello!", into: view))
        XCTAssertEqual(view.string, "前日本語。\nHello!後")
        view.setSelectedRange(NSRange(location: 1, length: 3))
        XCTAssertTrue(PaletteInsertion.insert("おはよう", into: view))
        XCTAssertEqual(view.string, "前おはよう。\nHello!後")
    }

    @MainActor func testUnknownClientAndEmptyTextAreRejected() {
        XCTAssertFalse(PaletteInsertion.insert("音声", into: NSObject()))
        XCTAssertFalse(PaletteInsertion.insert("", into: NSObject()))
    }
}
