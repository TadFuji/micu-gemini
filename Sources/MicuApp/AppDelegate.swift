// SPDX-License-Identifier: MIT

import AppKit
import Carbon.HIToolbox
import SwiftUI
import MicuCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private static let versionLabel: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "3.5.1"
        return "Gemini " + version
    }()
    private static let otherBundleIDs = ["dev.micu.app", "dev.micu2.app", "dev.micu.local.app"]

    private let updates = AppUpdates()
    private var statusItem: NSStatusItem!
    private var settings: AppSettings = AppSettings.load()
    private let dictionaryStore = DictionaryStore()
    private let learnedDictionary = LearnedDictionary()
    private var observation: Task<Void, Never>?
    private var lastLearningTarget: NSRunningApplication?
    private let usageStore = UsageStore()
    private let audioRecorder = AudioRecorder()
    private let startSoundPlayer = StartSoundPlayer()
    private let hudController = FloatingHUDController()
    private var hotkeyMonitor: GlobalHotkeyMonitor!
    private var settingsWindow: NSWindow?
    private var settingsModel: SettingsModel?

    private var reviewWindow: NSWindow?
    private let reviewModel = HistoryReviewModel()
    private var history: [HistoryItem] { reviewModel.review.items }
    private var isProcessing = false
    private var processingTask: Task<Void, Never>?
    private var activeDictationMode: DictationMode = .normal
    private var processingFocusContext: FocusContext?
    private var activeFocusContext: FocusContext? {
        didSet {
            if oldValue !== processingFocusContext { oldValue?.invalidate() }
        }
    }
    private var recordingStartedAt: Date?
    private var audioRecovery = AudioRecovery()

    static func otherRecordingKeys() -> Set<TriggerKey> {
        var keys = Set<TriggerKey>()
        for id in otherBundleIDs where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            // Read only the public recording shortcut. Never migrate another edition's preferences.
            struct Shortcut: Decodable { let triggerKey: TriggerKey }
            let data = UserDefaults(suiteName: id)?.data(forKey: id + ".settings")
            let shortcut = data.flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
            keys.insert(shortcut?.triggerKey ?? .rightCommand)
        }
        return keys
    }

    private var hasKeyConflict: Bool { Self.otherRecordingKeys().contains(settings.triggerKey) }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        AudioRecorder.cleanupOrphanedFiles()
        try? dictionaryStore.ensureDefaultFileExists()
        _ = try? learnedDictionary.entries()

        setupMainMenu()
        setupStatusBar()
        setupAudioRecorder()
        setupHotkeyMonitor()
        updates.start(canInterrupt: { [weak self] in
            guard let self, self.recordingStartedAt == nil, !self.isProcessing else { return false }
            guard let model = self.settingsModel else { return true }
            return !model.hasUnsavedDictionaryChanges && model.newKey.isEmpty && !model.testing && !model.checkingInput
        }, showIndicator: { [weak self] available in
            guard let button = self?.statusItem.button else { return }
            button.title = available ? " ↑" : ""
            button.imagePosition = available ? .imageLeading : .imageOnly
            button.toolTip = "micu \(Self.versionLabel) • " + (available ? "アップデートがあります" : "音声入力と辞書")
        })
        hudController.prewarm()
        let micMissing = AudioRecorder.authorizationStatus() != .authorized
        let needsInputSetup = !VoiceInputSource.ready
        if KeychainStore.load() == nil || CommandLine.arguments.contains("--settings") {
            DispatchQueue.main.async { [weak self] in
                self?.openSettingsWindow(initialTab: .general)
            }
        } else if micMissing || needsInputSetup {
            DispatchQueue.main.async { [weak self] in
                self?.openSettingsWindow(initialTab: .permissions)
            }
        } else if CommandLine.arguments.contains("--show-learning") {
            DispatchQueue.main.async { [weak self] in self?.openLearnedDictionary() }
        } else if hasKeyConflict {
            DispatchQueue.main.async { [weak self] in self?.openSettingsWindow(initialTab: .general) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, !isProcessing, recordingStartedAt == nil {
            openSettingsWindow()
            return false
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopObserving()
        processingFocusContext?.invalidate()
        processingTask?.cancel()
        processingTask = nil
        hotkeyMonitor?.stop()
        audioRecorder.cancel()
        AudioRecorder.cleanupOrphanedFiles()
        activeDictationMode = .normal
        activeFocusContext = nil
        recordingStartedAt = nil
        audioRecovery.clear()
    }

    // MARK: - Setup

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        appMenuItem.title = "micu Gemini"
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "ウィンドウを閉じる",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        let review = NSMenuItem(title: "履歴を見直す…", action: #selector(openHistoryReview), keyEquivalent: "h")
        review.keyEquivalentModifierMask = [.command, .shift]
        review.target = self
        appMenu.addItem(review)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(
            title: "micu Gemini を終了",
            action: #selector(quitAction),
            keyEquivalent: "q"
        )
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        editMenuItem.title = "編集"
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "やり直す", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.toolTip = "micu \(Self.versionLabel) • 音声入力と辞書"
        updateStatusIcon(for: .idle)

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func setupAudioRecorder() {
        audioRecorder.onMeterUpdate = { [weak self] elapsed, level in
            guard let self else { return }
            if IsSecureEventInputEnabled() {
                self.hotkeyMonitor.forceReset()
                self.audioRecorder.cancel()
                self.activeDictationMode = .normal
                self.activeFocusContext = nil
                self.recordingStartedAt = nil
                self.updateStatusIcon(for: .idle)
                self.hudController.update(phase: .error("パスワード入力画面などが開かれたため録音を中止しました"))
                return
            }
            self.hudController.update(phase: .recording(elapsed: elapsed, level: level, mode: self.activeDictationMode))
        }
        audioRecorder.onUnexpectedStop = { [weak self] reason in
            guard let self else { return }
            self.hotkeyMonitor.forceReset()
            self.activeDictationMode = .normal
            self.activeFocusContext = nil
            self.recordingStartedAt = nil
            self.updateStatusIcon(for: .idle)
            self.hudController.update(phase: .error(reason))
        }
        audioRecorder.onMaxDurationReached = { [weak self] in
            guard let self else { return }
            self.hotkeyMonitor.forceReset()
            let mode = self.activeDictationMode
            self.activeDictationMode = .normal
            self.finishDictation(mode: mode)
        }
    }

    private func setupHotkeyMonitor() {
        hotkeyMonitor = GlobalHotkeyMonitor(
            triggerKey: settings.triggerKey,
            minRecordingSeconds: settings.minRecordingSeconds
        )
        hotkeyMonitor.onAction = { [weak self] action in
            self?.handleHotkeyAction(action)
        }
        hotkeyMonitor.onEscapeWhileIdle = { [weak self] in
            self?.cancelProcessingIfActive()
        }
        hotkeyMonitor.isProcessing = { [weak self] in self?.isProcessing == true }
        hotkeyMonitor.onFocusInvalidated = { [weak self] in self?.processingFocusContext?.invalidate() }
        hotkeyMonitor.guidanceForPress = { [weak self] in
            guard let self else { return nil }
            if self.updates.blocksNewRecording {
                return "アップデートの確認が終わってから録音してください"
            }
            if KeychainStore.lastLoadFailed {
                return "キーチェーンから API キーを読み込めません"
            }
            if KeychainStore.load() == nil {
                return "基本設定で Gemini API キーを保存してください"
            }
            if self.settingsWindow?.isKeyWindow == true || self.reviewWindow?.isKeyWindow == true {
                if AudioRecorder.authorizationStatus() != .authorized {
                    return "「権限・入力」でマイクを許可してください"
                }
                return "メモなどの入力欄を選んでから長押ししてください"
            }
            return nil
        }
        hotkeyMonitor.start()
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let badgeItem = NSMenuItem(title: "micu \(Self.versionLabel)    •    Google API 音声入力", action: nil, keyEquivalent: "")
        badgeItem.isEnabled = false
        menu.addItem(badgeItem)

        if KeychainStore.load() == nil {
            let item = NSMenuItem(title: "Gemini API キーを設定…", action: #selector(openSettingsAction), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        if hasKeyConflict {
            let item = NSMenuItem(title: "録音キーが重複しています。変更する…", action: #selector(openSettingsAction), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        let guideTitle = "操作: \(settings.triggerKey.shortName) キーを押しながら話す"
        let guideItem = NSMenuItem(title: guideTitle, action: nil, keyEquivalent: "")
        guideItem.isEnabled = false
        menu.addItem(guideItem)

        let englishGuideTitle = "英語モード: Shift + \(settings.triggerKey.shortName) を押しながら話す"
        let englishGuideItem = NSMenuItem(title: englishGuideTitle, action: nil, keyEquivalent: "")
        englishGuideItem.isEnabled = false
        menu.addItem(englishGuideItem)

        let micOK = AudioRecorder.authorizationStatus() == .authorized
        if !micOK || !VoiceInputSource.ready {
            let warnItem = NSMenuItem(title: "⚠ マイクと音声入力の設定を確認…", action: #selector(openPermissionsAction), keyEquivalent: "")
            warnItem.target = self
            menu.addItem(warnItem)
        }

        if let saved = audioRecovery.recording, !isProcessing && recordingStartedAt == nil {
            let time = DateFormatter.localizedString(from: saved.recordedAt, dateStyle: .none, timeStyle: .short)
            let mode = saved.modeDescription
            let retryItem = NSMenuItem(title: "↻ \(time) の音声を Gemini に再送して入力（\(mode)）", action: #selector(retryFailedAudioAction), keyEquivalent: "")
            retryItem.target = self
            menu.addItem(retryItem)
            let reviewItem = NSMenuItem(title: "↻ \(time) の音声を Gemini に再送して履歴に復元（\(mode)）", action: #selector(reviewFailedAudioAction), keyEquivalent: "")
            reviewItem.target = self
            menu.addItem(reviewItem)
        }

        menu.addItem(.separator())

        let polishItem = NSMenuItem(
            title: "Gemini で文章を整える",
            action: #selector(togglePolishAction),
            keyEquivalent: ""
        )
        polishItem.state = settings.enablePolish ? .on : .off
        polishItem.target = self
        menu.addItem(polishItem)

        let available = settings.enablePolish && settings.languagePreset == .japanese
        let formattingItem = NSMenuItem(
            title: "日本語の文章を整える",
            action: available ? #selector(toggleJapaneseFormattingAction) : nil,
            keyEquivalent: ""
        )
        formattingItem.state = settings.usesJapaneseFormatting ? .on : .off
        formattingItem.isEnabled = available
        formattingItem.target = self
        menu.addItem(formattingItem)

        let speed = NSMenuItem(
            title: "スピード優先（日本語）",
            action: settings.usesJapaneseFormatting ? #selector(toggleFastJapaneseAction) : nil,
            keyEquivalent: ""
        )
        speed.target = self
        speed.state = settings.usesJapaneseFormatting && settings.fastJapaneseInput ? .on : .off
        speed.isEnabled = settings.usesJapaneseFormatting
        menu.addItem(speed)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "設定を開く...", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let dictItem = NSMenuItem(title: "手動登録の辞書を開く…", action: #selector(openDictionaryAction), keyEquivalent: "")
        dictItem.target = self
        menu.addItem(dictItem)
        let learnedItem = NSMenuItem(title: "自動追加（Auto-added）…", action: #selector(openLearnedDictionary), keyEquivalent: "")
        learnedItem.target = self
        menu.addItem(learnedItem)
        if let last = history.first, last.mode == .normal, settings.enableEditLearning {
            let edit = NSMenuItem(title: "直前の入力を直して覚えさせる…", action: #selector(correctLastInput), keyEquivalent: "")
            edit.target = self
            menu.addItem(edit)
        }

        menu.addItem(.separator())

        let review = NSMenuItem(title: "履歴を見直す…", action: #selector(openHistoryReview), keyEquivalent: "")
        review.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        review.target = self
        menu.addItem(review)
        let recentHeader = NSMenuItem(title: "最近の文字起こし（⌥＋クリックで認識直後の文をコピー）", action: nil, keyEquivalent: "")
        recentHeader.isEnabled = false
        menu.addItem(recentHeader)

        if history.isEmpty {
            let emptyItem = NSMenuItem(title: "  まだ履歴はありません", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for item in history.prefix(5) {
                let preview = makePreview(item.finalText)
                let menuItem = NSMenuItem(
                    title: "  \(preview)",
                    action: #selector(copyHistoryItem(_:)),
                    keyEquivalent: ""
                )
                menuItem.target = self
                menuItem.representedObject = item.id as NSUUID
                menu.addItem(menuItem)
            }
        }

        if !history.isEmpty || audioRecovery.recording != nil {
            let clearItem = NSMenuItem(title: "履歴と失敗音声を消去", action: #selector(clearHistoryAndFailedAudioAction), keyEquivalent: "")
            if isProcessing || recordingStartedAt != nil {
                clearItem.title = "処理が終わると履歴を消去できます"
                clearItem.action = nil
                clearItem.isEnabled = false
            }
            clearItem.target = self
            menu.addItem(clearItem)
        }

        menu.addItem(.separator())

        updates.addMenuItems(to: menu)
        let quitItem = NSMenuItem(title: "micu Gemini を終了", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Hotkey Handling

    private func handleHotkeyAction(_ action: HotkeyAction) {
        switch action {
        case .none:
            break
        case .showGuidance(let message):
            if settingsWindow?.isKeyWindow == true {
                settingsModel?.lastTestedKey = settings.triggerKey
            }
            hudController.update(phase: .error("\(settings.triggerKey.shortName) を検出しました。\(message)"))
        case .startRecording(let mode):
            beginDictation(mode: mode)
        case .switchMode(let mode):
            activeDictationMode = mode
            if !isProcessing {
                hudController.updateRecordingMode(mode)
            }
        case .cancelRecording(let reason):
            let elapsed = recordingStartedAt.map { Date().timeIntervalSince($0) } ?? 0
            activeDictationMode = .normal
            activeFocusContext = nil
            recordingStartedAt = nil
            audioRecorder.cancel()
            updateStatusIcon(for: .idle)
            switch reason {
            case .chordedShortcut:
                if elapsed >= 2.0 {
                    hudController.update(phase: .error("他のキーやクリック操作により録音を中止しました"))
                } else {
                    hudController.update(phase: .idle)
                }
            case .focusLost:
                if elapsed >= 1.5 {
                    hudController.update(phase: .error("別のアプリに切り替わったため録音を中止しました"))
                } else {
                    hudController.update(phase: .idle)
                }
            case .tooShort:
                hudController.update(phase: .idle)
            case .userCancelled:
                hudController.update(phase: .error("録音を中止しました"))
            }
        case .finishRecording(let mode):
            activeDictationMode = .normal
            finishDictation(mode: mode)
        }
    }

    private func ensureGeminiKey() -> Bool {
        guard KeychainStore.load() != nil else {
            hudController.update(phase: .error("Gemini API キーを設定してください"))
            openSettingsWindow(initialTab: .general)
            return false
        }
        return true
    }

    private func beginDictation(mode: DictationMode) {
        guard !updates.blocksNewRecording else {
            hotkeyMonitor.forceReset()
            return
        }
        if IsSecureEventInputEnabled() {
            activeDictationMode = .normal
            activeFocusContext = nil
            recordingStartedAt = nil
            hotkeyMonitor.forceReset()
            hudController.update(phase: .error("パスワード入力欄やセキュア入力中は音声入力を利用できません"))
            return
        }

        if settingsWindow?.isKeyWindow == true || reviewWindow?.isKeyWindow == true {
            activeDictationMode = .normal
            activeFocusContext = nil
            recordingStartedAt = nil
            hotkeyMonitor.forceReset()
            return
        }

        guard ensureGeminiKey() else {
            activeDictationMode = .normal
            activeFocusContext = nil
            recordingStartedAt = nil
            hotkeyMonitor.forceReset()
            return
        }

        guard !isProcessing else {
            activeDictationMode = .normal
            activeFocusContext = nil
            recordingStartedAt = nil
            hotkeyMonitor.forceReset()
            hudController.update(phase: .error("前の入力を処理中です（Esc で中止できます）"))
            return
        }

        if hasKeyConflict {
            activeDictationMode = .normal
            activeFocusContext = nil
            recordingStartedAt = nil
            hotkeyMonitor.forceReset()
            hudController.update(phase: .error("別の micu と録音キーが重なるため、Gemini 版の録音を停止しました"))
            return
        }

        let authStatus = AudioRecorder.authorizationStatus()
        if authStatus == .notDetermined {
            activeDictationMode = .normal
            activeFocusContext = nil
            recordingStartedAt = nil
            hotkeyMonitor.forceReset()
            Task { @MainActor [weak self] in
                let granted = await AudioRecorder.requestPermission()
                self?.settingsModel?.refreshQuickStatuses()
                if granted {
                    self?.hudController.update(phase: .done("マイクを許可しました。もう一度長押しで話せます"))
                } else {
                    self?.hudController.update(phase: .error("マイクの許可が必要です"))
                    self?.openSettingsWindow(initialTab: .permissions)
                }
            }
            return
        }

        if authStatus != .authorized {
            activeDictationMode = .normal
            activeFocusContext = nil
            recordingStartedAt = nil
            hotkeyMonitor.forceReset()
            hudController.update(phase: .error("マイクの使用が許可されていません"))
            openSettingsWindow(initialTab: .permissions)
            return
        }

        activeDictationMode = mode
        activeFocusContext = PasteController.captureFocusContext()
        recordingStartedAt = Date()
        hudController.update(phase: .recording(elapsed: 0, level: 0, mode: mode))

        do {
            try audioRecorder.startRecording(ignoreInitialPeakSeconds: settings.playStartSound ? 0.16 : 0.0)
            stopObserving()
            if settings.playStartSound {
                startSoundPlayer.play(mode: mode)
            }
            updateStatusIcon(for: .recording(elapsed: 0, level: 0, mode: mode))
        } catch {
            activeDictationMode = .normal
            activeFocusContext = nil
            recordingStartedAt = nil
            hotkeyMonitor.forceReset()
            updateStatusIcon(for: .idle)
            hudController.update(phase: .error(error.localizedDescription))
        }
    }

    private func finishDictation(mode: DictationMode) {
        let targetFocus = activeFocusContext
        defer { activeFocusContext = nil }
        let elapsed = recordingStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        recordingStartedAt = nil

        guard !isProcessing else {
            audioRecorder.cancel()
            return
        }

        let captured: CapturedAudio
        do {
            captured = try audioRecorder.stopAndCapture()
        } catch AudioRecorderError.silentAudio {
            updateStatusIcon(for: .idle)
            if elapsed >= 1.5 {
                hudController.update(phase: .error("音声が検出されませんでした"))
            } else {
                hudController.update(phase: .idle)
            }
            return
        } catch {
            updateStatusIcon(for: .idle)
            hudController.update(phase: .error(error.localizedDescription))
            return
        }

        processCapturedAudio(
            fileURL: captured.fileURL,
            audioData: captured.data,
            mode: mode,
            targetFocus: targetFocus
        )
    }

    private func cancelProcessingIfActive() {
        guard isProcessing, let task = processingTask, processingFocusContext?.committing != true else { return }
        processingFocusContext?.invalidate()
        task.cancel()
    }

    private func processCapturedAudio(
        fileURL: URL,
        audioData: Data,
        mode: DictationMode,
        targetFocus: FocusContext?,
        attempt: AudioRecovery.Attempt = .new
    ) {
        stopObserving()
        isProcessing = true
        processingFocusContext = targetFocus
        let capturedAt = Date()
        var currentSettings = settings
        if attempt != .new, let saved = audioRecovery.recording {
            currentSettings.languagePreset = saved.language
        }
        updateStatusIcon(for: .transcribing(mode: mode))
        hudController.update(phase: .transcribing(mode: mode))

        processingTask = Task { @MainActor [weak self] in
            defer {
                try? FileManager.default.removeItem(at: fileURL)
                targetFocus?.invalidate()
                self?.processingFocusContext = nil
                self?.isProcessing = false
                self?.processingTask = nil
                self?.updateStatusIcon(for: .idle)
            }
            guard let self else { return }

            do {
                try Task.checkCancellation()
                guard !IsSecureEventInputEnabled() else { throw CancellationError() }
                guard let key = KeychainStore.load() else { throw GeminiClientError.missingAPIKey }
                let pipeline = GeminiPipeline(apiKey: key)
                defer {
                    if let record = pipeline.usageRecord { try? self.usageStore.record(record) }
                }
                let manual = try? self.dictionaryStore.loadEntries()
                let entries = manual ?? []
                let learned: [DictionaryEntry] = if currentSettings.enableEditLearning, mode == .normal, manual != nil {
                    Array(self.learnedDictionary.merged(with: entries).dropFirst(entries.count))
                } else { [] }
                let outcome = try await pipeline.execute(
                    audioFileURL: fileURL,
                    mode: mode,
                    settings: currentSettings,
                    entries: entries,
                    learnedEntries: learned,
                    onStageChange: { [weak self] phase in
                        await MainActor.run {
                            self?.updateStatusIcon(for: phase)
                            self?.hudController.update(phase: phase)
                        }
                    }
                )

                try Task.checkCancellation()

                if case .retryToHistory = attempt {
                    self.appendHistory(rawText: outcome.rawText, finalText: outcome.finalText, mode: mode, wasPolished: outcome.wasPolished)
                    self.reviewModel.review.search("")
                    if let latest = self.history.first { self.reviewModel.review.select(latest.id) }
                    self.audioRecovery.succeeded(attempt: attempt)
                    self.openHistoryReview()
                    self.hudController.update(phase: .done("履歴に復元しました"))
                    return
                }

                var observer: EditObservation?
                if currentSettings.enableEditLearning, self.settings.enableEditLearning, mode == .normal,
                   targetFocus?.matchesFocus == true, let target = NSWorkspace.shared.frontmostApplication {
                    self.lastLearningTarget = target
                    observer = EditObservation(target: target, text: outcome.finalText)
                }
                let pasteResult = await PasteController.paste(
                    text: outcome.finalText,
                    restoreClipboard: currentSettings.restoreClipboard,
                    expectedFocus: targetFocus
                )

                if case .cancelled = pasteResult {
                    self.audioRecovery.failed(data: audioData, mode: mode, language: currentSettings.languagePreset, attempt: attempt, at: capturedAt)
                    self.hudController.update(phase: .error("処理を中止しました（メニューから再処理できます）"))
                    return
                }

                self.audioRecovery.succeeded(attempt: attempt)
                self.appendHistory(
                    rawText: outcome.rawText,
                    finalText: outcome.finalText,
                    mode: mode,
                    wasPolished: outcome.wasPolished
                )

                switch pasteResult {
                case .submitted:
                    if let observer, self.settings.enableEditLearning { self.observeEdit(observer) }
                    self.hudController.update(phase: .done(mode == .english ? "英文を入力先に送りました" : "文章を入力先に送りました"))
                case .copiedForManualPaste:
                    self.hudController.update(phase: .done("コピーしました。⌘V で貼り付けてください"))
                case .unconfirmed:
                    self.hudController.update(phase: .error("入力結果を確認してください。未入力ならメニューの履歴からコピーできます"))
                case .clipboardWriteFailed:
                    self.hudController.update(phase: .error("クリップボードへの書き込みに失敗しました（メニューの履歴からコピーできます）"))
                case .skippedSecureInput:
                    self.hudController.update(phase: .error("パスワード入力欄に切り替わったため入力を中止しました（メニューの履歴からコピーできます）"))
                case .skippedFocusChanged:
                    self.hudController.update(phase: .error("入力先が変わったため中止しました。メニューの履歴からコピーできます"))
                case .skippedClipboardProtected:
                    self.hudController.update(phase: .error("自動入力できませんでした。クリップボードを保護しました。メニューの履歴からコピーできます"))
                case .cancelled:
                    break
                }
            } catch is CancellationError {
                self.audioRecovery.failed(data: audioData, mode: mode, language: currentSettings.languagePreset, attempt: attempt, at: capturedAt)
                self.hudController.update(phase: .error("処理を中止しました（メニューから再処理できます）"))
            } catch LocalDictationError.emptyTranscript {
                self.hudController.update(phase: .error("音声が聞き取れませんでした"))
            } catch {
                self.audioRecovery.failed(data: audioData, mode: mode, language: currentSettings.languagePreset, attempt: attempt, at: capturedAt)
                self.hudController.update(phase: .error("\(error.localizedDescription)（メニューから再処理できます）"))
            }
        }
    }

    // MARK: - Helpers & Actions

    private func stopObserving() {
        observation?.cancel()
        observation = nil
    }

    private func observeEdit(_ observer: EditObservation) {
        stopObserving()
        observation = Task { @MainActor [weak self] in
            guard let entry = await observer.correction(), !Task.isCancelled, let self,
                  self.settings.enableEditLearning else { return }
            do {
                let manual = try self.dictionaryStore.loadEntries()
                if try self.learnedDictionary.add(entry, manual: manual) {
                    self.settingsModel?.refreshLearned()
                    self.hudController.update(phase: .done("辞書の「自動追加」に1語覚えました"))
                }
            } catch {
                self.hudController.update(phase: .error("自動追加に保存できません。辞書をご確認ください"))
            }
        }
    }

    private func appendHistory(rawText: String, finalText: String, mode: DictationMode, wasPolished: Bool) {
        let item = HistoryItem(rawText: rawText, finalText: finalText, mode: mode, wasPolished: wasPolished)
        reviewModel.review.append(item)
    }

    private func makePreview(_ text: String) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if oneLine.count <= 28 {
            return oneLine
        }
        return String(oneLine.prefix(28)) + "…"
    }

    private func updateStatusIcon(for phase: AppPhase) {
        guard let button = statusItem?.button else { return }
        let image = MenuBarIcon.image(for: phase)
        button.image = image
        button.setAccessibilityLabel(image.accessibilityDescription)
    }

    @objc private func retryFailedAudioAction() { retryFailedAudio(attempt: .retryToInput) }

    @objc private func reviewFailedAudioAction() { retryFailedAudio(attempt: .retryToHistory) }

    private func retryFailedAudio(attempt: AudioRecovery.Attempt) {
        guard !updates.blocksNewRecording, !isProcessing, recordingStartedAt == nil, let saved = audioRecovery.recording else { return }
        guard ensureGeminiKey() else { return }
        do {
            let fileURL = try AudioRecorder.writeTemporaryAudioFile(from: saved.data)
            let targetFocus: FocusContext?
            if case .retryToHistory = attempt { targetFocus = nil }
            else { targetFocus = PasteController.captureFocusContext() }
            processCapturedAudio(
                fileURL: fileURL,
                audioData: saved.data,
                mode: saved.mode,
                targetFocus: targetFocus,
                attempt: attempt
            )
        } catch {
            hudController.update(phase: .error("音声データの再準備に失敗しました: \(error.localizedDescription)"))
        }
    }

    @objc private func clearHistoryAndFailedAudioAction() {
        guard !isProcessing, recordingStartedAt == nil else {
            hudController.update(phase: .error("処理が終わってから履歴を消去してください"))
            return
        }
        stopObserving()
        lastLearningTarget = nil
        settingsModel?.clearCorrection()
        reviewWindow?.close()
        reviewModel.review.clear()
        audioRecovery.clear()
        hudController.update(phase: .done("履歴と失敗音声を消去しました"))
    }

    @objc private func togglePolishAction() {
        settings.enablePolish.toggle()
        settings.save()
        if let settingsModel {
            settingsModel.settings.enablePolish = settings.enablePolish
        }
        let message = settings.enablePolish
            ? "文章の整形をオンにしました"
            : "文字起こしのみにしました"
        hudController.update(phase: .done(message))
    }

    @objc private func toggleJapaneseFormattingAction() {
        settings.enableJapaneseFormatting.toggle()
        settings.save()
        settingsModel?.settings.enableJapaneseFormatting = settings.enableJapaneseFormatting
        hudController.update(phase: .done(settings.enableJapaneseFormatting ? "日本語の文章を整えます" : "日本語の追加補正をオフにしました"))
    }

    @objc private func toggleFastJapaneseAction() {
        settings.fastJapaneseInput.toggle()
        settings.save()
        settingsModel?.settings.fastJapaneseInput = settings.fastJapaneseInput
        hudController.update(phase: .done(settings.fastJapaneseInput ? "日本語入力をスピード優先にしました" : "日本語入力を標準に戻しました"))
    }

    @objc private func openSettingsAction() {
        openSettingsWindow(initialTab: .general)
    }

    @objc private func openPermissionsAction() {
        openSettingsWindow(initialTab: .permissions)
    }

    @objc private func openLearnedDictionary() {
        let target = lastLearningTarget ?? NSWorkspace.shared.frontmostApplication
        openSettingsWindow(initialTab: .dictionary)
        settingsModel?.showLearned = true
        settingsModel?.selectLearningTarget(target)
        settingsModel?.refreshLearned()
    }

    @objc private func correctLastInput() {
        guard let last = history.first, last.mode == .normal, settings.enableEditLearning else { return }
        openLearnedDictionary()
        settingsModel?.beginCorrection(last.finalText)
    }

    @objc private func openDictionaryAction() {
        try? dictionaryStore.ensureDefaultFileExists()
        NSWorkspace.shared.open(dictionaryStore.fileURL)
    }

    @objc private func copyHistoryItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let item = history.first(where: { $0.id == id }) else { return }
        let raw = NSApp.currentEvent?.modifierFlags.contains(.option) == true
        guard PasteController.writeCurrentHostOnlyString(raw ? item.rawText : item.finalText) != nil else {
            hudController.update(phase: .error("履歴をコピーできませんでした"))
            return
        }
        hudController.update(phase: .done(raw ? "認識直後の文字をコピーしました" : "履歴をコピーしました"))
    }

    @objc private func openHistoryReview() {
        if let window = reviewWindow {
            activateWindow(window)
            return
        }
        reviewModel.learningEnabled = settings.enableEditLearning
        if let latest = history.first { reviewModel.review.select(latest.id) }
        let view = HistoryReviewView(model: reviewModel, copy: { text in
            PasteController.writeCurrentHostOnlyString(text) != nil
        }, learn: { [weak self] entry in
            guard let self, self.settings.enableEditLearning else { return false }
            let added = try self.learnedDictionary.add(entry, manual: self.dictionaryStore.loadEntries())
            if added { self.settingsModel?.refreshLearned() }
            return added
        })
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "micu \(Self.versionLabel)　履歴を見直す"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.delegate = self
        window.center()
        reviewWindow = window
        activateWindow(window)
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    private func activateWindow(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak window] in
            guard let window, window.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func openSettingsWindow(initialTab: SettingsTab = .general) {
        if let existing = settingsWindow {
            settingsModel?.isWindowVisible = true
            settingsModel?.settings = settings
            settingsModel?.selectedTab = initialTab
            settingsModel?.refreshAllStatuses()
            settingsModel?.reloadDictionary(force: false)
            activateWindow(existing)
            return
        }

        let model = SettingsModel(
            settings: settings,
            dictionaryStore: dictionaryStore,
            learnedDictionary: learnedDictionary,
            initialTab: initialTab,
            onSettingsChanged: { [weak self] updated in
                guard let self else { return }
                self.settings = updated
                self.reviewModel.learningEnabled = updated.enableEditLearning
                if !updated.enableEditLearning {
                    self.stopObserving()
                    self.lastLearningTarget = nil
                    self.settingsModel?.clearCorrection()
                }
                self.hotkeyMonitor.update(
                    triggerKey: updated.triggerKey,
                    minRecordingSeconds: updated.minRecordingSeconds
                )
            },
            openHistoryReview: { [weak self] in self?.openHistoryReview() },
            onPreviewStartSound: { [weak self] in
                self?.startSoundPlayer.play(mode: .normal)
            }
        )
        model.keyAvailabilityChanged = { [weak self] available in
            guard let self else { return }
            self.hotkeyMonitor.forceReset()
            if !available { self.cancelProcessingIfActive() }
        }
        self.settingsModel = model

        let hosting = NSHostingController(rootView: SettingsView(model: model))
        let window = NSWindow(contentViewController: hosting)
        window.title = "micu \(Self.versionLabel) 設定"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        self.settingsWindow = window
        activateWindow(window)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settingsWindow {
            settingsModel?.isWindowVisible = false
            settingsModel?.handleWindowDidClose()
            settingsModel?.clearCorrection()
            if reviewWindow == nil { NSApp.setActivationPolicy(.accessory) }
        } else if window === reviewWindow {
            reviewWindow = nil
            reviewModel.review.search("")
            reviewModel.review.uncheckAll()
            if settingsWindow?.isVisible != true { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
