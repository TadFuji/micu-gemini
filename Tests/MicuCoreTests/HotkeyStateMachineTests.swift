// SPDX-License-Identifier: MIT

import XCTest
@testable import MicuCore

final class HotkeyStateMachineTests: XCTestCase {
    func testNormalPressAndReleaseFinishesRecording() {
        var sm = HotkeyStateMachine(minRecordingSeconds: 0.35)
        let t0 = Date(timeIntervalSince1970: 1000)

        XCTAssertEqual(sm.handle(.triggerPressed(at: t0)), .startRecording(mode: .normal))
        XCTAssertTrue(sm.isRecording)
        XCTAssertEqual(sm.currentMode, .normal)

        XCTAssertEqual(sm.handle(.triggerPressed(at: t0.addingTimeInterval(0.1))), .none)

        let t1 = t0.addingTimeInterval(0.5)
        XCTAssertEqual(sm.handle(.triggerReleased(at: t1)), .finishRecording(mode: .normal))
        XCTAssertFalse(sm.isRecording)
        XCTAssertEqual(sm.currentMode, .normal)
    }

    func testEnglishModePressAndReleaseFinishesInEnglishMode() {
        var sm = HotkeyStateMachine(minRecordingSeconds: 0.35)
        let t0 = Date(timeIntervalSince1970: 1000)

        XCTAssertEqual(sm.handle(.triggerPressed(at: t0, mode: .english)), .startRecording(mode: .english))
        XCTAssertTrue(sm.isRecording)
        XCTAssertEqual(sm.currentMode, .english)

        XCTAssertEqual(sm.handle(.shiftPressedWhileRecording), .none)
        XCTAssertTrue(sm.isRecording)
        XCTAssertEqual(sm.currentMode, .english)

        XCTAssertEqual(sm.handle(.triggerReleased(at: t0.addingTimeInterval(0.6))), .finishRecording(mode: .english))
        XCTAssertFalse(sm.isRecording)
        XCTAssertEqual(sm.currentMode, .normal)
    }

    func testShiftPressedWhileRecordingSwitchesToEnglishMode() {
        var sm = HotkeyStateMachine(minRecordingSeconds: 0.35)
        let t0 = Date(timeIntervalSince1970: 1000)

        XCTAssertEqual(sm.handle(.triggerPressed(at: t0, mode: .normal)), .startRecording(mode: .normal))
        XCTAssertEqual(sm.handle(.shiftPressedWhileRecording), .switchMode(.english))
        XCTAssertEqual(sm.handle(.shiftPressedWhileRecording), .none)
        XCTAssertTrue(sm.isRecording)
        XCTAssertEqual(sm.currentMode, .english)
        XCTAssertEqual(sm.handle(.triggerReleased(at: t0.addingTimeInterval(1.5))), .finishRecording(mode: .english))
        XCTAssertFalse(sm.isRecording)
        XCTAssertEqual(sm.currentMode, .normal)
    }

    func testTooShortReleaseCancelsRecordingAndResetsMode() {
        var sm = HotkeyStateMachine(minRecordingSeconds: 0.35)
        let t0 = Date(timeIntervalSince1970: 1000)

        XCTAssertEqual(sm.handle(.triggerPressed(at: t0, mode: .english)), .startRecording(mode: .english))
        XCTAssertEqual(
            sm.handle(.triggerReleased(at: t0.addingTimeInterval(0.2))),
            .cancelRecording(reason: .tooShort)
        )
        XCTAssertFalse(sm.isRecording)
        XCTAssertEqual(sm.currentMode, .normal)
    }

    func testOtherKeyFocusLostAndEscapeCancelRecording() {
        var sm1 = HotkeyStateMachine(minRecordingSeconds: 0.35)
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(sm1.handle(.triggerPressed(at: t0)), .startRecording(mode: .normal))
        XCTAssertEqual(sm1.handle(.otherKeyPressed), .cancelRecording(reason: .chordedShortcut))
        XCTAssertFalse(sm1.isRecording)
        XCTAssertEqual(sm1.handle(.triggerReleased(at: t0.addingTimeInterval(0.6))), .none)

        var sm2 = HotkeyStateMachine(minRecordingSeconds: 0.35)
        XCTAssertEqual(sm2.handle(.triggerPressed(at: t0)), .startRecording(mode: .normal))
        XCTAssertEqual(sm2.handle(.escapePressed), .cancelRecording(reason: .userCancelled))
        XCTAssertFalse(sm2.isRecording)

        var sm3 = HotkeyStateMachine(minRecordingSeconds: 0.35)
        XCTAssertEqual(sm3.handle(.triggerPressed(at: t0)), .startRecording(mode: .normal))
        XCTAssertNotNil(sm3.currentRecordingDuration(at: t0.addingTimeInterval(2.0)))
        XCTAssertEqual(sm3.handle(.focusLost), .cancelRecording(reason: .focusLost))
        XCTAssertFalse(sm3.isRecording)
        XCTAssertNil(sm3.currentRecordingDuration(at: t0.addingTimeInterval(3.0)))
    }

    func testResetClearsRecordingStateAndLateShiftStaysSticky() {
        var sm = HotkeyStateMachine(minRecordingSeconds: 0.35)
        let t0 = Date(timeIntervalSince1970: 1000)

        XCTAssertEqual(sm.handle(.triggerPressed(at: t0, mode: .normal)), .startRecording(mode: .normal))
        XCTAssertEqual(sm.handle(.shiftPressedWhileRecording), .switchMode(.english))
        XCTAssertEqual(sm.handle(.shiftPressedWhileRecording), .none)
        XCTAssertEqual(sm.handle(.triggerReleased(at: t0.addingTimeInterval(0.8))), .finishRecording(mode: .english))
        XCTAssertFalse(sm.isRecording)
        XCTAssertEqual(sm.currentMode, .normal)

        XCTAssertEqual(sm.handle(.triggerPressed(at: t0, mode: .english)), .startRecording(mode: .english))
        sm.reset()
        XCTAssertFalse(sm.isRecording)
        XCTAssertEqual(sm.currentMode, .normal)
        XCTAssertEqual(sm.handle(.triggerReleased(at: t0.addingTimeInterval(1.0))), .none)
    }

    func testSetupHoldShowsHintOnlyOnceWithoutRecording() {
        var sm = HotkeyStateMachine()
        let t = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertEqual(sm.handle(.triggerPressed(at: t, guidance: "API key")), .none)
        XCTAssertTrue(sm.isCheckingHold)
        XCTAssertFalse(sm.isRecording)
        XCTAssertNil(sm.currentRecordingDuration(at: t))
        XCTAssertEqual(sm.handle(.triggerHeld(at: t.addingTimeInterval(0.34))), .none)
        XCTAssertEqual(sm.handle(.triggerHeld(at: t.addingTimeInterval(0.35))), .showGuidance("API key"))
        XCTAssertFalse(sm.isCheckingHold)
        XCTAssertEqual(sm.handle(.triggerHeld(at: t.addingTimeInterval(0.6))), .none)
        XCTAssertEqual(sm.handle(.triggerReleased(at: t.addingTimeInterval(1))), .none)
        XCTAssertFalse(sm.isRecording)
    }

    func testSetupHoldSuppressedOnTapShortcutOrFocusLoss() {
        var sm = HotkeyStateMachine()
        let t = Date(timeIntervalSinceReferenceDate: 0)
        for interruption: HotkeyEvent in [.triggerReleased(at: t.addingTimeInterval(0.2)),
                                         .otherKeyPressed, .focusLost, .escapePressed] {
            XCTAssertEqual(sm.handle(.triggerPressed(at: t, guidance: "settings")), .none)
            XCTAssertEqual(sm.handle(interruption), .none)
            XCTAssertFalse(sm.isCheckingHold)
            XCTAssertEqual(sm.handle(.triggerHeld(at: t.addingTimeInterval(0.5))), .none)
            XCTAssertEqual(sm.handle(.triggerReleased(at: t.addingTimeInterval(1))), .none)
        }
    }

    func testSetupReleaseCrossingThresholdShowsHintAndDoesNotSend() {
        var sm = HotkeyStateMachine()
        let t = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertEqual(sm.handle(.triggerPressed(at: t, mode: .english, guidance: "settings")), .none)
        XCTAssertEqual(sm.handle(.shiftPressedWhileRecording), .none)
        XCTAssertEqual(sm.handle(.triggerPressed(at: t)), .none)
        XCTAssertEqual(sm.handle(.triggerReleased(at: t.addingTimeInterval(0.36))), .showGuidance("settings"))
        XCTAssertFalse(sm.isRecording)
        XCTAssertFalse(sm.isCheckingHold)
    }

    func testSetupChangeClearsPendingHintAndNextPressRecordsImmediately() {
        var sm = HotkeyStateMachine()
        let t = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertEqual(sm.handle(.triggerPressed(at: t, guidance: "key missing")), .none)
        sm.reset()
        XCTAssertEqual(sm.handle(.triggerReleased(at: t.addingTimeInterval(0.5))), .none)
        XCTAssertEqual(sm.handle(.triggerPressed(at: t.addingTimeInterval(1))), .startRecording(mode: .normal))
        XCTAssertEqual(sm.handle(.triggerReleased(at: t.addingTimeInterval(2))), .finishRecording(mode: .normal))
    }
}
