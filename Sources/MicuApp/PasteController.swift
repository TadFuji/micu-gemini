// SPDX-License-Identifier: MIT
import AppKit
import Carbon.HIToolbox
import MicuCore
import MicuInputBridge

enum PasteResult: Equatable {
    case submitted
    case copiedForManualPaste
    case clipboardWriteFailed
    case skippedSecureInput
    case skippedFocusChanged
    case skippedClipboardProtected
    case unconfirmed
    case cancelled
}

/// Own a single dictation's palette selection from the initial key hold through delivery.
/// The keyboard layout remains selected. Never select a replacement client after losing focus.
@MainActor
final class FocusContext {
    private let pid: pid_t
    private let bundle: String
    private let id = UUID()
    private let activity = InputActivity()
    private var selection: TISInputSource?
    private var preparation: Task<pid_t?, Never>?
    private(set) var invalidated = false
    private(set) var committing = false

    init?(app: NSRunningApplication) {
        guard let bundle = app.bundleIdentifier else { return nil }
        self.pid = app.processIdentifier
        self.bundle = bundle
        preparation = Task { @MainActor [weak self] in
            // Don't open a palette for a quick tap or a normal keyboard shortcut.
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, self.matchesFocus, !IsSecureEventInputEnabled(),
                  let source = VoiceInputSource.source() else { return nil }
            if VoiceInputSource.property(source, kTISPropertyInputSourceIsSelected) as? Bool != true {
                guard TISSelectInputSource(source) == noErr else { return nil }
                self.selection = source
            }
            for _ in 0..<28 {
                guard !Task.isCancelled, self.matchesFocus, !IsSecureEventInputEnabled() else { return nil }
                if let helper = NSRunningApplication.runningApplications(withBundleIdentifier: InputBridge.sourceID)
                    .first(where: { $0.bundleURL?.standardizedFileURL.path == VoiceInputSource.destination.standardizedFileURL.path }) {
                    let response = await InputBridge.send(.prepare(pid: self.pid, bundle: bundle, id: self.id),
                                                          to: helper.processIdentifier)
                    switch response {
                    case .ready: return helper.processIdentifier
                    case .focusChanged, .secure:
                        self.invalidate()
                        return nil
                    default: break
                    }
                }
                try? await Task.sleep(for: .milliseconds(45))
            }
            return nil
        }
    }

    var matchesFocus: Bool {
        guard !invalidated, activity == InputActivity(), let app = NSWorkspace.shared.frontmostApplication else { return false }
        return pid == app.processIdentifier && bundle == app.bundleIdentifier
    }

    func invalidate() {
        invalidated = true
        preparation?.cancel()
        preparation = nil
        if let selection {
            self.selection = nil
            TISDeselectInputSource(selection)
        }
    }

    func submit(_ text: String) async -> InputReply {
        let helper = await preparation?.value
        guard matchesFocus, !Task.isCancelled else { return .focusChanged }
        guard !IsSecureEventInputEnabled() else { return .secure }
        guard let helper else { return .unavailable }
        // A sent request cannot be retracted. Never retry it after an ambiguous reply.
        committing = true
        let deadline = ProcessInfo.processInfo.systemUptime + 0.65
        return await InputBridge.send(.commit(pid: pid, bundle: bundle, id: id, text: text, expires: deadline, activity: activity),
                                      to: helper)
    }
}

@MainActor
enum PasteController {
    static func captureFocusContext() -> FocusContext? {
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return FocusContext(app: app)
    }

    @discardableResult
    static func writeCurrentHostOnlyString(_ text: String, to pasteboard: NSPasteboard = .general) -> Int? {
        ClipboardSnapshotter.writeCurrentHostOnlyString(text, to: pasteboard)
    }

    static func paste(text: String, restoreClipboard: Bool, expectedFocus: FocusContext?) async -> PasteResult {
        guard !Task.isCancelled else { return .cancelled }
        guard !IsSecureEventInputEnabled() else { return .skippedSecureInput }
        guard let expectedFocus, expectedFocus.matchesFocus else { return .skippedFocusChanged }
        let reply = await expectedFocus.submit(text)
        if reply == .submitted { return .submitted }
        if reply == .unconfirmed { return .unconfirmed }
        guard !Task.isCancelled else { return .cancelled }
        guard !IsSecureEventInputEnabled(), reply != .secure else { return .skippedSecureInput }
        guard expectedFocus.matchesFocus, reply != .focusChanged else { return .skippedFocusChanged }

        // Manual recovery only. Do not read, save, or restore clipboard data to insert text.
        let board = NSPasteboard.general
        guard !ClipboardSnapshotter.containsExcludedTypes(board),
              !restoreClipboard || ClipboardSnapshotter.isEmpty(board) else { return .skippedClipboardProtected }
        return writeCurrentHostOnlyString(text, to: board) == nil ? .clipboardWriteFailed : .copiedForManualPaste
    }
}
