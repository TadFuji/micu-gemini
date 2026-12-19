// SPDX-License-Identifier: MIT

import Foundation

/// Input events fed into ``HotkeyStateMachine`` from global keyboard monitoring.
public enum HotkeyEvent: Sendable, Equatable {
    /// Configured push-to-talk trigger key was pressed down.
    case triggerPressed(at: Date, mode: DictationMode = .normal, guidance: String? = nil)
    /// Check a setup-only hold without opening the microphone.
    case triggerHeld(at: Date)
    /// Shift key was pressed while recording in normal mode to upgrade to English mode.
    case shiftPressedWhileRecording
    /// Configured push-to-talk trigger key was released.
    case triggerReleased(at: Date)
    /// Another non-modifier key was pressed, indicating a chorded system/app shortcut.
    case otherKeyPressed
    /// Active app focus changed, screen locked, or Mac went to sleep.
    case focusLost
    /// Escape key was pressed to abort an active recording.
    case escapePressed
}

/// Reason a recording session was cancelled instead of transcribed.
public enum CancelReason: Sendable, Equatable {
    /// User pressed another key while holding the trigger key (e.g., `⌘+C`).
    case chordedShortcut
    /// Active application changed, screen locked, or system slept during recording.
    case focusLost
    /// User explicitly pressed Escape while recording.
    case userCancelled
    /// Trigger key was held for less than `minRecordingSeconds`.
    case tooShort
}

/// State transition output produced by ``HotkeyStateMachine/handle(_:)``.
public enum HotkeyAction: Sendable, Equatable {
    case none
    case showGuidance(String)
    case startRecording(mode: DictationMode)
    case switchMode(DictationMode)
    case finishRecording(mode: DictationMode)
    case cancelRecording(reason: CancelReason)
}

/// Pure, deterministic state machine governing push-to-talk hotkey transitions.
public struct HotkeyStateMachine: Sendable {
    public private(set) var isRecording: Bool = false
    public private(set) var currentMode: DictationMode = .normal
    private var startedAt: Date?
    private var pendingGuidance: String?
    public var isCheckingHold: Bool { pendingGuidance != nil }
    public let minRecordingSeconds: TimeInterval

    /// Creates a hotkey state machine with the specified minimum hold threshold.
    public init(minRecordingSeconds: TimeInterval = 0.35) {
        self.minRecordingSeconds = minRecordingSeconds
    }

    /// Processes an incoming hotkey or lifecycle event and returns the resulting recording action.
    public mutating func handle(_ event: HotkeyEvent) -> HotkeyAction {
        if let message = pendingGuidance, let start = startedAt {
            switch event {
            case .triggerHeld(let date) where date.timeIntervalSince(start) >= minRecordingSeconds,
                 .triggerReleased(let date) where date.timeIntervalSince(start) >= minRecordingSeconds:
                reset()
                return .showGuidance(message)
            case .triggerReleased, .otherKeyPressed, .focusLost, .escapePressed:
                reset()
            default:
                break
            }
            return .none
        }

        switch event {
        case .triggerHeld:
            return .none
        case .triggerPressed(let date, let mode, let guidance):
            guard !isRecording else { return .none }
            startedAt = date
            // An unconfigured press can only display a hint, never become a recording mid-hold.
            if let guidance {
                pendingGuidance = guidance
                return .none
            }
            isRecording = true
            currentMode = mode
            return .startRecording(mode: mode)

        case .shiftPressedWhileRecording:
            guard isRecording, currentMode != .english else {
                return .none
            }
            currentMode = .english
            return .switchMode(.english)

        case .triggerReleased(let date):
            guard isRecording else {
                return .none
            }
            let elapsed = date.timeIntervalSince(startedAt ?? date)
            let mode = currentMode
            reset()
            if elapsed < minRecordingSeconds {
                return .cancelRecording(reason: .tooShort)
            }
            return .finishRecording(mode: mode)

        case .otherKeyPressed:
            guard isRecording else {
                return .none
            }
            reset()
            return .cancelRecording(reason: .chordedShortcut)

        case .focusLost:
            guard isRecording else {
                return .none
            }
            reset()
            return .cancelRecording(reason: .focusLost)

        case .escapePressed:
            guard isRecording else {
                return .none
            }
            reset()
            return .cancelRecording(reason: .userCancelled)
        }
    }

    /// Returns elapsed seconds since recording began, or `nil` when idle.
    public func currentRecordingDuration(at date: Date = Date()) -> TimeInterval? {
        guard isRecording, let startedAt else { return nil }
        return max(0, date.timeIntervalSince(startedAt))
    }

    /// Resets active recording state back to idle.
    public mutating func reset() {
        isRecording = false
        currentMode = .normal
        startedAt = nil
        pendingGuidance = nil
    }
}
