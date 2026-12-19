// SPDX-License-Identifier: MIT

import Foundation

/// Platform-independent snapshot of the frontmost window and focused UI element used to detect focus shifts.
public struct FocusSnapshot: Sendable, Equatable {
    public let appPID: Int32
    public let windowToken: UInt?
    public let windowTitle: String?
    public let elementToken: UInt?
    public let elementRole: String?
    public let elementSubrole: String?
    public let elementIdentifier: String?
    public let isEditable: Bool?
    public let hasAccessibility: Bool

    public init(
        appPID: Int32,
        windowToken: UInt? = nil,
        windowTitle: String? = nil,
        elementToken: UInt? = nil,
        elementRole: String? = nil,
        elementSubrole: String? = nil,
        elementIdentifier: String? = nil,
        isEditable: Bool? = nil,
        hasAccessibility: Bool = true
    ) {
        self.appPID = appPID
        self.windowToken = windowToken
        self.windowTitle = windowTitle
        self.elementToken = elementToken
        self.elementRole = elementRole
        self.elementSubrole = elementSubrole
        self.elementIdentifier = elementIdentifier
        self.isEditable = isEditable
        self.hasAccessibility = hasAccessibility
    }
}

/// Result of comparing focus context between recording start and paste time.
public enum FocusDecision: Equatable, Sendable {
    case allow
    case moved
    case uncertain
    case notEditable
}

/// Evaluates whether the paste target is demonstrably the same editable input as when recording started.
public enum FocusPolicy {
    public static func evaluate(
        initial: FocusSnapshot?,
        current: FocusSnapshot?,
        windowElementsEqual: Bool? = nil,
        focusedElementsEqual: Bool? = nil
    ) -> FocusDecision {
        guard let initial, let current else {
            return .uncertain
        }
        if initial.appPID != current.appPID {
            return .moved
        }
        if current.isEditable == false {
            return .notEditable
        }
        if windowElementsEqual == false {
            return .moved
        }
        if focusedElementsEqual == false {
            return .moved
        }
        if windowElementsEqual == nil && initial.windowToken != current.windowToken {
            return .moved
        }
        if focusedElementsEqual == nil && initial.elementToken != current.elementToken {
            return .moved
        }
        if initial.windowTitle != current.windowTitle {
            return .moved
        }
        if initial.elementRole != current.elementRole {
            return .moved
        }
        if initial.elementSubrole != current.elementSubrole {
            return .moved
        }
        if initial.elementIdentifier != current.elementIdentifier {
            return .moved
        }
        if initial.hasAccessibility && current.hasAccessibility {
            let hasElementAnchor =
                focusedElementsEqual == true ||
                current.elementToken != nil ||
                current.elementRole != nil
            if !hasElementAnchor {
                return .uncertain
            }
        }
        return .allow
    }
}
