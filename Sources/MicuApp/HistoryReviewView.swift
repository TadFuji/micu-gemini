// SPDX-License-Identifier: MIT
import AppKit
import SwiftUI
import MicuCore

@MainActor
final class HistoryReviewModel: ObservableObject {
    @Published var review = HistoryReview()
    @Published var learningEnabled = false
}

struct HistoryReviewView: View {
    @ObservedObject var model: HistoryReviewModel
    let copy: (String) -> Bool
    let learn: (DictionaryEntry) throws -> Bool
    @State private var message = ""
    @State private var failed = false

    private var review: HistoryReview { model.review }
    private var selected: HistoryItem? { review.matching.first { $0.id == review.selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar.frame(width: 264)
                Divider()
                if let item = selected {
                    detail(item).id(item.id)
                } else if review.items.isEmpty {
                    ContentUnavailableView("まだ履歴はありません", systemImage: "waveform",
                        description: Text("音声入力をすると、ここで文章を編集して再利用できます。"))
                } else {
                    ContentUnavailableView("一致する履歴はありません", systemImage: "magnifyingglass",
                        description: Text("別の言葉で検索してみてください。"))
                }
            }
            Divider()
            HStack {
                if message.isEmpty {
                    Label("履歴は直近10件まで。終了時に消えます。コピーした文章と登録した単語は残ります。", systemImage: "lock")
                        .foregroundStyle(.secondary)
                } else {
                    Label(message, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle.fill")
                        .foregroundStyle(failed ? Color.orange : Color.accentColor)
                }
                Spacer()
            }
            .font(.callout).padding(.horizontal, 16).frame(height: 36)
        }
        .frame(minWidth: 760, idealWidth: 856, minHeight: 448, idealHeight: 540)
        .onChange(of: review.selectedID) { _, _ in message = "" }
        .onChange(of: review.checked) { _, _ in message = "" }
        .onChange(of: model.learningEnabled) { _, _ in message = "" }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                TextField("履歴を検索", text: Binding(get: { model.review.query }, set: {
                    model.review.search($0)
                    message = ""
                }))
                .textFieldStyle(.roundedBorder)
                if !review.query.isEmpty {
                    Button { model.review.search("") } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("検索をクリア")
                }
            }.padding(12)
            List(selection: Binding<UUID?>(get: { model.review.selectedID }, set: {
                if let id = $0 { model.review.select(id) }
            })) {
                ForEach(review.matching) { item in
                    HStack(spacing: 9) {
                        Toggle("\(item.timestamp.formatted(date: .omitted, time: .standard))の文章をまとめてコピーに含める", isOn: Binding(
                            get: { model.review.checked.contains(item.id) },
                            set: { model.review.check(item.id, $0) }
                        ))
                        .labelsHidden().toggleStyle(.checkbox)
                        .disabled(review.draft(for: item.id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.timestamp, style: .time).monospacedDigit()
                                if item.mode == .english { Text("英語") }
                                if review.isEdited(item.id) { Label("編集済み", systemImage: "pencil") }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                            Text(review.draft(for: item.id).isEmpty ? "（空欄）" : review.draft(for: item.id))
                                .lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 6).contentShape(Rectangle()).tag(item.id)
                }
            }
            .listStyle(.sidebar)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Text("選んだ文章を古い順に改行でつなぎます。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(review.checked.isEmpty ? "まとめてコピー" : "\(review.checked.count)件をまとめてコピー") {
                        copyText(model.review.combined, title: "\(review.checked.count)件を古い順にコピーしました")
                    }.disabled(review.checked.isEmpty)
                    if !review.checked.isEmpty {
                        Button("解除") { model.review.uncheckAll() }.buttonStyle(.link)
                    }
                }
            }.padding(12)
        }
        .background(.background.secondary)
    }

    private func detail(_ item: HistoryItem) -> some View {
        let draft = review.draft(for: item.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("認識直後", systemImage: "waveform").font(.headline)
                Spacer()
                Button("原文をコピー") { copyText(item.rawText, title: "認識直後の文章をコピーしました") }
                    .controlSize(.small)
            }
            ScrollView {
                Text(item.rawText).textSelection(.enabled).lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(.secondary)
            .frame(minHeight: 54, idealHeight: 88, maxHeight: 112)
            Divider()
            HStack {
                Label("入力文を編集", systemImage: "square.and.pencil").font(.headline)
                Spacer()
                if review.isEdited(item.id) {
                    Button("入力時に戻す") {
                        model.review.edit(item.finalText, for: item.id)
                        message = ""
                    }.controlSize(.small)
                }
            }
            TextEditor(text: Binding(get: { model.review.draft(for: item.id) }, set: {
                model.review.edit($0, for: item.id)
                message = ""
            }))
            .font(.body).lineSpacing(4).scrollContentBackground(.hidden).padding(7)
            .frame(minHeight: 92, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
            .accessibilityLabel("編集用の文章")
            if model.learningEnabled && item.mode == .normal {
                if let entry = review.candidate(for: item.id) {
                    HStack(spacing: 7) {
                        Text(entry.alias ?? "").lineLimit(1).truncationMode(.middle)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Text(entry.term).bold().lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("この単語を覚える") { save(entry, id: item.id) }
                    }.help("\(entry.alias ?? "") → \(entry.term)")
                } else {
                    Text("元の入力先は変わりません。読みが近い1語の修正は辞書に登録できます。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("\(draft.count)文字").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Text("⌘ ↩").foregroundStyle(.secondary).font(.caption)
                Button("この文章をコピー") {
                    copyText(model.review.draft(for: item.id), title: "コピーしました。入力先で ⌘V を押してください")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20)
    }

    private func copyText(_ text: String, title: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        failed = !copy(text)
        message = failed ? "コピーできませんでした。もう一度お試しください。" : title
    }

    private func save(_ entry: DictionaryEntry, id: UUID) {
        guard model.learningEnabled, model.review.selectedID == id, model.review.candidate(for: id) == entry else { return }
        do {
            failed = try !learn(entry)
            message = failed ? "既に登録済みか、登録内容が重複しているか、辞書が上限に達しています。" : "「自動追加」に単語を登録しました"
        } catch {
            failed = true
            message = "保存できませんでした。辞書の状態を確認してください。"
        }
    }
}
