// SPDX-License-Identifier: MIT

import Foundation

/// Match both Japanese scripts and full-width text without rewriting stored words.
public enum JapaneseSearch {
    public static func key(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "ja_JP"))
        return folded.applyingTransform(.hiraganaToKatakana, reverse: false) ?? folded
    }
}

/// Session-only history. The raw and originally delivered texts are immutable.
/// Every editor operation is scoped to a stable ID, including delayed IME updates.
public struct HistoryReview: Sendable {
    public static let limit = 10
    public private(set) var items: [HistoryItem] = []
    public private(set) var selectedID: UUID?
    public private(set) var checked: Set<UUID> = []
    public private(set) var query = ""
    // Keep the editor focused even when the user edits away the search term.
    private var matches: Set<UUID> = []
    private var drafts: [UUID: String] = [:]

    public init() {}

    public mutating func append(_ item: HistoryItem) {
        guard !items.contains(where: { $0.id == item.id }) else { return }
        items.insert(item, at: 0)
        if !query.isEmpty && matchesQuery(item) { matches.insert(item.id) }
        if items.count > Self.limit {
            let old = items.removeLast().id
            drafts[old] = nil
            checked.remove(old)
            matches.remove(old)
        }
        reconcileSelection()
    }

    public mutating func clear() { self = Self() }

    public func draft(for id: UUID) -> String {
        drafts[id] ?? items.first { $0.id == id }?.finalText ?? ""
    }

    public func isEdited(_ id: UUID) -> Bool { drafts[id] != nil }

    public mutating func edit(_ text: String, for id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        drafts[id] = text == item.finalText ? nil : text
        if selectedID != id && !query.isEmpty { updateMatch(item) }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { checked.remove(id) }
    }

    public func candidate(for id: UUID) -> DictionaryEntry? {
        guard let draft = drafts[id], let item = items.first(where: { $0.id == id }),
              item.mode == .normal else { return nil }
        return EditLearning.candidate(original: item.finalText, edited: draft)
    }

    public var matching: [HistoryItem] {
        query.isEmpty ? items : items.filter { matches.contains($0.id) }
    }

    private func matchesQuery(_ item: HistoryItem) -> Bool {
        let needle = JapaneseSearch.key(query.trimmingCharacters(in: .whitespacesAndNewlines))
        return needle.isEmpty || JapaneseSearch.key(item.finalText).contains(needle)
            || JapaneseSearch.key(item.rawText).contains(needle)
            || drafts[item.id].map { JapaneseSearch.key($0).contains(needle) } == true
    }

    public mutating func search(_ value: String) {
        query = value
        matches = value.isEmpty ? [] : Set(items.filter(matchesQuery).map(\.id))
        // Don't accidentally copy hidden rows across searches.
        checked.formIntersection(matching.map(\.id))
        reconcileSelection()
    }

    private mutating func reconcileSelection() {
        let results = matching
        if !results.contains(where: { $0.id == selectedID }) { selectedID = results.first?.id }
    }

    private mutating func updateMatch(_ item: HistoryItem) {
        if matchesQuery(item) {
            matches.insert(item.id)
        } else {
            matches.remove(item.id)
            checked.remove(item.id)
        }
    }

    public mutating func select(_ id: UUID) {
        guard id != selectedID, matching.contains(where: { $0.id == id }) else { return }
        if !query.isEmpty, let previous = items.first(where: { $0.id == selectedID }) {
            updateMatch(previous)
        }
        selectedID = id
    }

    public mutating func check(_ id: UUID, _ include: Bool) {
        if include && matching.contains(where: { $0.id == id }) &&
            !draft(for: id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            checked.insert(id)
        } else {
            checked.remove(id)
        }
    }

    public mutating func uncheckAll() { checked.removeAll() }

    public var combined: String {
        matching.reversed().filter { checked.contains($0.id) }
            .map { draft(for: $0.id) }.joined(separator: "\n")
    }
}
