// SPDX-License-Identifier: MIT

import AppKit
import Carbon.HIToolbox
import CoreGraphics
import MicuCore
import MicuInputBridge

@MainActor
final class GlobalHotkeyMonitor {
    // Device-dependent side flags from IOKit/hidsystem/IOLLEvent.h.
    private static let leftCommand = NSEvent.ModifierFlags(rawValue: 0x0000_0008)
    private static let rightCommand = NSEvent.ModifierFlags(rawValue: 0x0000_0010)
    private static let leftOption = NSEvent.ModifierFlags(rawValue: 0x0000_0020)
    private static let rightOption = NSEvent.ModifierFlags(rawValue: 0x0000_0040)

    private var pollTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var stateMachine: HotkeyStateMachine
    private var triggerKey: TriggerKey
    private var wasTriggerDown = false
    private var lastActivity: InputActivity?
    // .function is shared by Fn, arrows and other navigation keys. Give the
    // key state and the activity counters one poll to catch up before arming.
    private var pendingFn: (at: Date, shifted: Bool, confirmed: Bool)?

    private static let navigationKeys: [CGKeyCode] = [
        kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow,
        kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help
    ].map { CGKeyCode($0) }

    var guidanceForPress: () -> String? = { nil }
    var onAction: ((HotkeyAction) -> Void)?
    var onEscapeWhileIdle: (() -> Void)?
    var isProcessing: () -> Bool = { false }
    var onFocusInvalidated: (() -> Void)?

    init(triggerKey: TriggerKey, minRecordingSeconds: TimeInterval = 0.35) {
        self.triggerKey = triggerKey
        self.stateMachine = HotkeyStateMachine(minRecordingSeconds: minRecordingSeconds)
    }

    func update(triggerKey: TriggerKey, minRecordingSeconds: TimeInterval) {
        guard self.triggerKey != triggerKey || stateMachine.minRecordingSeconds != minRecordingSeconds else { return }
        self.triggerKey = triggerKey
        stateMachine = HotkeyStateMachine(minRecordingSeconds: minRecordingSeconds)
        rememberCurrentModifiers()
    }

    func start() {
        stop()
        rememberCurrentModifiers()
        lastActivity = InputActivity()
        // Poll modifier state without accessing the global event stream.
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.poll()
            }
        }
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer

        let wsCenter = NSWorkspace.shared.notificationCenter
        let notifications: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification
        ]
        workspaceObservers = notifications.map { name in
            wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.focusLost()
                }
            }
        }
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        let wsCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            wsCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        lastActivity = nil
        pendingFn = nil
        stateMachine.reset()
    }

    func forceReset() {
        rememberCurrentModifiers()
        stateMachine.reset()
    }

    private func rememberCurrentModifiers() {
        pendingFn = nil
        wasTriggerDown = isTriggerDown(currentModifiers())
    }

    private func focusLost() {
        rememberCurrentModifiers()
        if isProcessing() {
            onFocusInvalidated?()
        }
        emit(stateMachine.handle(.focusLost))
    }

    private func poll() {
        let flags = currentModifiers()
        // Keep a baseline while idle so a chord arriving with the trigger press cannot arm recording.
        let activity = InputActivity()
        let hadActivity = lastActivity.map { $0 != activity } ?? false
        lastActivity = activity
        handleSample(flags: flags, hadActivity: hadActivity, secure: IsSecureEventInputEnabled(),
                     escape: CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Escape)),
                     navigation: Self.navigationKeys.contains {
                         CGEventSource.keyState(.combinedSessionState, key: $0)
                     }, fnSignal: Self.hasFnSignal())
    }

    // Some Globe keyboards only report a modifier transition. Accept that
    // transition close to the rising edge, never an ordinary key event alone.
    private static func hasFnSignal() -> Bool {
        if CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Function)) { return true }
        let age = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .flagsChanged)
        return age >= 0 && age <= 0.06
            && age < CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    // Lazy parameters keep special-key queries out of the idle loop.
    func handleSample(flags: NSEvent.ModifierFlags, hadActivity: Bool, secure: @autoclosure () -> Bool,
                      escape: @autoclosure () -> Bool, navigation: @autoclosure () -> Bool,
                      fnSignal: @autoclosure () -> Bool, now: @autoclosure () -> Date = Date()) {
        let triggerDown = isTriggerDown(flags)
        let justPressed = triggerDown && !wasTriggerDown
        let justReleased = !triggerDown && wasTriggerDown
        let recording = stateMachine.isRecording
        let processing = isProcessing()
        wasTriggerDown = triggerDown
        // Keep the raw edge even on a rejected chord. Releasing just the
        // arrow while Fn is held must not look like a new Fn press.
        let pending = pendingFn
        pendingFn = nil

        guard recording || stateMachine.isCheckingHold || processing || justPressed || pending != nil else { return }

        if secure() {
            if processing { onFocusInvalidated?() }
            emit(stateMachine.handle(.focusLost))
            return
        }

        let escapeDown = (recording || processing || pending != nil) && escape()

        if processing {
            if hadActivity || escapeDown {
                onFocusInvalidated?()
            }
            if escapeDown {
                onEscapeWhileIdle?()
            }
            return
        }

        let unexpectedModifiers = hasUnexpectedModifiers(flags, triggerDown: triggerDown)
            || (triggerKey == .functionKey && (flags.contains(.numericPad) || navigation()))
        let shifted = flags.contains(.shift)
        if stateMachine.isCheckingHold {
            if hadActivity || unexpectedModifiers {
                emit(stateMachine.handle(.otherKeyPressed))
            } else {
                emit(stateMachine.handle(justReleased ? .triggerReleased(at: now()) : .triggerHeld(at: now())))
            }
        } else if recording {
            // Activity wins over release if both changes arrive in the same sample.
            if escapeDown {
                emit(stateMachine.handle(.escapePressed))
            } else if hadActivity || unexpectedModifiers {
                emit(stateMachine.handle(.otherKeyPressed))
            } else {
                if shifted {
                    emit(stateMachine.handle(.shiftPressedWhileRecording))
                }
                if justReleased {
                    emit(stateMachine.handle(.triggerReleased(at: now())))
                }
            }
        } else if triggerDown && (justPressed || pending != nil) && !unexpectedModifiers && !hadActivity && !escapeDown {
            let start: Date
            var english = shifted
            if triggerKey == .functionKey {
                guard let pending else {
                    pendingFn = (now(), shifted, fnSignal())
                    return
                }
                guard pending.confirmed || fnSignal() else { return }
                start = pending.at
                english = english || pending.shifted
            } else {
                start = now()
            }
            let guidance = guidanceForPress()
            emit(stateMachine.handle(.triggerPressed(at: start, mode: english ? .english : .normal, guidance: guidance)))
        }
    }

    private func currentModifiers() -> NSEvent.ModifierFlags {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        return NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue))
    }

    private func isTriggerDown(_ flags: NSEvent.ModifierFlags) -> Bool {
        switch triggerKey {
        case .rightCommand:
            return flags.contains(.command) && flags.contains(Self.rightCommand)
        case .rightOption:
            return flags.contains(.option) && flags.contains(Self.rightOption)
        case .functionKey:
            return flags.contains(.function)
        }
    }

    private func hasUnexpectedModifiers(_ flags: NSEvent.ModifierFlags, triggerDown: Bool) -> Bool {
        switch triggerKey {
        case .rightCommand:
            return (flags.contains(.command) && !triggerDown)
                || flags.contains(Self.leftCommand) || flags.contains(.option) || flags.contains(.control)
        case .rightOption:
            return (flags.contains(.option) && !triggerDown)
                || flags.contains(Self.leftOption) || flags.contains(.command) || flags.contains(.control)
        case .functionKey:
            return flags.contains(.command) || flags.contains(.option) || flags.contains(.control)
        }
    }

    private func emit(_ action: HotkeyAction) {
        guard action != .none else { return }
        onAction?(action)
    }
}
