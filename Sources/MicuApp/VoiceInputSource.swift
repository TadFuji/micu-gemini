// SPDX-License-Identifier: MIT
import AppKit
import Carbon.HIToolbox
import MicuInputBridge

/// A palette is independent of the keyboard layout and of the user's Japanese IME.
@MainActor
enum VoiceInputSource {
    static let filename = "MicuGeminiInput.app"
    static let destination = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Input Methods", isDirectory: true)
        .appendingPathComponent(filename, isDirectory: true)
    static let embedded = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(filename)")

    static func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
        guard let value = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(value).takeUnretainedValue()
    }

    static func source(includeDisabled: Bool = false) -> TISInputSource? {
        let filter = [kTISPropertyInputSourceID as String: InputBridge.sourceID] as CFDictionary
        let list = TISCreateInputSourceList(filter, includeDisabled)?.takeRetainedValue() as? [TISInputSource]
        return list?.first {
            property($0, kTISPropertyBundleID) as? String == InputBridge.sourceID &&
            property($0, kTISPropertyInputSourceCategory) as? String == kTISCategoryPaletteInputSource as String
        }
    }

    static var ready: Bool {
        InputBridge.isSigned && source() != nil && InputBridge.validComponent(at: destination)
    }

    static func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Confirm actual document insertion only in our own temporary field, without using the mic.
    static func checkInsertion() async -> String {
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 90),
                             styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "micu Gemini Voice 入力テスト"
        let field = NSTextView(frame: NSRect(x: 14, y: 14, width: 352, height: 62))
        field.isRichText = false
        field.font = .systemFont(ofSize: 17)
        panel.contentView?.addSubview(field)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        defer { panel.orderOut(nil) }
        for _ in 0..<15 {
            if panel.isKeyWindow && panel.firstResponder === field && NSApp.isActive { break }
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard panel.isKeyWindow, panel.firstResponder === field,
              let target = FocusContext(app: .current) else { return "テスト用の入力欄を選択できませんでした。" }
        defer { target.invalidate() }
        let sample = "音声入力のテストです。"
        try? await Task.sleep(for: .milliseconds(520))
        guard panel.isKeyWindow, panel.firstResponder === field, field.string.isEmpty else {
            return "入力先が変わったためテストを中止しました。"
        }
        let reply = await target.submit(sample)
        try? await Task.sleep(for: .milliseconds(450))
        if field.string == sample { return "テスト用の入力欄で文章の挿入を確認しました。" }
        return "テストで入力を確認できませんでした（\(reply)）。再ログイン後にもう一度お試しください。"
    }

    /// Only called by the user's setup button. Never enable an input source at startup.
    static func install() async throws -> String {
        guard InputBridge.isSigned, InputBridge.validComponent(at: embedded) else {
            return "署名済みの micu Gemini アプリから追加してください。"
        }
        let files = FileManager.default
        let folder = destination.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        if files.fileExists(atPath: destination.path) {
            guard (try destination.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true,
                  InputBridge.validComponent(at: destination) else {
                return "同名の別のファイルがあるため、上書きしませんでした。"
            }
            if !files.contentsEqual(atPath: embedded.path, andPath: destination.path) {
                let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                            appropriateFor: destination, create: true)
                defer { try? files.removeItem(at: staging) }
                let copy = staging.appendingPathComponent(filename)
                try files.copyItem(at: embedded, to: copy)
                _ = try files.replaceItemAt(destination, withItemAt: copy)
            }
        } else {
            try files.copyItem(at: embedded, to: destination)
        }
        let registered = TISRegisterInputSource(destination as CFURL)
        // Registration and enablement can succeed before the source list refreshes.
        for _ in 0..<20 {
            if source(includeDisabled: true) != nil { break }
            try await Task.sleep(for: .milliseconds(80))
        }
        guard let registeredSource = source(includeDisabled: true) else {
            return "入力ソースを認識できません。再ログイン後に再確認してください（\(registered)）。"
        }
        if !ready {
            let enabled = TISEnableInputSource(registeredSource)
            for _ in 0..<25 {
                if ready { break }
                try await Task.sleep(for: .milliseconds(80))
            }
            guard ready else {
                return "「キーボード」の入力ソースで micu Gemini Voice を確認してください（\(enabled)）。"
            }
        }
        return "追加しました。普段のキーボードのまま音声入力を使えます。"
    }
}
