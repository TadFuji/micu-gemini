// SPDX-License-Identifier: MIT

import Foundation
import XCTest
@testable import MicuCore

final class AudioRecoveryTests: XCTestCase {
    func testRecoveryLifecycle() {
        var state = AudioRecovery()
        let first = Data([1]), second = Data([2])
        let time = Date(timeIntervalSince1970: 42)
        state.failed(data: first, mode: .normal, language: .japanese, attempt: .new, at: time)
        state.succeeded(attempt: .new)
        XCTAssertEqual(state.recording?.data, first)
        // An empty transcript performs no transition.
        XCTAssertEqual(state.recording?.recordedAt, time)
        state.failed(data: first, mode: .normal, language: .japanese, attempt: .retryToInput, at: Date())
        XCTAssertEqual(state.recording?.recordedAt, time)
        state.failed(data: second, mode: .english, language: .japanese, attempt: .new, at: Date(timeIntervalSince1970: 99))
        XCTAssertEqual(state.recording?.data, second)
        XCTAssertEqual(state.recording?.mode, .english)
        state.failed(data: second, mode: .english, language: .english, attempt: .retryToHistory, at: Date())
        XCTAssertEqual(state.recording?.recordedAt, Date(timeIntervalSince1970: 99))
        XCTAssertEqual(state.recording?.language, .japanese)
        XCTAssertEqual(state.recording?.modeDescription, "日本語 → 英語")
        state.succeeded(attempt: .retryToHistory)
        XCTAssertNil(state.recording)
        state.failed(data: first, mode: .normal, language: .japanese, attempt: .new, at: time)
        state.succeeded(attempt: .retryToInput)
        XCTAssertNil(state.recording)
        state.failed(data: first, mode: .normal, language: .japanese, attempt: .new, at: time)
        state.clear()
        XCTAssertNil(state.recording)
    }
}
