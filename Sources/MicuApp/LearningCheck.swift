// SPDX-License-Identifier: MIT
import AppKit
import MicuCore

/// A synthetic dictation into our own editor only. Never touches user dictionaries or audio.
@MainActor
enum LearningCheck {
    static func run() async -> String {
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 98),
                             styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "micu Gemini  •  自動追加のテスト"
        let field = NSTextView(frame: NSRect(x: 16, y: 16, width: 398, height: 66))
        field.isRichText = false
        field.font = .systemFont(ofSize: 18)
        field.isAutomaticSpellingCorrectionEnabled = false
        panel.contentView?.addSubview(field)
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        defer { panel.orderOut(nil) }
        for _ in 0..<30 {
            if panel.isKeyWindow && panel.firstResponder === field && NSApp.isActive { break }
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard NSApp.isActive, panel.isKeyWindow, panel.firstResponder === field, let target = FocusContext(app: .current)
        else { return "テスト欄が選択されていません。" }
        defer { target.invalidate() }
        try? await Task.sleep(for: .milliseconds(700))
        let initial = "今日はタイプレスを使う。"
        guard panel.isKeyWindow, panel.firstResponder === field, field.string.isEmpty,
              let observation = EditObservation(target: .current, text: initial) else {
            return "テスト欄の選択範囲を取得できませんでした。"
        }
        guard await target.submit(initial) == .submitted else { return "入力ソースから送信できませんでした。" }
        target.invalidate()
        let task = Task { @MainActor in await observation.correction() }
        defer { task.cancel() }
        try? await Task.sleep(for: .milliseconds(650))
        guard panel.isKeyWindow, panel.firstResponder === field, field.string == initial else {
            return "テスト欄への挿入を確認できませんでした。"
        }
        field.setSelectedRange((initial as NSString).range(of: "タイプレス"))
        field.insertText("Typeless", replacementRange: NSRange(location: NSNotFound, length: 0))
        guard field.string == "今日はTypelessを使う。" else { return "テスト用の修正に失敗しました。" }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(5))
            task.cancel()
        }
        defer { timeout.cancel() }
        guard let entry = await task.value, entry == DictionaryEntry(term: "Typeless", alias: "タイプレス")
        else { return "テストの修正を検知できませんでした。" }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("micu-gemini-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("auto-added.json")
        do {
            guard try LearnedDictionary(fileURL: url).add(entry, manual: []) else { return "テスト辞書に保存できませんでした。" }
            let reloaded = LearnedDictionary(fileURL: url)
            let result = LearnedSpelling.apply("次はタイプレスを試します。", entries: try reloaded.entries(), protected: [])
            guard result == "次はTypelessを試します。" else { return "次の入力に反映できませんでした。" }
            try reloaded.remove(entry)
            guard try reloaded.entries().isEmpty else { return "テスト辞書から削除できませんでした。" }
            return "OK  入力・修正検知・保存・次回の置換・削除を確認しました。"
        } catch {
            return "テスト辞書への読み書きに失敗しました。"
        }
    }
}
