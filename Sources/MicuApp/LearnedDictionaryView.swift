// SPDX-License-Identifier: MIT
import AppKit
import SwiftUI
import MicuCore

struct LearnedDictionaryView: View {
    @ObservedObject var model: SettingsModel
    @State private var testing = false
    @State private var search = ""
    @State private var selectedAlias: String?
    @State private var confirmAllApplications = false
    @State private var requestedAllApplications = false

    private var matchingEntries: [DictionaryEntry] {
        let query = JapaneseSearch.key(search.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !query.isEmpty else { return model.learned }
        return model.learned.filter { JapaneseSearch.key($0.alias ?? "").contains(query) || JapaneseSearch.key($0.term).contains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("音声入力の後に直した単語を覚え、次から使う", isOn: $model.settings.enableEditLearning)
                .toggleStyle(.switch)
                .font(.headline)
                .onChange(of: model.settings.enableEditLearning) { _, _ in model.applySettingsChange() }
            Text(model.settings.enableEditLearning
                 ? "通常モードで入力後、30秒以内に同じ欄で1語だけ直してください。修正前と後の単語をこのMacに保存します。数の変更や追記は覚えません。"
                 : "新しい単語の学習と自動追加した語の使用を停止中です。保存済みの単語は残ります。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.settings.enableEditLearning {
                access
            }
            HStack {
                Text("覚えた単語  \(model.learned.count) 件").font(.headline)
                Spacer()
                if let removed = model.lastRemovedLearned {
                    Button("「\(removed.term)」の削除を取り消す") { model.undoRemoveLearned() }
                        .lineLimit(1)
                }
            }
            HStack {
                TextField("修正前・修正後を検索", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("自動追加した単語を検索")
                if !search.isEmpty {
                    Button("クリア") { search = "" }
                    Text("\(matchingEntries.count) 件").font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.learned.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "character.book.closed").font(.title).foregroundStyle(.teal)
                    Text("まだ自動追加された単語はありません").font(.headline)
                    Text("「タイプレス」を「Typeless」に直すと、ここに表示されます。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            } else if matchingEntries.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.title).foregroundStyle(.secondary)
                    Text("一致する単語はありません").font(.headline)
                    Text("別の言葉で検索するか、検索をクリアしてください。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            } else {
                List(matchingEntries, id: \.alias, selection: $selectedAlias) { entry in
                    HStack(spacing: 12) {
                        Text(entry.alias ?? "").lineLimit(1).truncationMode(.middle)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Text(entry.term).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { model.removeLearned(entry) } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("「\(entry.term)」を自動追加から削除")
                        .accessibilityLabel("「\(entry.term)」を削除")
                    }
                    .padding(.vertical, 4)
                    .tag(entry.alias ?? "")
                    .accessibilityElement(children: .contain)
                }
                .listStyle(.bordered)
                .onDeleteCommand {
                    if let selectedAlias, let entry = matchingEntries.first(where: { $0.alias == selectedAlias }) {
                        model.removeLearned(entry)
                        self.selectedAlias = nil
                    }
                }
            }
            if model.settings.enableEditLearning {
                HStack {
                    Button(testing ? "テスト中…" : "自動追加をテスト") {
                        testing = true
                        Task { @MainActor in
                            let result = await LearningCheck.run()
                            model.learningError = !result.hasPrefix("OK")
                            model.learningMessage = result
                            testing = false
                        }
                    }
                    .disabled(testing)
                    Text("テスト欄と一時辞書を使います。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("履歴を見直す…", action: model.openHistoryReview)
                        .help("最近の入力から単語を直して登録できます")
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !model.learningMessage.isEmpty {
                Text(model.learningMessage).font(.caption).foregroundStyle(model.learningError ? .orange : .teal)
            }
        }
        .onChange(of: search) { _, _ in selectedAlias = nil }
        .onChange(of: model.learned) { _, _ in selectedAlias = nil }
        .onAppear { model.refreshLearned(); model.selectLearningTarget(nil) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.selectLearningTarget(nil)
        }
        .task(id: model.settings.enableEditLearning) {
            guard model.settings.enableEditLearning else { return }
            model.checkLearningAccess()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if model.isWindowVisible && NSApp.isActive { model.checkLearningAccess() }
            }
        }
        .alert("すべてのアプリへのアクセスを求めますか？", isPresented: $confirmAllApplications) {
            Button("キャンセル", role: .cancel) {}
            Button("macOSに許可を求める") {
                guard model.settings.enableEditLearning, !EditAccess.allAllowed else { return }
                requestedAllApplications = true
                EditAccess.requestAllApplications()
            }
        } message: {
            Text("今後追加するアプリも対象になります。全体を許可すると、macOSはmicuにMac全体を操作し、すべてのデータにアクセスできる権限を与えます。\n\nmicuが手直しを調べるのは、通常の音声入力直後、同じ欄の入力した範囲だけです。最長30秒で終了し、修正前後の単語だけをこのMacの辞書に保存します。\n\nアプリを個別に選ぶこともできます。許可範囲はシステム設定で変更できます。")
        }
        .sheet(isPresented: Binding(
            get: { !model.originalText.isEmpty },
            set: { if !$0 { model.clearCorrection() } }
        )) {
            correctionEditor
        }
    }

    private var access: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if model.allApplicationsAllowed {
                        Label("すべてのアプリで許可済み", systemImage: "checkmark.circle.fill")
                            .fontWeight(.medium).foregroundStyle(.teal)
                    } else if EditAccess.canRequest {
                        Button("すべてのアプリで使う…") { confirmAllApplications = true }
                            .buttonStyle(.borderedProminent)
                        Text("今後追加するアプリも対象").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(EditAccess.canCheckAll ? "アクセシビリティの許可が必要です" : "許可範囲はシステム設定で確認できます")
                    }
                    Spacer()
                    Button("システム設定を開く") { EditAccess.openSettings() }
                        .help("macOSで許可する範囲を確認・変更します")
                }
                if model.allApplicationsAllowed {
                    Text("今後追加するアプリも対象です。パスワード欄や範囲を取得できない欄は除きます。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    if EditAccess.canRequest {
                        individualAccess
                    }
                    if requestedAllApplications || !EditAccess.canRequest {
                        HStack {
                            Text(EditAccess.canRequest
                                ? "確認画面が出ない場合は、システム設定の「＋」でmicu-gemini.appを追加し、許可範囲を選びます。"
                                : "この環境ではアプリごとの許可をここから申請できません。許可範囲を確認し、必要な場合だけ設定してください。")
                            Button("Finderでmicuを表示") { EditAccess.revealApp() }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("許可したアプリの対応欄で検知します。パスワード欄は対象外です。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(6)
        }
    }

    private var individualAccess: some View {
        HStack {
            Picker("個別に設定", selection: $model.learningTarget) {
                Text("アプリを選択").tag("")
                ForEach(model.availableTargets.keys.sorted { (model.availableTargets[$0] ?? $0) < (model.availableTargets[$1] ?? $1) }, id: \.self) { id in
                    Text(model.availableTargets[id] ?? id).tag(id)
                }
            }
            .onChange(of: model.learningTarget) { _, _ in model.checkLearningAccess() }
            if model.targetAllowed {
                Label("許可済み", systemImage: "checkmark.circle.fill").foregroundStyle(.teal)
            } else if !model.learningTarget.isEmpty && EditAccess.canRequest {
                Button("このアプリを許可…") { EditAccess.request(for: model.learningTarget) }
            }
        }
    }

    private var correctionEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("直前の入力を直して覚えさせる").font(.title3.bold())
            Text("覚えさせたい単語を1つだけ直してください。元のアプリの文章は変わりません。")
            TextEditor(text: $model.correctedText)
                .font(.body)
                .padding(5)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.secondary.opacity(0.3)))
            HStack {
                if let entry = model.correction {
                    Text("\(entry.alias ?? "") → \(entry.term)").fontWeight(.medium).foregroundStyle(.teal)
                } else {
                    Text("読みや表記の修正を検出すると、ここに表示します。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("キャンセル") { model.clearCorrection() }.keyboardShortcut(.cancelAction)
                Button("覚える") { model.saveCorrection() }
                    .disabled(model.correction == nil)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 500, height: 300)
    }
}
