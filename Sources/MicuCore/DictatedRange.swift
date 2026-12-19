// SPDX-License-Identifier: MIT
import Foundation

/// Tracks only one confirmed insertion. Offsets in both NSTextView and AX are UTF-16.
public struct DictatedRange: Sendable {
    public static let lifetime: TimeInterval = 30
    private let original: String
    private let start: Int
    private let outside: Int
    private var pending: (text: String, since: TimeInterval)?
    public private(set) var confirmed = false

    public init?(original: String, beforeCount: Int, selection: NSRange) {
        guard !original.isEmpty, original.utf16.count <= 300,
              beforeCount >= 0, beforeCount < 10_000_000,
              selection.location >= 0, selection.location <= beforeCount,
              selection.length >= 0, selection.length <= beforeCount - selection.location else { return nil }
        self.original = original
        start = selection.location
        outside = beforeCount - selection.length
    }

    /// Reject edits that move the cursor outside the inserted text or alter its size substantially.
    public func range(count: Int, selection: NSRange) -> NSRange? {
        guard count > outside, count <= outside + 300, selection.length == 0,
              selection.location >= start, selection.location <= start + (count - outside),
              abs(count - outside - original.utf16.count) <= 30 else { return nil }
        if !confirmed {
            guard count == outside + original.utf16.count, selection.location == start + original.utf16.count else { return nil }
        }
        return NSRange(location: start, length: count - outside)
    }

    // Selecting a standalone word and pressing delete before retyping it leaves no range to read.
    public func temporarilyEmpty(count: Int, selection: NSRange) -> Bool {
        confirmed && original.utf16.count <= 30 && count == outside &&
        selection.location == start && selection.length == 0
    }

    public mutating func resetPending() { pending = nil }

    /// Observe the same edit after a pause, never learn from the first snapshot or from a deletion.
    public mutating func observe(_ text: String, selection: NSRange, elapsed: TimeInterval) -> DictionaryEntry? {
        guard elapsed >= 0, elapsed <= Self.lifetime, selection.length == 0,
              let span = range(count: outside + text.utf16.count, selection: selection) else {
            pending = nil
            return nil
        }
        if !confirmed {
            confirmed = elapsed <= 1 && original.utf16.elementsEqual(text.utf16)
            return nil
        }
        guard text != original else { pending = nil; return nil }
        guard let last = pending, last.text == text else {
            pending = (text, elapsed)
            return nil
        }
        guard elapsed - last.since >= 1.8, let entry = EditLearning.candidate(original: original, edited: text),
              let alias = entry.alias else { return nil }
        // Manual replacements normally leave the caret inside the corrected word.
        // Some editors keep it at the end of the insertion when committing a replacement.
        let cursor = selection.location - span.location
        var search = text.startIndex..<text.endIndex
        while let found = text.range(of: entry.term, range: search) {
            let range = NSRange(found, in: text)
            if cursor == span.length || (range.location...NSMaxRange(range)).contains(cursor),
               text.replacingCharacters(in: found, with: alias) == original {
                return entry
            }
            search = found.upperBound..<text.endIndex
        }
        return nil
    }
}
