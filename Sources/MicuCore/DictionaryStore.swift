// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

/// A custom vocabulary or replacement entry parsed from the user dictionary file.
public struct DictionaryEntry: Equatable, Sendable {
    /// Preferred canonical spelling or target replacement text.
    public let term: String
    /// Optional misrecognition alias to replace with ``term`` (from `alias => term` rules).
    public let alias: String?

    public init(term: String, alias: String? = nil) {
        self.term = term
        self.alias = alias
    }
}

/// Thread-safe file store and parser for the user's custom dictionary (`dictionary.txt`).
public final class DictionaryStore: @unchecked Sendable {
    // Four prior stores could each hold 1,000 entries. Leave room for new words after migration.
    public static let maxTerms = 5000
    public static var defaultFileURL: URL {
        SharedDictionary.directory(in: SharedDictionary.root).appendingPathComponent("dictionary.txt")
    }

    public static var legacyMicuLocalFileURL: URL { SharedDictionary.root.appendingPathComponent("micu-local/dictionary.txt") }
    public static var legacyMicuFileURL: URL { SharedDictionary.root.appendingPathComponent("micu/dictionary.txt") }

    /// Initial commented template written when creating a new dictionary file.
    public static let defaultTemplate = """
    # micu 共通辞書（Apple Intelligence 版・Gemini 版、最大 5,000 語）
    # ------------------------------------------------------------
    # 単語・固有名詞を1行に1つ書きます。Gemini 版で共通辞書の送信を許可すると、登録語も Google に送ります。
    # 「#」で始まる行と空行は無視されます。
    #
    # 【書き方の例】
    # micu Gemini
    # 山田太郎
    # SwiftUI
    #
    # よく起きる誤変換を直したい場合は「誤変換 => 正しい表記」と書けます:
    # みく => micu
    # スイフトユーアイ => SwiftUI

    """

    public let fileURL: URL
    public let legacyMigrationURL: URL?
    private let sharedRoot: URL?
    private var checkedLegacy = false
    private var skippedSources: [String] = []
    public var migrationWarnings: [String] { lock.withLock { skippedSources } }
    private let fileManager: FileManager
    private let lock = NSRecursiveLock()
    private var cacheGeneration: UInt64 = 0
    private var cachedGeneration: UInt64?
    private var cachedFileFingerprint: FileFingerprint?
    private var cachedEntries: [DictionaryEntry]?
    private var _migratedFromLegacy: Bool = false

    /// Content-aware file metadata fingerprint so atomic same-size/same-timestamp edits still invalidate caches.
    public struct FileFingerprint: Equatable, Sendable {
        public let inode: UInt64?
        public let modificationDate: Date?
        public let size: UInt64?
        public let contentSHA256: String

        public init(inode: UInt64?, modificationDate: Date?, size: UInt64?, contentSHA256: String) {
            self.inode = inode
            self.modificationDate = modificationDate
            self.size = size
            self.contentSHA256 = contentSHA256
        }
    }

    /// Whether this instance imported existing words.
    public var migratedFromLegacy: Bool {
        lock.withLock { _migratedFromLegacy }
    }

    public convenience init() {
        self.init(sharedRoot: SharedDictionary.root)
    }

    public convenience init(sharedRoot: URL) {
        self.init(fileURL: SharedDictionary.directory(in: sharedRoot).appendingPathComponent("dictionary.txt"),
                  legacyMigrationURL: nil, fileManager: .default, sharedRoot: sharedRoot)
    }

    /// An explicitly supplied file is isolated from the user's other dictionaries.
    public convenience init(fileURL: URL, legacyMigrationURL: URL? = nil, fileManager: FileManager = .default) {
        self.init(fileURL: fileURL, legacyMigrationURL: legacyMigrationURL, fileManager: fileManager, sharedRoot: nil)
    }

    private init(fileURL: URL, legacyMigrationURL: URL?, fileManager: FileManager, sharedRoot: URL?) {
        self.fileURL = fileURL
        self.legacyMigrationURL = legacyMigrationURL
        self.fileManager = fileManager
        self.sharedRoot = sharedRoot
    }

    /// Extracts unique target terms from parsed dictionary entries while preserving first-seen order.
    public static func uniqueTerms(from entries: [DictionaryEntry]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in entries {
            if seen.insert(entry.term).inserted {
                result.append(entry.term)
            }
        }
        return result
    }

    /// Extracts prioritized speech-recognition hint strings (interleaving target terms and Katakana forms of Japanese kana aliases).
    public static func speechRecognitionHints(from entries: [DictionaryEntry], isJapanese: Bool, limit: Int = .max) -> [String] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var result: [String] = []

        for entry in entries {
            if !entry.term.isEmpty && seen.insert(entry.term).inserted {
                result.append(entry.term)
                if result.count == limit { return result }
            }
            if isJapanese,
               let alias = entry.alias,
               !alias.isEmpty,
               isPureJapaneseKana(alias),
               let katakana = alias.applyingTransform(.hiraganaToKatakana, reverse: false),
               !katakana.isEmpty,
               seen.insert(katakana).inserted {
                result.append(katakana)
                if result.count == limit { return result }
            }
        }

        return result
    }

    /// Selects prioritized dictionary entries for prompts within a compact budget.
    ///
    /// Priority order:
    /// 1. `alias => term` entries whose `alias` appears in `text` (case-insensitive)
    /// 2. Entries whose `term` appears in `text` (case-insensitive)
    /// 3. Remaining `alias => term` replacement rules
    /// 4. Remaining plain vocabulary terms
    public static func selectPromptEntries(
        for text: String,
        from entries: [DictionaryEntry],
        maxCount: Int = 60
    ) -> [DictionaryEntry] {
        guard maxCount > 0, !entries.isEmpty else { return [] }
        let lowered = text.lowercased()

        var matchedAliases: [DictionaryEntry] = []
        var matchedTerms: [DictionaryEntry] = []
        var otherAliases: [DictionaryEntry] = []
        var otherTerms: [DictionaryEntry] = []

        for entry in entries {
            if let alias = entry.alias, !alias.isEmpty {
                if lowered.contains(alias.lowercased()) || lowered.contains(entry.term.lowercased()) {
                    matchedAliases.append(entry)
                } else {
                    otherAliases.append(entry)
                }
            } else if lowered.contains(entry.term.lowercased()) {
                matchedTerms.append(entry)
            } else {
                otherTerms.append(entry)
            }
        }

        return Array((matchedAliases + matchedTerms + otherAliases + otherTerms).prefix(maxCount))
    }

    private static func isASCIIAlphanumeric(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber)
    }

    private static func isASCIIAlphanumericOnly(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy(isASCIIAlphanumeric)
    }

    private static func containsJapaneseScript(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3005...0x3007,   // Ideographic iteration / closing / zero marks (々〆〇)
                 0x3040...0x309F,   // Hiragana
                 0x30A0...0x30FF,   // Katakana
                 0x31F0...0x31FF,   // Katakana Phonetic Extensions
                 0x3400...0x4DBF,   // CJK Unified Ideographs Extension A
                 0x4E00...0x9FFF,   // CJK Unified Ideographs
                 0xF900...0xFAFF,   // CJK Compatibility Ideographs
                 0xFF66...0xFF9F,   // Halfwidth Katakana
                 0x20000...0x2FA1F, // CJK Extensions B–F & Compatibility Supplement (e.g. 𠮷)
                 0x30000...0x323AF: // CJK Extensions G–H
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func isCJKUnifiedIdeograph(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else {
            return ch.unicodeScalars.contains { scalar in
                switch scalar.value {
                case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F, 0x30000...0x323AF:
                    return true
                default:
                    return false
                }
            }
        }
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F, 0x30000...0x323AF:
            return true
        default:
            return false
        }
    }

    /// Returns entries whose canonical replacement ``term`` does not inject Japanese script into English text.
    public static func englishSafeEntries(from entries: [DictionaryEntry]) -> [DictionaryEntry] {
        entries.filter { !containsJapaneseScript($0.term) }
    }

    private struct UnifiedCandidate {
        let range: Range<String.Index>
        let spanLength: Int
        let tier: Int // 4 = protection, 3 = exact surface alias, 2 = exact kana reading, 1 = relaxed kana reading
        let orderIndex: Int
        let replacement: String?
    }

    /// Applies deterministic, idempotent `alias => term` replacements to transcribed text.
    ///
    /// Candidates from surface aliases, target protection spans, and Japanese Kana readings are evaluated against
    /// the original text and resolved globally by longest original span, match precision tier, and dictionary order.
    public static func applyLocalReplacements(
        to text: String,
        entries: [DictionaryEntry],
        allowKanjiReadingMatch: Bool = false,
        additionalProtectedTerms: Set<String> = []
    ) -> String {
        applyLocalReplacementsWithReport(
            to: text,
            entries: entries,
            allowKanjiReadingMatch: allowKanjiReadingMatch,
            additionalProtectedTerms: additionalProtectedTerms
        ).text
    }

    static func applyLocalReplacementsWithReport(
        to text: String,
        entries: [DictionaryEntry],
        allowKanjiReadingMatch: Bool = false,
        additionalProtectedTerms: Set<String> = []
    ) -> (text: String, appliedTerms: Set<String>) {
        guard !text.isEmpty, !entries.isEmpty || !additionalProtectedTerms.isEmpty else {
            return (text, [])
        }

        var explicitAliases = Set<String>()
        var aliasRules: [(orderIndex: Int, alias: String, term: String, requiresBoundary: Bool)] = []
        var readingRules: [ReadingRule] = []

        for (idx, entry) in entries.enumerated() {
            guard let alias = entry.alias, !alias.isEmpty else { continue }
            explicitAliases.insert(alias)
            aliasRules.append((idx, alias, entry.term, isASCIIAlphanumericOnly(alias)))
            if alias.count >= 2 && !entry.term.isEmpty && isPureJapaneseKana(alias) {
                let exact = normalizeJapaneseReading(alias)
                let relaxed = relaxJapaneseReading(exact)
                if !exact.isEmpty {
                    readingRules.append(
                        ReadingRule(
                            orderIndex: idx,
                            term: entry.term,
                            aliasCount: alias.count,
                            readingExact: exact,
                            readingRelaxed: relaxed
                        )
                    )
                }
            }
        }

        guard !aliasRules.isEmpty || !additionalProtectedTerms.isEmpty else {
            return (text, [])
        }

        var candidates: [UnifiedCandidate] = []

        // 1. Target-term protection spans (tier 4) so already-canonical terms are never re-replaced.
        var seenProtectionTerms = Set<String>()
        for term in additionalProtectedTerms where !term.isEmpty {
            if seenProtectionTerms.insert(term).inserted {
                appendMatchCandidates(
                    of: term,
                    in: text,
                    requiresBoundary: isASCIIAlphanumericOnly(term),
                    tier: 4,
                    orderIndex: -1,
                    replacement: nil,
                    into: &candidates
                )
            }
        }
        for entry in entries {
            guard let alias = entry.alias, !alias.isEmpty else { continue }
            let term = entry.term
            guard !term.isEmpty,
                  !explicitAliases.contains(term),
                  seenProtectionTerms.insert(term).inserted else {
                continue
            }
            appendMatchCandidates(
                of: term,
                in: text,
                requiresBoundary: false,
                tier: 4,
                orderIndex: -1,
                replacement: nil,
                into: &candidates
            )
        }

        // 2. Surface alias candidates (tier 3).
        for rule in aliasRules {
            appendMatchCandidates(
                of: rule.alias,
                in: text,
                requiresBoundary: rule.requiresBoundary,
                tier: 3,
                orderIndex: rule.orderIndex,
                replacement: rule.term,
                into: &candidates
            )
        }

        // 3. Japanese reading candidates on the original text (tier 2 exact / tier 1 relaxed).
        if !readingRules.isEmpty {
            collectReadingCandidates(
                in: text,
                readingRules: readingRules,
                allowKanjiReadingMatch: allowKanjiReadingMatch,
                into: &candidates
            )
        }

        guard !candidates.isEmpty else {
            return (text, [])
        }

        candidates.sort { lhs, rhs in
            if lhs.spanLength != rhs.spanLength {
                return lhs.spanLength > rhs.spanLength
            }
            if lhs.tier != rhs.tier {
                return lhs.tier > rhs.tier
            }
            if lhs.range.lowerBound != rhs.range.lowerBound {
                return lhs.range.lowerBound < rhs.range.lowerBound
            }
            return lhs.orderIndex < rhs.orderIndex
        }

        var chosenSpans: [Range<String.Index>] = []
        var chosenReplacements: [(range: Range<String.Index>, term: String)] = []
        for candidate in candidates {
            if chosenSpans.contains(where: { $0.overlaps(candidate.range) }) {
                continue
            }
            chosenSpans.append(candidate.range)
            if let term = candidate.replacement {
                chosenReplacements.append((candidate.range, term))
            }
        }

        guard !chosenReplacements.isEmpty else {
            return (text, [])
        }

        chosenReplacements.sort { $0.range.lowerBound < $1.range.lowerBound }

        var output = ""
        output.reserveCapacity(text.count)
        var appliedTerms = Set<String>()
        var cursor = text.startIndex
        for replacement in chosenReplacements {
            output.append(contentsOf: text[cursor..<replacement.range.lowerBound])
            output.append(replacement.term)
            appliedTerms.insert(replacement.term)
            cursor = replacement.range.upperBound
        }
        output.append(contentsOf: text[cursor..<text.endIndex])
        return (output, appliedTerms)
    }

    private static func appendMatchCandidates(
        of pattern: String,
        in text: String,
        requiresBoundary: Bool,
        tier: Int,
        orderIndex: Int,
        replacement: String?,
        into candidates: inout [UnifiedCandidate]
    ) {
        let patternCount = pattern.count
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let found = text.range(of: pattern, range: searchStart..<text.endIndex) {
            var valid = true
            if requiresBoundary {
                if found.lowerBound > text.startIndex,
                   isASCIIAlphanumeric(text[text.index(before: found.lowerBound)]) {
                    valid = false
                }
                if valid,
                   found.upperBound < text.endIndex,
                   isASCIIAlphanumeric(text[found.upperBound]) {
                    valid = false
                }
            }
            if valid {
                candidates.append(
                    UnifiedCandidate(
                        range: found,
                        spanLength: patternCount,
                        tier: tier,
                        orderIndex: orderIndex,
                        replacement: replacement
                    )
                )
            }
            searchStart = found.upperBound
        }
    }

    private struct ReadingRule {
        let orderIndex: Int
        let term: String
        let aliasCount: Int
        let readingExact: String
        let readingRelaxed: String
    }

    private struct ReadingToken {
        let range: Range<String.Index>
        let nsRange: NSRange
        let surface: String
        let readingExact: String
        let readingRelaxed: String
        let isKanaOnly: Bool
    }

    private static func isPureJapaneseKana(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3041...0x3096, // Hiragana
                 0x309D...0x309F, // Hiragana iteration marks
                 0x30A1...0x30FA, // Katakana
                 0x30FC...0x30FF: // Prolonged sound mark + Katakana iteration
                continue
            default:
                return false
            }
        }
        return true
    }

    private static func expandProlongedSoundMarks(in hiragana: String) -> String {
        let aRow: Set<Character> = Set("あかがさざただなはばぱまやらわぁゃ")
        let iRow: Set<Character> = Set("いきぎしじちぢにひびぴみりゐぃ")
        let uRow: Set<Character> = Set("うくぐすずつづぬふぶぷむゆるぅゅゔ")
        let eRow: Set<Character> = Set("えけげせぜてでねへべぺめれゑぇ")
        let oRow: Set<Character> = Set("おこごそぞとどのほぼぽもよろをぉょ")

        var out = ""
        out.reserveCapacity(hiragana.count)
        var lastChar: Character?

        for ch in hiragana {
            if ch == "ー", let prev = lastChar {
                let expanded: Character
                if aRow.contains(prev) {
                    expanded = "あ"
                } else if iRow.contains(prev) {
                    expanded = "い"
                } else if uRow.contains(prev) {
                    expanded = "う"
                } else if eRow.contains(prev) {
                    expanded = "え"
                } else if oRow.contains(prev) {
                    expanded = "お"
                } else {
                    expanded = "ー"
                }
                out.append(expanded)
                lastChar = expanded
            } else {
                out.append(ch)
                lastChar = ch
            }
        }
        return out
    }

    private static func normalizeJapaneseReading(_ text: String) -> String {
        let hira = text.applyingTransform(.hiraganaToKatakana, reverse: true) ?? text
        return expandProlongedSoundMarks(in: hira)
    }

    private static func relaxJapaneseReading(_ expanded: String) -> String {
        var relaxed = ""
        relaxed.reserveCapacity(expanded.count)
        for ch in expanded {
            switch ch {
            case "ぁ": relaxed.append("あ")
            case "ぃ": relaxed.append("い")
            case "ぅ": relaxed.append("う")
            case "ぇ": relaxed.append("え")
            case "ぉ": relaxed.append("お")
            default: relaxed.append(ch)
            }
        }
        return relaxed
    }

    private static func collectReadingCandidates(
        in text: String,
        readingRules: [ReadingRule],
        allowKanjiReadingMatch: Bool,
        into candidates: inout [UnifiedCandidate]
    ) {
        guard !readingRules.isEmpty else { return }

        let maxReadingLength = max(
            readingRules.map(\.readingExact.count).max() ?? 0,
            readingRules.map(\.readingRelaxed.count).max() ?? 0
        )

        var exactRules: [String: [ReadingRule]] = [:]
        var relaxedRules: [String: [ReadingRule]] = [:]
        for rule in readingRules {
            exactRules[rule.readingExact, default: []].append(rule)
            if rule.aliasCount >= 4 { relaxedRules[rule.readingRelaxed, default: []].append(rule) }
        }

        let cfText = text as CFString
        let nsText = text as NSString
        let fullCFRange = CFRange(location: 0, length: CFStringGetLength(cfText))
        guard let tokenizer = CFStringTokenizerCreate(
            nil,
            cfText,
            fullCFRange,
            kCFStringTokenizerUnitWord,
            Locale(identifier: "ja_JP") as CFLocale
        ) else {
            return
        }

        var tokens: [ReadingToken] = []
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let cfRange = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard cfRange.length > 0 else { continue }
            let nsRange = NSRange(location: cfRange.location, length: cfRange.length)
            guard let swiftRange = Range(nsRange, in: text) else { continue }
            let surface = nsText.substring(with: nsRange)
            let kanaOnly = isPureJapaneseKana(surface)

            let rawHiragana: String
            if kanaOnly {
                rawHiragana = surface
            } else if allowKanjiReadingMatch, let latin = CFStringTokenizerCopyCurrentTokenAttribute(
                tokenizer,
                kCFStringTokenizerAttributeLatinTranscription
            ) as? String, !latin.isEmpty {
                rawHiragana = latin.applyingTransform(.latinToHiragana, reverse: false) ?? ""
            } else {
                rawHiragana = ""
            }

            let readingExact = rawHiragana.isEmpty ? "" : normalizeJapaneseReading(rawHiragana)
            let readingRelaxed = relaxJapaneseReading(readingExact)

            tokens.append(
                ReadingToken(
                    range: swiftRange,
                    nsRange: nsRange,
                    surface: surface,
                    readingExact: readingExact,
                    readingRelaxed: readingRelaxed,
                    isKanaOnly: kanaOnly
                )
            )
        }

        guard !tokens.isEmpty else { return }

        func isInlineSeparatorGap(_ gap: Substring) -> Bool {
            gap.allSatisfy { $0 == " " || $0 == "　" || $0 == "・" }
        }

        for i in 0..<tokens.count {
            let first = tokens[i]
            if first.readingExact.isEmpty {
                continue
            }

            let prevIsKanji = first.range.lowerBound > text.startIndex &&
                isCJKUnifiedIdeograph(text[text.index(before: first.range.lowerBound)])

            var combinedExact = ""
            var combinedRelaxed = ""
            var allKanaOnly = true

            var j = i
            while j < tokens.count {
                let current = tokens[j]
                if j > i {
                    let prev = tokens[j - 1]
                    let gap = text[prev.range.upperBound..<current.range.lowerBound]
                    if !isInlineSeparatorGap(gap) {
                        break
                    }
                }
                if current.readingExact.isEmpty {
                    break
                }

                combinedExact.append(current.readingExact)
                combinedRelaxed.append(current.readingRelaxed)
                if !current.isKanaOnly {
                    allKanaOnly = false
                }

                if combinedExact.count > maxReadingLength + 2 {
                    break
                }

                let span = first.range.lowerBound..<current.range.upperBound
                let spanLength = text.distance(from: span.lowerBound, to: span.upperBound)
                let nextIsKanji = current.range.upperBound < text.endIndex &&
                    isCJKUnifiedIdeograph(text[current.range.upperBound])

                func eligible(_ rule: ReadingRule) -> Bool {
                    allKanaOnly || (allowKanjiReadingMatch && rule.aliasCount >= 3 && !prevIsKanji && !nextIsKanji)
                }
                for rule in exactRules[combinedExact, default: []] where eligible(rule) {
                    candidates.append(UnifiedCandidate(range: span, spanLength: spanLength, tier: 2,
                                                       orderIndex: rule.orderIndex, replacement: rule.term))
                }
                for rule in relaxedRules[combinedRelaxed, default: []]
                    where rule.readingExact != combinedExact && eligible(rule) {
                    candidates.append(UnifiedCandidate(range: span, spanLength: spanLength, tier: 1,
                                                       orderIndex: rule.orderIndex, replacement: rule.term))
                }

                j += 1
            }
        }
    }

    /// Parses raw dictionary text into deduplicated entries, capped at ``maxTerms``.
    public static func parse(text: String) -> [DictionaryEntry] {
        parse(text: text, limit: maxTerms)
    }

    private static func parse(text: String, limit: Int) -> [DictionaryEntry] {
        var entries: [DictionaryEntry] = []
        var seenPlainTerms = Set<String>()
        var seenAliases = Set<String>()

        let lines = text.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }

            let entry: DictionaryEntry
            if let separatorRange = line.range(of: "=>") {
                let left = String(line[..<separatorRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(line[separatorRange.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if right.isEmpty {
                    continue
                }
                entry = DictionaryEntry(term: right, alias: left.isEmpty ? nil : left)
            } else {
                entry = DictionaryEntry(term: line, alias: nil)
            }

            if let alias = entry.alias {
                if !seenAliases.insert(alias).inserted {
                    continue
                }
            } else {
                if !seenPlainTerms.insert(entry.term).inserted {
                    continue
                }
            }

            entries.append(entry)

            if entries.count >= limit {
                break
            }
        }

        return entries
    }

    /// Returns the current on-disk modification date of the dictionary file, if available.
    public func currentModificationDate() -> Date? {
        lock.withLock {
            let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path)
            return attrs?[.modificationDate] as? Date
        }
    }

    /// Returns a content-aware fingerprint (inode, modification date, size, and SHA-256) of the dictionary file.
    public func currentFileFingerprint() -> FileFingerprint? {
        lock.withLock {
            computeFingerprintLocked()?.fingerprint
        }
    }

    private func withFile<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            try SharedDictionary.withLock(for: fileURL) {
                try ensureDefaultFileExistsLocked()
                return try body()
            }
        }
    }

    public func ensureDefaultFileExists() throws {
        try withFile {}
    }

    public func readRawText() throws -> String {
        try readSnapshot().text
    }

    /// Keep the editor's starting text and fingerprint tied to one read.
    public func readSnapshot() throws -> (text: String, fingerprint: FileFingerprint) {
        try withFile {
            guard let snapshot = computeFingerprintLocked(),
                  let text = String(data: snapshot.data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
            return (text, snapshot.fingerprint)
        }
    }

    public enum SaveError: Error { case changedOnDisk, tooManyTerms }

    public func saveRawText(_ text: String) throws {
        try withFile { try saveRawTextLocked(text) }
    }

    /// Compare and save inside the cross-process lock, including when the editor confirms an overwrite.
    @discardableResult
    public func saveRawText(_ text: String, ifUnchanged expected: FileFingerprint) throws -> FileFingerprint {
        try withFile {
            guard computeFingerprintLocked()?.fingerprint == expected else { throw SaveError.changedOnDisk }
            try saveRawTextLocked(text)
            guard let saved = computeFingerprintLocked(preloadedData: Data(text.utf8)) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return saved.fingerprint
        }
    }

    /// Loads and caches parsed dictionary entries, re-parsing whenever the file fingerprint changes.
    public func loadEntries() throws -> [DictionaryEntry] {
        try withFile {
            guard let snapshot = computeFingerprintLocked() else { throw CocoaError(.fileReadUnknown) }
            if let cachedEntries,
               cachedGeneration == cacheGeneration,
               cachedFileFingerprint == snapshot.fingerprint {
                return cachedEntries
            }

            guard let raw = String(data: snapshot.data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
            let parsed = Self.parse(text: raw)
            cachedGeneration = cacheGeneration
            cachedFileFingerprint = snapshot.fingerprint
            cachedEntries = parsed
            return parsed
        }
    }

    /// Appends a single term or `alias => term` rule to the dictionary file if valid and non-duplicate.
    @discardableResult
    public func appendTerm(_ rawInput: String) throws -> Bool {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("#"),
              trimmed.rangeOfCharacter(from: .newlines) == nil else {
            return false
        }

        let newParsed = Self.parse(text: trimmed)
        guard let newEntry = newParsed.first else {
            return false
        }

        return try withFile {
            let currentRaw = try String(contentsOf: fileURL, encoding: .utf8)
            let currentEntries = Self.parse(text: currentRaw)
            if currentEntries.count >= Self.maxTerms {
                return false
            }

            if let newAlias = newEntry.alias {
                if currentEntries.contains(where: { $0.alias == newAlias }) {
                    return false
                }
            } else {
                if currentEntries.contains(where: { $0.alias == nil && $0.term == newEntry.term }) {
                    return false
                }
            }

            var updated = currentRaw
            if !updated.isEmpty && !updated.hasSuffix("\n") {
                updated.append("\n")
            }
            updated.append(trimmed)
            updated.append("\n")
            try saveRawTextLocked(updated)
            return true
        }
    }

    private func ensureDefaultFileExistsLocked() throws {
        if !fileManager.fileExists(atPath: fileURL.path) {
            if let legacy = legacyMigrationURL, legacy.standardizedFileURL != fileURL.standardizedFileURL,
               fileManager.fileExists(atPath: legacy.path) {
                try saveRawTextLocked(String(contentsOf: legacy, encoding: .utf8))
                _migratedFromLegacy = true
            } else {
                try saveRawTextLocked(Self.defaultTemplate)
            }
        }
        guard let sharedRoot, !checkedLegacy else { return }
        skippedSources = try SharedDictionary.migrate(root: sharedRoot, into: fileURL) { data, name in
            guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
            try mergeLegacyLocked(text, from: name)
        }
        checkedLegacy = true
    }

    private func mergeLegacyLocked(_ text: String, from source: String) throws {
        var raw = try String(contentsOf: fileURL, encoding: .utf8)
        let current = Self.parse(text: raw)
        var aliases = [String: String]()
        var plain = Set<String>()
        for entry in current {
            if let alias = entry.alias { aliases[alias] = entry.term } else { plain.insert(entry.term) }
        }
        var additions = [String]()
        var conflicts = [String]()
        let imported = Self.parse(text: text, limit: Self.maxTerms + 1)
        for entry in imported {
            if let alias = entry.alias {
                let rule = "\(alias) => \(entry.term)"
                if let existing = aliases[alias] {
                    if existing != entry.term { conflicts.append("# 競合（\(source)） \(rule)") }
                    continue
                }
                additions.append(rule)
            } else if plain.insert(entry.term).inserted {
                let escaped = entry.term.hasPrefix("#") || entry.term.contains("=>")
                additions.append(escaped ? "=> \(entry.term)" : entry.term)
            }
        }
        guard current.count + additions.count <= Self.maxTerms, imported.count <= Self.maxTerms else {
            throw SaveError.tooManyTerms
        }
        // Retain alternate spellings as inactive comments. Never replace a user's current rule.
        if !conflicts.isEmpty {
            let lines = Set(raw.components(separatedBy: .newlines))
            additions += conflicts.filter { !lines.contains($0) }
        }
        guard !additions.isEmpty else { return }
        if !raw.isEmpty && !raw.hasSuffix("\n") { raw += "\n" }
        raw += additions.joined(separator: "\n") + "\n"
        try saveRawTextLocked(raw)
        _migratedFromLegacy = true
    }

    private func computeFingerprintLocked(preloadedData: Data? = nil) -> (fingerprint: FileFingerprint, data: Data)? {
        guard (try? SharedDictionary.validateIfPresent(fileURL)) != nil else { return nil }
        guard let data = preloadedData ?? (try? Data(contentsOf: fileURL)) else {
            return nil
        }
        let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path)
        let inode = (attrs?[.systemFileNumber] as? NSNumber)?.uint64Value
        let modDate = attrs?[.modificationDate] as? Date
        let size = (attrs?[.size] as? NSNumber)?.uint64Value
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return (
            FileFingerprint(inode: inode, modificationDate: modDate, size: size, contentSHA256: digest),
            data
        )
    }

    private func saveRawTextLocked(_ text: String) throws {
        guard Self.parse(text: text, limit: Self.maxTerms + 1).count <= Self.maxTerms else {
            throw SaveError.tooManyTerms
        }
        try SharedDictionary.write(Data(text.utf8), to: fileURL)
        cacheGeneration &+= 1
        cachedGeneration = nil
        cachedFileFingerprint = nil
        cachedEntries = nil
    }
}
