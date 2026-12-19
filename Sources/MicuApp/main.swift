// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import MicuCore
import MicuInputBridge

/// Replay modifier samples in memory. Does not post keyboard events or open audio devices.
@MainActor
private func checkFnHold() -> Bool {
    let monitor = GlobalHotkeyMonitor(triggerKey: .functionKey)
    var actions: [HotkeyAction] = []
    monitor.onAction = { actions.append($0) }
    monitor.guidanceForPress = { "setup" }
    func sample(_ flags: NSEvent.ModifierFlags, _ time: TimeInterval, secure: Bool = false,
                active: Bool = false, navigation: Bool = false, signal: Bool = true, escape: Bool = false) {
        monitor.handleSample(flags: flags, hadActivity: active, secure: secure, escape: escape,
                             navigation: navigation, fnSignal: signal, now: Date(timeIntervalSinceReferenceDate: time))
    }
    sample(.function, 0)
    sample([], 0.1)
    sample(.function, 1)
    sample(.function, 1.02)
    sample(.function, 1.1, secure: true)
    sample(.function, 1.6)
    sample([], 1.7)
    sample(.function, 2)
    sample(.function, 2.02)
    sample(.function, 2.5, active: true)
    sample([], 2.6)
    guard actions.isEmpty else { return false }
    sample(.function, 3)
    sample(.function, 3.02)
    sample(.function, 3.4)
    sample(.function, 3.5)
    sample([], 3.6)
    guard actions == [.showGuidance("setup")] else { return false }
    monitor.guidanceForPress = { nil }
    sample(.function, 4)
    sample(.function, 4.02)
    sample([], 4.5)
    guard actions == [.showGuidance("setup"), .startRecording(mode: .normal), .finishRecording(mode: .normal)]
    else { return false }

    // Use the real monitor with injected samples. Do not touch the microphone,
    // Keychain, event stream or another app's input field during self-check.
    actions.removeAll()
    var lookups = 0
    monitor.guidanceForPress = { lookups += 1; return nil }
    for shift: NSEvent.ModifierFlags in [[], .shift] {
        let arrow: NSEvent.ModifierFlags = [.function, .numericPad, shift]
        let fn: NSEvent.ModifierFlags = [.function, shift]
        // Key activity may precede the flags or be absent on auto-repeat.
        sample(shift, 5, active: true)
        sample(arrow, 5.02)
        sample(arrow, 5.04)
        sample(arrow, 5.5)
        sample(fn, 5.52)
        sample(fn, 5.54)
        sample([], 5.6)
        // Navigation without .numericPad, including one poll of skew.
        sample(fn, 6, navigation: true)
        sample(fn, 6.02, navigation: true)
        sample([], 6.5)
        sample(fn, 7)
        sample(fn, 7.02, navigation: true)
        sample(fn, 7.5)
        sample([], 7.6)
        // An isolated .function flag is not proof that Fn was pressed.
        sample(fn, 8, signal: false)
        sample(fn, 8.02, signal: false)
        sample(fn, 8.5)
        sample([], 8.6)
        sample(fn, 9)
        sample(fn, 9.02, active: true)
        sample([], 9.5)
        sample(fn, 10)
        sample(fn, 10.02, escape: true)
        sample([], 10.5)
    }
    guard actions.isEmpty, lookups == 0 else { return false }
    sample([.shift, .function], 11, signal: false)
    sample([.shift, .function], 11.02)
    sample([], 11.5)
    sample(.function, 12)
    sample(.function, 12.02, signal: false)
    sample([.function, .numericPad], 12.4)
    sample(.function, 12.5)
    sample(.function, 12.52)
    sample([], 13)
    sample(.function, 14)
    sample(.function, 14.02)
    sample([], 14.5, navigation: true)
    return actions == [.startRecording(mode: .english), .finishRecording(mode: .english),
                       .startRecording(mode: .normal), .cancelRecording(reason: .chordedShortcut),
                       .startRecording(mode: .normal), .cancelRecording(reason: .chordedShortcut)]
        && lookups == 3
}

@MainActor
private func runSelfCheck() async -> Int32 {
    if Bundle.main.bundleURL.pathExtension == "app", !AppUpdates.isConfigured(in: .main) {
        fputs("self-check failed: invalid signed update configuration\n", stderr)
        return 1
    }
    guard checkFnHold() else {
        fputs("self-check failed: Fn hold handling\n", stderr)
        return 1
    }
    if Bundle.main.bundleURL.pathExtension == "app" && InputBridge.isSigned {
        guard InputBridge.validComponent(at: VoiceInputSource.embedded),
              let component = Bundle(url: VoiceInputSource.embedded),
              component.object(forInfoDictionaryKey: "InputMethodType") as? String == "palette",
              component.object(forInfoDictionaryKey: "TISInputSourceID") as? String == InputBridge.sourceID else {
            fputs("self-check failed: invalid input source bundle\n", stderr)
            return 1
        }
    }
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("micu-gemini-selfcheck-\(UUID().uuidString)", isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: tempDir)
    }

    do {
        let store = DictionaryStore(
            fileURL: tempDir.appendingPathComponent("dictionary.txt"),
            legacyMigrationURL: nil
        )
        try store.ensureDefaultFileExists()
        _ = try store.loadEntries()

        let request = try GeminiClient().buildTranscribeRequest(
            audioData: Data([0, 1]), mimeType: "audio/wav", languageCodes: ["ja-JP"],
            customVocabulary: [], apiKey: "self-check-only"
        )
        guard request.url?.host == "generativelanguage.googleapis.com",
              request.url?.scheme == "https",
              request.url?.query == nil,
              let data = request.httpBody,
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["model"] as? String == GeminiClient.transcribeModel,
              body["store"] as? Bool == false,
              !AppSettings().sendDictionaryHints, !store.migratedFromLegacy else {
            fputs("self-check failed: invalid Gemini defaults\n", stderr)
            return 1
        }
        print("micu Gemini self-check OK (offline, no API request)")
        return 0
    } catch {
        fputs("self-check failed: \(error)\n", stderr)
        return 1
    }
}

let arguments = CommandLine.arguments
if arguments.contains("--self-check") {
    Task {
        let code = await runSelfCheck()
        Foundation.exit(code)
    }
    dispatchMain()
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    if arguments.contains("--check-learning") {
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            let result = await LearningCheck.run()
            print(result)
            Foundation.exit(result.hasPrefix("OK") ? 0 : 1)
        }
        app.run()
        return
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
