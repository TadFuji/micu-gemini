// SPDX-License-Identifier: MIT

import AppKit
import AVFoundation
import SwiftUI
import MicuCore

enum SettingsTab: Hashable {
    case general
    case dictionary
    case permissions
    case usage
}

@MainActor
final class SettingsModel: ObservableObject {
    @Published var selectedTab: SettingsTab
    @Published var settings: AppSettings

    @Published var showLearned = false
    @Published var learned: [DictionaryEntry] = []
    @Published var lastRemovedLearned: DictionaryEntry?
    @Published var learningMessage = ""
    @Published var learningError = false
    @Published var learningTarget = ""
    @Published var availableTargets: [String: String] = [:]
    @Published var targetAllowed = false
    @Published var allApplicationsAllowed = false
    @Published var originalText = ""
    @Published var correctedText = ""

    @Published var dictionaryRawText: String = ""
    @Published var quickTermInput: String = ""
    @Published var dictionaryEntryCount: Int = 0
    @Published var dictionaryStatusMessage: String = ""
    @Published var dictionaryStatusIsError: Bool = false

    @Published var micAuthorized: Bool = false
    @Published var inputSourceReady = false
    @Published var inputSetupMessage = ""
    @Published var checkingInput = false
    @Published var otherRecordingKeys: Set<TriggerKey> = []
    @Published var apiKeyInput = ""
    var keyAvailabilityChanged: ((Bool) -> Void)?
    @Published var hasSavedKey = false
    @Published var lastTestedKey: TriggerKey?
    @Published var usage = UsageDashboardSummary.empty
    private var connectionTest: Task<Void, Never>?
    var newKey: String { apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines) }
    @Published var apiStatus = ""
    @Published var testing = false
    var isWindowVisible = true
    private let dictionaryStore: DictionaryStore
    private let learnedDictionary: LearnedDictionary
    private let onSettingsChanged: (AppSettings) -> Void
    let openHistoryReview: () -> Void
    private let onPreviewStartSound: () -> Void
    private var loadedDictionaryText = ""
    private var loadedFileFingerprint: DictionaryStore.FileFingerprint?
    private var confirmedOverwriteFingerprint: DictionaryStore.FileFingerprint?
    @Published var showDictionaryConflict = false
    var dictionaryImportWarning: String {
        let skipped = Set(dictionaryStore.migrationWarnings + learnedDictionary.migrationWarnings)
        guard !skipped.isEmpty else { return "" }
        return "一部の旧辞書を読み込めませんでした（\(skipped.sorted().joined(separator: "、"))）。原本は残っています。次の起動時に再試行します。"
    }
    var hasUnsavedDictionaryChanges: Bool { dictionaryRawText != loadedDictionaryText }
    init(settings: AppSettings, dictionaryStore: DictionaryStore, learnedDictionary: LearnedDictionary, initialTab: SettingsTab = .general, onSettingsChanged: @escaping (AppSettings) -> Void, openHistoryReview: @escaping () -> Void = {}, onPreviewStartSound: @escaping () -> Void = {}) {
        self.settings = settings; self.dictionaryStore = dictionaryStore; self.learnedDictionary = learnedDictionary
        self.selectedTab = initialTab; self.onSettingsChanged = onSettingsChanged
        self.openHistoryReview = openHistoryReview; self.onPreviewStartSound = onPreviewStartSound
        reloadDictionary(force: true); refreshAllStatuses()
    }
    func applySettingsChange() {
        settings.save()
        onSettingsChanged(settings)
    }

    func selectLearningTarget(_ target: NSRunningApplication?) {
        var apps = [String: String]()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier, let name = app.localizedName {
                apps[id] = name
            }
        }
        availableTargets = apps
        if let id = target?.bundleIdentifier, apps[id] != nil { learningTarget = id }
        if apps[learningTarget] == nil { learningTarget = "" }
        checkLearningAccess()
    }

    func checkLearningAccess() {
        let all = EditAccess.allAllowed
        if all != allApplicationsAllowed { allApplicationsAllowed = all }
        let allowed = !learningTarget.isEmpty && EditAccess.allowed(learningTarget)
        if allowed != targetAllowed { targetAllowed = allowed }
    }

    func refreshLearned() {
        do {
            learned = try learnedDictionary.entries().reversed()
            learningMessage = ""
            learningError = false
        } catch {
            learningError = true
            learningMessage = "自動追加の辞書を読み込めません。保存済みのファイルは変更していません。"
        }
    }

    func removeLearned(_ entry: DictionaryEntry) {
        do {
            guard try learnedDictionary.entries().contains(entry) else {
                refreshLearned()
                learningError = true
                learningMessage = "この単語は既に変更または削除されています。"
                return
            }
            try learnedDictionary.remove(entry)
            refreshLearned()
            lastRemovedLearned = entry
        } catch {
            learningError = true
            learningMessage = "この単語を削除できませんでした。"
        }
    }

    func undoRemoveLearned() {
        guard let entry = lastRemovedLearned else { return }
        do {
            guard try learnedDictionary.add(entry, manual: dictionaryStore.loadEntries()) else {
                learningError = true
                learningMessage = "既存の登録と重なるか、辞書の上限に達しているため元に戻せません。"
                return
            }
            lastRemovedLearned = nil
            refreshLearned()
        } catch {
            learningError = true
            learningMessage = "元に戻せませんでした。辞書の状態をご確認ください。"
        }
    }

    func beginCorrection(_ text: String) {
        correctedText = text
        originalText = text
    }

    func clearCorrection() {
        originalText = ""
        correctedText = ""
    }

    var correction: DictionaryEntry? {
        EditLearning.candidate(original: originalText, edited: correctedText)
    }

    func saveCorrection() {
        guard settings.enableEditLearning, let entry = correction else { return }
        do {
            let added = try learnedDictionary.add(entry, manual: dictionaryStore.loadEntries())
            refreshLearned()
            learningMessage = added ? "自動追加に「\(entry.term)」を登録しました。" : "既存の登録と重なるか、辞書の上限に達しています。"
        } catch {
            learningError = true
            learningMessage = "保存できませんでした。辞書の状態をご確認ください。"
        }
        clearCorrection()
    }

    func previewStartSound() {
        onPreviewStartSound()
    }

    func reloadDictionary(force: Bool = false) {
        guard force || !hasUnsavedDictionaryChanges else { return }
        do {
            let snapshot = try dictionaryStore.readSnapshot()
            guard force || snapshot.fingerprint != loadedFileFingerprint else { return }
            dictionaryRawText = snapshot.text
            loadedDictionaryText = snapshot.text
            loadedFileFingerprint = snapshot.fingerprint
            confirmedOverwriteFingerprint = nil
            dictionaryEntryCount = DictionaryStore.parse(text: snapshot.text).count
            dictionaryStatusIsError = false
            dictionaryStatusMessage = dictionaryStore.migratedFromLegacy ? "旧版の辞書を共通辞書に引き継ぎました。" : ""
        } catch {
            dictionaryStatusIsError = true
            dictionaryStatusMessage = "辞書の読み込みに失敗しました。原本を確認してから再読込してください。"
        }
    }

    func refreshSharedDictionary() {
        guard isWindowVisible, selectedTab == .dictionary else { return }
        reloadDictionary()
        if showLearned { refreshLearned() }
    }

    @discardableResult
    func saveDictionary(overwrite: Bool = false) -> Bool {
        guard let expected = overwrite ? confirmedOverwriteFingerprint : loadedFileFingerprint else {
            dictionaryStatusIsError = true
            dictionaryStatusMessage = "辞書を再読込してから保存してください。"
            return false
        }
        do {
            loadedFileFingerprint = try dictionaryStore.saveRawText(dictionaryRawText, ifUnchanged: expected)
            loadedDictionaryText = dictionaryRawText
            confirmedOverwriteFingerprint = nil
            dictionaryEntryCount = DictionaryStore.parse(text: dictionaryRawText).count
            dictionaryStatusIsError = false
            dictionaryStatusMessage = "共通辞書を保存しました（\(dictionaryEntryCount) 語）。"
            return true
        } catch DictionaryStore.SaveError.changedOnDisk {
            confirmedOverwriteFingerprint = dictionaryStore.currentFileFingerprint()
            showDictionaryConflict = confirmedOverwriteFingerprint != nil
            dictionaryStatusMessage = "別の場所で辞書が更新されました。編集中の内容は残っています。"
        } catch DictionaryStore.SaveError.tooManyTerms {
            dictionaryStatusMessage = "登録できるのは \(DictionaryStore.maxTerms) 語までです。変更は保存していません。"
        } catch {
            dictionaryStatusMessage = "辞書の保存に失敗しました。\(error.localizedDescription)"
        }
        dictionaryStatusIsError = true
        return false
    }

    func addQuickTerm() {
        let trimmed = quickTermInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if hasUnsavedDictionaryChanges && !saveDictionary() { return }

        do {
            let added = try dictionaryStore.appendTerm(trimmed)
            reloadDictionary(force: true)
            if added {
                quickTermInput = ""
                dictionaryStatusIsError = false
                dictionaryStatusMessage = "「\(trimmed)」を辞書に追加しました。"
            } else {
                dictionaryStatusIsError = true
                dictionaryStatusMessage = "すでに登録済みか、上限（\(DictionaryStore.maxTerms) 語）に達しています。"
            }
        } catch {
            dictionaryStatusIsError = true
            dictionaryStatusMessage = "追加に失敗しました: \(error.localizedDescription)"
        }
    }

    func openDictionaryFile() {
        try? dictionaryStore.ensureDefaultFileExists()
        NSWorkspace.shared.open(dictionaryStore.fileURL)
    }

    func revealDictionaryInFinder() {
        try? dictionaryStore.ensureDefaultFileExists()
        NSWorkspace.shared.activateFileViewerSelecting([dictionaryStore.fileURL])
    }

    var dictionaryFilePath: String {
        dictionaryStore.fileURL.path
    }

    func refreshQuickStatuses() {
        micAuthorized = AudioRecorder.authorizationStatus() == .authorized
        inputSourceReady = VoiceInputSource.ready
        otherRecordingKeys = AppDelegate.otherRecordingKeys()
    }
    func refreshAllStatuses() {
        refreshQuickStatuses()
        hasSavedKey = KeychainStore.load() != nil
    }

    func refreshUsage() { usage = UsageStore().summary() }

    func handleWindowDidClose() {
        lastTestedKey = nil
        connectionTest?.cancel()
        connectionTest = nil
        testing = false
        apiKeyInput = ""
        apiStatus = ""
    }

    func saveKey() {
        guard !newKey.isEmpty, !testing else { return }
        do {
            try KeychainStore.save(apiKey: newKey)
            apiKeyInput = ""
            hasSavedKey = true
            keyAvailabilityChanged?(true)
            apiStatus = "キーを保存しました。"
        } catch {
            apiStatus = error.localizedDescription
        }
    }

    func deleteKey() {
        do {
            try KeychainStore.delete()
            apiKeyInput = ""
            hasSavedKey = false
            keyAvailabilityChanged?(false)
            apiStatus = "この Mac からキーを削除しました。"
        } catch {
            apiStatus = error.localizedDescription
        }
    }

    func testKey() {
        guard !testing, let candidate = newKey.isEmpty ? KeychainStore.load() : newKey else { return }
        testing = true
        apiStatus = ""
        let isDraft = !newKey.isEmpty
        connectionTest = Task { @MainActor in
            defer {
                if !Task.isCancelled { testing = false }
            }
            do {
                try await GeminiClient().verifyAPIKey(candidate)
                guard !Task.isCancelled else { return }
                apiStatus = isDraft ? "接続できました。「保存」でこのキーを使えます。" : "保存済みのキーで接続できました。"
            } catch {
                guard !Task.isCancelled else { return }
                apiStatus = error.localizedDescription
            }
        }
    }

    func requestMicrophonePermission() {
        let status = AudioRecorder.authorizationStatus()
        if status == .notDetermined {
            Task { @MainActor [weak self] in
                _ = await AudioRecorder.requestPermission()
                self?.refreshQuickStatuses()
            }
        } else {
            openPrivacySettings(anchor: "Privacy_Microphone")
        }
    }

    func installVoiceInput() {
        guard !checkingInput else { return }
        checkingInput = true
        inputSetupMessage = "入力ソースを追加しています…"
        Task { @MainActor in
            defer { checkingInput = false }
            do {
                inputSetupMessage = try await VoiceInputSource.install()
            } catch {
                inputSetupMessage = "入力ソースを追加できませんでした。\(error.localizedDescription)"
            }
            refreshQuickStatuses()
        }
    }

    func checkVoiceInput() {
        guard !checkingInput else { return }
        checkingInput = true
        Task { @MainActor in
            inputSetupMessage = await VoiceInputSource.checkInsertion()
            checkingInput = false
        }
    }

    private func openPrivacySettings(anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @State private var confirmKeyDeletion = false
    @FocusState private var editingAPIKey: Bool
    var body: some View {
        TabView(selection: $model.selectedTab) {
            generalTab.tag(SettingsTab.general).tabItem { Label("基本設定", systemImage: "slider.horizontal.3") }
            dictionaryTab.tag(SettingsTab.dictionary).tabItem { Label("自分の辞書", systemImage: "book.closed") }
            permissionsTab.tag(SettingsTab.permissions).tabItem { Label("権限・入力", systemImage: "lock.shield") }
            usageTab.tag(SettingsTab.usage).tabItem { Label("使用量", systemImage: "chart.bar") }
        }
        .padding(16)
        .frame(width: 620, height: 610)
        .onAppear { model.refreshAllStatuses() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if model.isWindowVisible { model.refreshQuickStatuses() }
        }
    }
    private var generalTab: some View {
        Form {
            Section {
                HStack {
                    Label(model.hasSavedKey ? "API キーを保存済み" : "Gemini API キー", systemImage: model.hasSavedKey ? "checkmark.circle.fill" : "key")
                        .font(.headline)
                    Spacer()
                    Link("Google AI Studio で取得 ↗", destination: URL(string: "https://aistudio.google.com/apikey")!)
                }
                Text("音声は Google に送信します。文章の整形と英訳では文字起こし結果も送ります。API 利用料がかかる場合があります。")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                HStack {
                    SecureField(model.hasSavedKey ? "変更するときだけ新しいキーを入力" : "キーを貼り付ける", text: $model.apiKeyInput)
                        .textFieldStyle(.roundedBorder).disabled(model.testing)
                        .focused($editingAPIKey)
                        .onSubmit { model.saveKey(); editingAPIKey = false }
                    Button("保存") { model.saveKey(); editingAPIKey = false }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.newKey.isEmpty || model.testing)
                    Button(model.testing ? "接続中…" : "接続テスト") { model.testKey() }
                        .disabled(model.testing || (!model.hasSavedKey && model.newKey.isEmpty))
                    if model.hasSavedKey {
                        Button("削除", role: .destructive) { confirmKeyDeletion = true }
                            .disabled(model.testing)
                            .confirmationDialog("この Mac の micu Gemini から API キーを削除しますか？", isPresented: $confirmKeyDeletion) {
                                Button("キーを削除", role: .destructive) { model.deleteKey() }
                                Button("キャンセル", role: .cancel) {}
                            }
                    }
                }
                Text("キーはこの Mac のキーチェーンに保存します。接続テストは Google にモデル情報を問い合わせます。音声や文章は送りません。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !model.apiStatus.isEmpty { Text(model.apiStatus).font(.callout).textSelection(.disabled) }
                if KeychainStore.lastLoadFailed { Text("キーを読み込めません。キーチェーンへのアクセスを確認してください。").foregroundStyle(.orange) }
                if !model.micAuthorized || !model.inputSourceReady {
                    HStack {
                        Label("マイクと自動入力の準備", systemImage: "mic")
                        Spacer()
                        Button("権限・入力を開く") { model.selectedTab = .permissions }
                    }
                }
            }
            Section("操作と言語") {
                Group {
                    if KeychainStore.lastLoadFailed {
                        Text("キーチェーンから API キーを読み込めると録音できます。")
                    } else if !model.hasSavedKey {
                        Text("録音するには、上の Gemini API キーを保存してください。")
                    } else if !model.micAuthorized {
                        Text("「権限・入力」でマイクを許可すると録音できます。")
                    } else {
                        Text("メモなどの入力欄で \(model.settings.triggerKey.shortName) を押したまま話し、離すと文字起こしします。Shift を加えると英訳します。")
                    }
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                Picker("録音キー", selection: $model.settings.triggerKey) {
                    ForEach(TriggerKey.allCases) { key in
                        Text(key.displayName).tag(key)
                    }
                }.onChange(of: model.settings.triggerKey) { _, _ in
                    model.lastTestedKey = nil
                    model.applySettingsChange()
                }
                if editingAPIKey {
                    HStack {
                        Text("API キーの入力中は録音キーの確認を休止します。").font(.caption)
                        Spacer()
                        Button("入力欄を離れる") { editingAPIKey = false }.controlSize(.small)
                    }
                } else if model.lastTestedKey == model.settings.triggerKey {
                    Label("\(model.settings.triggerKey.shortName) の長押しを検出しました。録音・送信はしていません。", systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(.green)
                } else {
                    Text("この画面で \(model.settings.triggerKey.shortName) を長押しすると、録音せずにキーを確認できます。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.settings.triggerKey == .functionKey {
                    Text("Fn キーは macOS の入力ソース切替などと競合する場合があります。") .font(.caption).foregroundStyle(.secondary)
                }
                if model.otherRecordingKeys.contains(model.settings.triggerKey) {
                    Text("別の micu と録音キーが同じです。Gemini 版を使うには別のキーを選んでください。") .font(.caption).foregroundStyle(.orange)
                }
                Picker("話す言語", selection: $model.settings.languagePreset) {
                    ForEach(LanguagePreset.allCases) { language in Text(language.displayName).tag(language) }
                }.onChange(of: model.settings.languagePreset) { _, _ in model.applySettingsChange() }
                HStack {
                    Toggle("録音開始時に音を鳴らす", isOn: $model.settings.playStartSound).onChange(of: model.settings.playStartSound) { _, _ in model.applySettingsChange() }
                    Button("試聴") { model.previewStartSound() }.controlSize(.small)
                }
            }
            Section("文章の仕上げ") {
                Toggle("Gemini で文章を整える", isOn: $model.settings.enablePolish).onChange(of: model.settings.enablePolish) { _, _ in model.applySettingsChange() }
                Toggle("日本語の句読点・段落を調整する", isOn: $model.settings.enableJapaneseFormatting).disabled(!model.settings.enablePolish || model.settings.languagePreset != .japanese).onChange(of: model.settings.enableJapaneseFormatting) { _, _ in model.applySettingsChange() }
                Toggle("文脈から誤変換と言い直しを直す", isOn: $model.settings.enableJapaneseCorrections).disabled(!model.settings.usesJapaneseFormatting).onChange(of: model.settings.enableJapaneseCorrections) { _, _ in model.applySettingsChange() }
                Toggle("声で改行と箇条書きを入力", isOn: $model.settings.enableSpokenLayout).disabled(!model.settings.usesJapaneseFormatting).onChange(of: model.settings.enableSpokenLayout) { _, _ in model.applySettingsChange() }
                Text("「次の行」「新しい段落」「箇条書き、一つ目」などと話して入力できます。") .font(.caption).foregroundStyle(.secondary)
                Toggle("スピード優先（日本語）", isOn: $model.settings.fastJapaneseInput).disabled(!model.settings.usesJapaneseFormatting).onChange(of: model.settings.fastJapaneseInput) { _, _ in model.applySettingsChange() }
                Text("オンにすると Gemini による追加の文章整形を省きます。") .font(.caption).foregroundStyle(.secondary)
                Toggle("修正から辞書に自動追加", isOn: $model.settings.enableEditLearning).onChange(of: model.settings.enableEditLearning) { _, _ in model.applySettingsChange() }
                Toggle("自動入力できないときは既存のクリップボードを保護する", isOn: $model.settings.restoreClipboard).onChange(of: model.settings.restoreClipboard) { _, _ in model.applySettingsChange() }
            }
            Section("送信とモデル") {
                Text("文字起こしには Gemini Transcribe 1 を使います。下の設定をオンにすると、Apple 版で今後追加する語も含め、共通辞書の登録語や置換ルールを認識や整形のために Google に送ります。") .font(.caption).fixedSize(horizontal: false, vertical: true)
                Toggle("共通辞書の単語を Google に送る", isOn: $model.settings.sendDictionaryHints).onChange(of: model.settings.sendDictionaryHints) { _, _ in model.applySettingsChange() }
                TextField("整形モデル", text: $model.settings.polishModel).onChange(of: model.settings.polishModel) { _, _ in model.applySettingsChange() }
                Button("整形モデルを初期値に戻す") { model.settings.polishModel = AppSettings.defaultPolishModel; model.applySettingsChange() }
            }
        }.formStyle(.grouped)
    }

    private var usageTab: some View {
        Form {
            Section("この Mac での音声入力") {
                usageRow("今日", model.usage.today)
                usageRow("今月", model.usage.thisMonth)
                usageRow("保存期間全体", model.usage.allTime)
                Text("文字起こしと続く整形を合わせて1回と数えます。API の応答から取得したトークン数を表示します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("使用量の記録") {
                Text("日時、モデル名、トークン数を最大5,000回分、この Mac に記録します。記録に音声、本文、API キーは含みません。")
                Text("通信失敗などで記録されない利用分もあります。実際の利用状況と請求額は Google で確認してください。")
                HStack {
                    Link("Google AI Studio を開く ↗", destination: URL(string: "https://aistudio.google.com/usage")!)
                    Spacer()
                    Button("更新") { model.refreshUsage() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshUsage() }
    }

    private func usageRow(_ label: String, _ bucket: UsageBucketSummary) -> some View {
        LabeledContent(label) {
            Text("\(bucket.requestCount.formatted()) 回　\(bucket.totalTokens.formatted()) トークン")
                .monospacedDigit()
        }
    }

    private var dictionaryTab: some View {
        VStack(spacing: 9) {
            Label("このMacの Apple Intelligence 版と Gemini 版で、登録・変更・削除が反映されます。", systemImage: "books.vertical")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !model.dictionaryImportWarning.isEmpty {
                Text(model.dictionaryImportWarning).font(.caption).foregroundStyle(.orange)
            }
            Picker("辞書の種類", selection: $model.showLearned) {
                Text(model.hasUnsavedDictionaryChanges ? "手動登録（未保存）" : "手動登録").tag(false)
                Text("自動追加（Auto-added）").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            if model.showLearned {
                LearnedDictionaryView(model: model)
            } else {
                manualDictionary
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { model.refreshSharedDictionary() }
        .onChange(of: model.showLearned) { _, _ in model.refreshSharedDictionary() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshSharedDictionary()
        }
        .alert("別の場所で共通辞書が更新されました", isPresented: $model.showDictionaryConflict) {
            Button("キャンセル", role: .cancel) {}
            Button("上書きする", role: .destructive) { model.saveDictionary(overwrite: true) }
        } message: {
            Text("上書きすると、もう一方のアプリやエディタでの変更が失われます。両方残すには、キャンセルして編集中の内容をコピーし、再読込してから追加してください。")
        }
    }

    private var manualDictionary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("登録語数: \(model.dictionaryEntryCount) / \(DictionaryStore.maxTerms) 語")
                    .font(.headline)
                if model.hasUnsavedDictionaryChanges {
                    Text("（未保存）")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("エディタで開く") {
                    model.openDictionaryFile()
                }
                Button("Finder で表示") {
                    model.revealDictionaryInFinder()
                }
            }

            HStack(spacing: 8) {
                TextField("単語を追加（例: micu Gemini または 誤変換 => 正しい表記）", text: $model.quickTermInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        model.addQuickTerm()
                    }
                Button("追加") {
                    model.addQuickTerm()
                }
                .disabled(model.quickTermInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Toggle("ひらがな辞書で漢字の読み一致置換も行う", isOn: $model.settings.enableKanjiReadingReplacement)
                .onChange(of: model.settings.enableKanjiReadingReplacement) { _, _ in
                    model.applySettingsChange()
                }

            Text("オンにすると「わたなべ => 渡邊」のような 3 文字以上のひらがなルールで、同音漢字（「わた鍋」等）も自動置換します（誤置換を防ぐため既定ではオフです）。")
                .font(.caption2)
                .foregroundStyle(.secondary)

            TextEditor(text: $model.dictionaryRawText)
                .font(.system(.body, design: .monospaced))
                .padding(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("保存先: \(model.dictionaryFilePath)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !model.dictionaryStatusMessage.isEmpty {
                        Text(model.dictionaryStatusMessage)
                            .font(.caption)
                            .foregroundStyle(model.dictionaryStatusIsError ? Color.orange : Color.teal)
                    }
                }
                Spacer()
                Button("再読込") {
                    model.reloadDictionary(force: true)
                }
                Button("変更を保存") {
                    model.saveDictionary()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var permissionsTab: some View {
        Form {
            Section("1　録音") {
                HStack {
                    Label(model.micAuthorized ? "マイクを許可済み" : "マイクが未許可です", systemImage: "mic")
                    Spacer()
                    Button(model.micAuthorized ? "システム設定を開く" : "マイクを許可") { model.requestMicrophonePermission() }
                }
                Text("キーを押すと録音が始まり、離すと Gemini に送ります。短すぎる録音や Esc で取り消した録音は送りません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("2　アプリへの自動入力") {
                Label(model.inputSourceReady ? "micu Gemini Voice は準備済みです" : "micu Gemini Voice を追加してください", systemImage: "keyboard")
                Text("普段のキーボードのまま、選択した入力欄に文章を入れられます。追加しなくてもメニューの履歴からコピーできます。")
                HStack {
                    Button(model.inputSourceReady ? "入力ソースを更新" : "micu Gemini Voice を追加") { model.installVoiceInput() }
                    Button("入力を確認") { model.checkVoiceInput() }.disabled(!model.inputSourceReady)
                    Spacer()
                    Button("キーボード設定") { VoiceInputSource.openKeyboardSettings() }
                }.disabled(model.checkingInput)
                if !model.inputSetupMessage.isEmpty { Text(model.inputSetupMessage).font(.caption) }
            }
            Section("3　修正した単語を覚える（任意）") {
                Text("手直しの自動検出にはアクセス許可が必要です。対応する macOS 27.3 以降ではアプリごとに許可できます。通常の音声入力と手動登録には不要です。")
                Button("自動追加を設定") { model.showLearned = true; model.selectedTab = .dictionary }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshQuickStatuses() }
    }
}
