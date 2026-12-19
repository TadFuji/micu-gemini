// SPDX-License-Identifier: MIT
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MicuCore

/// Bind one delivery to one text control. Never read AXValue, selected text, key contents or the clipboard.
@MainActor
final class EditObservation {
    private let app: AXUIElement
    private let element: AXUIElement
    private let pid: pid_t
    private let bundleID: String
    private var span: DictatedRange

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func focus(_ app: AXUIElement) -> AXUIElement? {
        guard let ref = value(app, kAXFocusedUIElementAttribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func readable(_ element: AXUIElement, pid: pid_t) -> Bool {
        var actual: pid_t = 0
        guard !IsSecureEventInputEnabled(), AXUIElementGetPid(element, &actual) == .success, actual == pid,
              let role = value(element, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              value(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              value(element, "AXProtectedContent") as? Bool != true else { return false }
        return true
    }

    private static func position(_ element: AXUIElement) -> (Int, NSRange)? {
        var range = CFRange()
        guard let count = value(element, kAXNumberOfCharactersAttribute) as? Int,
              let raw = value(element, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID(),
              AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
        return (count, NSRange(location: range.location, length: range.length))
    }

    init?(target: NSRunningApplication, text: String) {
        guard !IsSecureEventInputEnabled(), let bundleID = target.bundleIdentifier, !bundleID.isEmpty,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier,
              (target.processIdentifier == getpid() || EditAccess.allowed(bundleID)) else { return nil }
        let pid = target.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        guard let element = Self.focus(app) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.06)
        guard Self.readable(element, pid: pid), let (count, selection) = Self.position(element),
              let span = DictatedRange(original: text, beforeCount: count, selection: selection) else { return nil }
        self.pid = pid
        self.bundleID = bundleID
        self.element = element
        self.app = app
        self.span = span
    }

    private var sameField: Bool {
        guard !Task.isCancelled, !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              pid == getpid() || EditAccess.allowed(bundleID),
              let current = Self.focus(app), CFEqual(current, element) else { return false }
        return Self.readable(element, pid: pid)
    }

    private func substring(_ range: NSRange) -> String? {
        var r = CFRange(location: range.location, length: range.length)
        var value: CFTypeRef?
        guard let parameter = AXValueCreate(.cfRange, &r),
              AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                        parameter, &value) == .success,
              let string = value as? String, string.utf16.count == range.length else { return nil }
        return string
    }

    /// Stop after one stable edit. A different control, a timeout, or a failed query discards the session.
    func correction() async -> DictionaryEntry? {
        let start = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(span.confirmed ? 300 : 80)) } catch { return nil }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            guard elapsed <= DictatedRange.lifetime, span.confirmed || elapsed <= 1, sameField,
                  let (count, selection) = Self.position(element) else { return nil }
            if span.temporarilyEmpty(count: count, selection: selection) {
                span.resetPending()
                continue
            }
            if selection.length > 0 {
                guard span.confirmed,
                      let scope = span.range(count: count, selection: NSRange(location: selection.location, length: 0)),
                      selection.length <= NSMaxRange(scope) - selection.location else { return nil }
                span.resetPending()
                continue
            }
            guard let range = span.range(count: count, selection: selection) else {
                if !span.confirmed { continue }
                return nil
            }
            guard let text = substring(range), sameField else { return nil }
            if let match = span.observe(text, selection: selection, elapsed: elapsed) {
                guard let (finalCount, caret) = Self.position(element), finalCount == count, caret == selection,
                      substring(range) == text, sameField else { return nil }
                return match
            }
        }
        return nil
    }
}
