// SPDX-License-Identifier: MIT
import AppKit
import ApplicationServices
import MicuAX
import MicuCore

/// Permission is optional and affects correction detection only. Never cache the OS decision.
@MainActor
enum EditAccess {
    private static let policy: EditAccessPolicy = {
        if #available(macOS 27.3, *) {
            return EditAccessPolicy(scoped: true, allApplicationsTarget: MicuAXAllApplications() as String?)
        }
        return EditAccessPolicy(scoped: false, allApplicationsTarget: nil)
    }()

    private static func check(_ target: String?, prompt: Bool) -> Bool {
        guard let target else { return AXIsProcessTrusted() }
        var options: [String: Any] = [MicuAXTargetKey() as String: target]
        if prompt { options[MicuAXPromptKey() as String] = true }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static var canRequest: Bool { policy.canRequest }
    static var canCheckAll: Bool { !policy.scoped || policy.canRequest }
    static var allAllowed: Bool { policy.allowed(.allApplications, check: check) }

    static func allowed(_ bundleID: String) -> Bool {
        policy.allowed(.application(bundleID), check: check)
    }

    static func request(for bundleID: String) {
        policy.request(.application(bundleID), check: check)
    }

    // Called only by the user's confirmation in Auto-added. The macOS prompt is asynchronous.
    static func requestAllApplications() {
        policy.request(.allApplications, check: check)
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}
