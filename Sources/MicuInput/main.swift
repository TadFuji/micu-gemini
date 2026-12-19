// SPDX-License-Identifier: MIT
import AppKit
import Carbon.HIToolbox
import InputMethodKit
import MicuInputBridge

@objc(MicuVoiceController)
// IMK delivers lifecycle callbacks on the app run loop. Enforce that before accessing the session.
final class VoiceController: IMKInputController, @unchecked Sendable {
    @MainActor private static weak var active: VoiceController?
    @MainActor private static var session = InputSession()

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        MainActor.assumeIsolated {
            Self.session.invalidate()
            Self.active = self
        }
    }

    override func deactivateServer(_ sender: Any!) {
        MainActor.assumeIsolated {
            if Self.active === self {
                Self.session.invalidate()
                Self.active = nil
            }
        }
        super.deactivateServer(sender)
    }

    // This input method never consumes keystrokes or collects their contents.
    override func recognizedEvents(_ sender: Any!) -> Int { 0 }

    @MainActor static func receive(_ request: InputRequest) -> InputReply {
        guard !IsSecureEventInputEnabled() else { session.invalidate(); return .secure }
        guard let active, let client = active.client(), let app = NSWorkspace.shared.frontmostApplication,
              let bundle = app.bundleIdentifier else { return .unavailable }
        let hasBundle = client.responds(to: #selector(IMKTextInput.bundleIdentifier))
        guard !hasBundle || client.bundleIdentifier() == bundle else { return .focusChanged }
        if client.responds(to: #selector(IMKTextInput.markedRange)),
           PaletteInsertion.hasComposition(client.markedRange()) {
            session.invalidate()
            return .focusChanged
        }
        let selection = client.responds(to: #selector(IMKTextInput.selectedRange)) ? client.selectedRange() : nil
        let result = session.handle(request, pid: app.processIdentifier, bundle: bundle, selection: selection,
                                    secure: IsSecureEventInputEnabled(), now: ProcessInfo.processInfo.systemUptime)
        guard result == .submitted, case let .commit(_, _, _, text, _, activity) = request else { return result }
        guard activity == InputActivity(), Self.active === active, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              !IsSecureEventInputEnabled() else { return .focusChanged }
        return PaletteInsertion.insert(text, into: client) ? .submitted : .unavailable
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
guard let name = Bundle.main.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
      let server = IMKServer(name: name, bundleIdentifier: InputBridge.sourceID),
      let listener = InputBridge.listenForRequests(handler: VoiceController.receive) else { exit(1) }
application.run()
listener.cancel()
withExtendedLifetime(server) {}
