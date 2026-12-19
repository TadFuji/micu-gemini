// SPDX-License-Identifier: MIT

import AppKit
import XCTest
@testable import MicuCore

final class FocusAndClipboardTests: XCTestCase {
    func testFocusPolicyRejectsSameAppDifferentRoleWindowOrNilContext() {
        let initialField = FocusSnapshot(
            appPID: 100,
            windowToken: 10,
            windowTitle: "Slack - General",
            elementToken: 20,
            elementRole: "AXTextField",
            elementSubrole: nil,
            elementIdentifier: nil,
            isEditable: true,
            hasAccessibility: true
        )

        // Same app & window title, moved from single-line field to multi-line text area with nil identifiers -> .moved
        let movedArea = FocusSnapshot(
            appPID: 100,
            windowToken: 10,
            windowTitle: "Slack - General",
            elementToken: 21,
            elementRole: "AXTextArea",
            elementSubrole: nil,
            elementIdentifier: nil,
            isEditable: true,
            hasAccessibility: true
        )
        XCTAssertEqual(FocusPolicy.evaluate(initial: initialField, current: movedArea), .moved)

        // Same role & window title, different windowToken -> .moved
        let sameTitleDifferentWindow = FocusSnapshot(
            appPID: 100,
            windowToken: 11,
            windowTitle: "Slack - General",
            elementToken: 20,
            elementRole: "AXTextField",
            isEditable: true,
            hasAccessibility: true
        )
        XCTAssertEqual(FocusPolicy.evaluate(initial: initialField, current: sameTitleDifferentWindow), .moved)

        // Explicit CFEqual false overrides matching snapshot metadata -> .moved
        XCTAssertEqual(
            FocusPolicy.evaluate(
                initial: initialField,
                current: initialField,
                windowElementsEqual: true,
                focusedElementsEqual: false
            ),
            .moved
        )

        // Non-editable target -> .notEditable
        let buttonTarget = FocusSnapshot(
            appPID: 100,
            windowToken: 10,
            windowTitle: "Slack - General",
            elementToken: 22,
            elementRole: "AXButton",
            isEditable: false,
            hasAccessibility: true
        )
        XCTAssertEqual(FocusPolicy.evaluate(initial: initialField, current: buttonTarget), .notEditable)

        // Missing initial or current focus -> .uncertain
        XCTAssertEqual(FocusPolicy.evaluate(initial: nil, current: initialField), .uncertain)
        XCTAssertEqual(FocusPolicy.evaluate(initial: initialField, current: nil), .uncertain)

        // Identical editable element -> .allow
        XCTAssertEqual(
            FocusPolicy.evaluate(
                initial: initialField,
                current: initialField,
                windowElementsEqual: true,
                focusedElementsEqual: true
            ),
            .allow
        )
    }

    func testClipboardSnapshotterHandlesEmptyMultiTypeOversizedConcealedAndPromisePayloads() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        // 1. Empty pasteboard -> .clearIfEmpty
        pasteboard.clearContents()
        XCTAssertEqual(
            ClipboardSnapshotter.determineRestorePlan(from: pasteboard, restoreClipboard: true),
            .clearIfEmpty
        )
        XCTAssertEqual(
            ClipboardSnapshotter.determineRestorePlan(from: pasteboard, restoreClipboard: false),
            .notRequested
        )

        // 2. Normal multi-type payload -> .restore preserves all representations
        let normalItem = NSPasteboardItem()
        normalItem.setString("Hello Clipboard", forType: .string)
        normalItem.setData(Data("<b>Hello</b>".utf8), forType: .html)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([normalItem]))

        let normalPlan = ClipboardSnapshotter.determineRestorePlan(from: pasteboard, restoreClipboard: true)
        guard case .restore(let snapshot) = normalPlan else {
            return XCTFail("Expected .restore for normal multi-type item, got \(normalPlan)")
        }

        // Overwrite then restore -> both string and HTML come back intact
        XCTAssertNotNil(ClipboardSnapshotter.writeCurrentHostOnlyString("Dictated", to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "Dictated")
        ClipboardSnapshotter.applyRestorePlan(normalPlan, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "Hello Clipboard")
        XCTAssertEqual(pasteboard.data(forType: .html), Data("<b>Hello</b>".utf8))
        XCTAssertEqual(snapshot.items.count, 1)

        // 3. Oversized (> 5 MiB) item -> .cannotRestore (caller keeps original untouched)
        let bigData = Data(repeating: 0x41, count: ClipboardSnapshotter.maxSnapshotBytes + 128)
        let bigItem = NSPasteboardItem()
        bigItem.setData(bigData, forType: .png)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([bigItem]))
        XCTAssertEqual(
            ClipboardSnapshotter.determineRestorePlan(from: pasteboard, restoreClipboard: true),
            .cannotRestore
        )
        XCTAssertEqual(pasteboard.data(forType: .png)?.count, bigData.count)

        // 4. Concealed / 1Password / promise types -> .cannotRestore
        let concealedItem = NSPasteboardItem()
        concealedItem.setString("s3cr3t-pw", forType: .string)
        concealedItem.setData(Data(), forType: ClipboardSnapshotter.concealedType)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([concealedItem]))
        XCTAssertEqual(
            ClipboardSnapshotter.determineRestorePlan(from: pasteboard, restoreClipboard: true),
            .cannotRestore
        )

        let promiseItem = NSPasteboardItem()
        promiseItem.setString("file.txt", forType: .string)
        promiseItem.setData(Data("promise".utf8), forType: NSPasteboard.PasteboardType("com.apple.NSFilePromiseContents"))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([promiseItem]))
        XCTAssertEqual(
            ClipboardSnapshotter.determineRestorePlan(from: pasteboard, restoreClipboard: true),
            .cannotRestore
        )
    }
}
