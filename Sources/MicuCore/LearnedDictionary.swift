// SPDX-License-Identifier: MIT
import Foundation
import CoreFoundation
import Darwin

public enum EditLearning {
    private static let japanese = Locale(identifier: "ja_JP")
    private static let tokenPattern = try! NSRegularExpression(pattern: #"[A-Za-z]{2,}|[ァ-ヺー]{2,}|[ぁ-ゖー]{2,}|[一-龯々]{2,}"#)
    private static let sensitive = ["@", "＠", "/", "\\", "`", "password", "パスワード", "暗証", "秘密", "token", "apikey", "api_key", "api key", "認証", "口座", "住所", "電話", "クレジット", "パスコード"]

    /// A script run handles unfamiliar names. The Japanese tokenizer also finds words
    /// next to particles in a continuous run, as in よしださん.
    private static func tokens(_ text: String) -> [Range<String.Index>] {
        var ranges = Set(tokenPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) })
        let cf = text as CFString
        if let tokenizer = CFStringTokenizerCreate(nil, cf, CFRange(location: 0, length: CFStringGetLength(cf)),
                                                   kCFStringTokenizerUnitWord, japanese as CFLocale) {
            while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
                let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                if let range = Range(NSRange(location: r.location, length: r.length), in: text) {
                    ranges.insert(range)
                }
            }
        }
        return ranges.filter { range in
            let word = text[range]
            guard isWord(String(word)) else { return false }
            func identifier(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_") }
            if word.allSatisfy(\.isASCII) {
                if range.lowerBound > text.startIndex && identifier(text[text.index(before: range.lowerBound)]) { return false }
                if range.upperBound < text.endIndex && identifier(text[range.upperBound]) { return false }
            }
            return true
        }
    }

    fileprivate static func isWord(_ word: String) -> Bool {
        (2...30).contains(word.count) && word.utf16.count <= 60 &&
        word.allSatisfy { $0.isLetter && !$0.isNumber } &&
        !["ない", "ません", "できない", "する", "しない"].contains(word)
    }

    private static func reading(_ word: String) -> String? {
        let cf = word as CFString
        let length = CFStringGetLength(cf)
        guard let tokenizer = CFStringTokenizerCreate(nil, cf, CFRange(location: 0, length: length),
                                                      kCFStringTokenizerUnitWord, japanese as CFLocale) else { return nil }
        var latin = ""
        var offset = 0
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard range.location == offset,
                  let part = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
                  !part.isEmpty else { return nil }
            offset += range.length
            latin += part
        }
        guard offset == length, !latin.isEmpty else { return nil }
        return latin.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: japanese)
            .replacingOccurrences(of: " ", with: "")
    }

    // The vowels inserted when borrowing a word often differ from its English spelling.
    private static func consonants(_ word: String) -> String {
        var latin = word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: japanese)
        for (source, target) in [("ce", "se"), ("ci", "si"), ("cy", "sy"), ("c", "k"),
                                  ("x", "ks"), ("l", "r"), ("j", "g"), ("v", "b")] {
            latin = latin.replacingOccurrences(of: source, with: target)
        }
        return latin.reduce(into: "") { result, c in
            if c.isASCII && c.isLetter && !"aeiouwy".contains(c) && result.last != c { result.append(c) }
        }
    }

    private static func plausible(_ old: String, _ new: String) -> Bool {
        if old.allSatisfy(\.isASCII) { return old.lowercased() == new.lowercased() }
        if new.allSatisfy(\.isASCII) {
            guard old.count >= 3, new.count >= 3,
                  old.unicodeScalars.allSatisfy({ (0x30A1...0x30FA).contains($0.value) || $0.value == 0x30FC }),
                  let latin = old.applyingTransform(.toLatin, reverse: false) else { return false }
            let key = consonants(latin)
            return key.count >= 2 && key == consonants(new)
        }
        guard let originalReading = reading(old) else { return false }
        return originalReading == reading(new)
    }

    public static func candidate(original: String, edited: String) -> DictionaryEntry? {
        guard !original.isEmpty, !edited.isEmpty, original != edited,
              original.utf16.count <= 300, edited.utf16.count <= 300,
              !sensitive.contains(where: { original.localizedCaseInsensitiveContains($0) || edited.localizedCaseInsensitiveContains($0) })
        else { return nil }
        let replacements = tokens(edited)
        var result: DictionaryEntry?
        for a in tokens(original) {
            for b in replacements where original[..<a.lowerBound] == edited[..<b.lowerBound]
                && original[a.upperBound...] == edited[b.upperBound...] {
                let old = String(original[a]), new = String(edited[b])
                guard plausible(old, new) else { continue }
                guard result == nil else { return nil }
                result = DictionaryEntry(term: new, alias: old)
            }
        }
        return result
    }
}

public final class LearnedDictionary: @unchecked Sendable {
    public static var defaultFileURL: URL { DictionaryStore.defaultFileURL.deletingLastPathComponent().appendingPathComponent("auto-added.json") }
    private struct Record: Codable { let term: String; let alias: String }
    private static let lock = NSRecursiveLock()
    private let fileURL: URL
    public init(fileURL: URL = LearnedDictionary.defaultFileURL) { self.fileURL = fileURL }
    public func entries() throws -> [DictionaryEntry] {
        try Self.lock.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
            let size = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size <= 1_048_576 else { throw CocoaError(.fileReadCorruptFile) }
            let records = try JSONDecoder().decode([Record].self, from: Data(contentsOf: fileURL))
            guard records.count <= DictionaryStore.maxTerms else { throw CocoaError(.fileReadCorruptFile) }
            var result: [DictionaryEntry] = []
            var index = Index([])
            for record in records {
                let entry = DictionaryEntry(term: record.term, alias: record.alias)
                guard index.insert(entry) else { throw CocoaError(.fileReadCorruptFile) }
                result.append(entry)
            }
            return result
        }
    }
    // Track both sides so an automatic rule cannot shadow a manual spelling or form a chain.
    private struct Index {
        var aliases: Set<String>
        var terms: Set<String>

        init(_ entries: [DictionaryEntry]) {
            aliases = Set(entries.compactMap { $0.alias?.lowercased() })
            terms = Set(entries.map { $0.term.lowercased() })
        }

        mutating func insert(_ entry: DictionaryEntry) -> Bool {
            guard let alias = entry.alias, alias != entry.term, EditLearning.isWord(alias),
                  EditLearning.isWord(entry.term) else { return false }
            let key = alias.lowercased(), target = entry.term.lowercased()
            guard !aliases.contains(key), !aliases.contains(target), !terms.contains(key) else { return false }
            aliases.insert(key)
            terms.insert(target)
            return true
        }
    }

    private func save(_ entries: [DictionaryEntry]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(entries.compactMap { e in e.alias.map { Record(term: e.term, alias: $0) } })
        let temporary = fileURL.deletingLastPathComponent().appendingPathComponent(".micu-\(UUID())")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        if rename(temporary.path, fileURL.path) != 0 {
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
    @discardableResult public func add(_ entry: DictionaryEntry, manual: [DictionaryEntry]) throws -> Bool {
        try Self.lock.withLock {
            let current = try entries()
            var index = Index(manual + current)
            guard current.count < DictionaryStore.maxTerms, index.insert(entry) else { return false }
            try save(current + [entry]); return true
        }
    }
    public func remove(_ entry: DictionaryEntry) throws {
        try Self.lock.withLock { let current = try entries(); try save(current.filter { $0 != entry }) }
    }
    public func merged(with manual: [DictionaryEntry]) -> [DictionaryEntry] {
        Self.lock.withLock {
            var result = manual
            var index = Index(manual)
            for entry in (try? entries()) ?? [] where index.insert(entry) { result.append(entry) }
            return result
        }
    }
}
