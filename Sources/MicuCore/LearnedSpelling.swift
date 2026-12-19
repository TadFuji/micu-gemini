// SPDX-License-Identifier: MIT

import Foundation

public enum LearnedSpelling {
    public static func apply(_ text: String, entries: [DictionaryEntry], protected: [String]) -> String {
        guard !entries.isEmpty else { return text }
        let rules = entries.compactMap { entry -> (String, String)? in
            guard let alias = entry.alias, alias.count >= 2, !entry.term.isEmpty, alias != entry.term else { return nil }
            return (alias, entry.term)
        }.sorted { $0.0.count > $1.0.count }
        // Keep the existing longest-first order within each initial-character bucket.
        // Most positions need to examine only a small fraction of the dictionary.
        var rulesByInitial: [Character: [(String, String)]] = [:]
        for rule in rules {
            if let initial = rule.0.first { rulesByInitial[initial, default: []].append(rule) }
        }
        let protectedTerms = (protected + entries.map(\.term)).filter { !$0.isEmpty }
        guard !rules.isEmpty else { return text }
        var ranges = LocalPromptBuilder.protectedRanges(in: text, terms: protectedTerms)
        let literal = try? NSRegularExpression(pattern: #"https?://[^\s]+|[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|(?:~|\.{1,2})?/[A-Za-z0-9_./%+~-]+|[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.%+~-]+)+"#)
        ranges += literal?.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range) ?? []
        func overlaps(_ start: String.Index, _ end: String.Index) -> Bool {
            let candidate = NSRange(start..<end, in: text)
            return ranges.contains { NSIntersectionRange($0, candidate).length > 0 }
        }
        var result = ""
        var index = text.startIndex
        var inCode = false
        while index < text.endIndex {
            if text[index] == "`" { inCode.toggle(); result.append(text[index]); index = text.index(after: index); continue }
            var replaced = false
            if !inCode {
                for (alias, term) in rulesByInitial[text[index], default: []] where text[index...].hasPrefix(alias) {
                    let end = text.index(index, offsetBy: alias.count)
                    if overlaps(index, end) { continue }
                    let before = index == text.startIndex ? nil : text[text.index(before: index)]
                    let after = end == text.endIndex ? nil : text[end]
                    let ascii = alias.unicodeScalars.allSatisfy { $0.isASCII }
                    func word(_ c: Character?) -> Bool {
                        guard let c else { return false }
                        return c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "." || c == "-")
                    }
                    // A final period in running prose is punctuation, unlike the dot in Github.com.
                    let sentencePeriod = after == "." && (text.index(after: end) == text.endIndex
                        || text[text.index(after: end)].isWhitespace)
                    if ascii && (word(before) || (word(after) && !sentencePeriod)) { continue }
                    if !ascii {
                        let particles: Set<Character> = ["を", "が", "は", "に", "へ", "と", "の", "で", "も", "、", "。", "！", "？", " ", "\n"]
                        if let after, after.isLetter, !particles.contains(after) {
                            let suffix = text[end...]
                            // Accept complete honorifics and common multi-character particles,
                            // but avoid treating a longer word as an honorific or particle.
                            let honorific = ["さん", "様", "先生"].contains { title in
                                guard suffix.hasPrefix(title) else { return false }
                                let tail = suffix.dropFirst(title.count)
                                guard let next = tail.first, next.isLetter else { return true }
                                return particles.contains(next) || tail.hasPrefix("から") || tail.hasPrefix("まで")
                            }
                            let fromOrUntil = (suffix.hasPrefix("から") && !suffix.hasPrefix("からだ")) || suffix.hasPrefix("まで")
                            if !honorific && !fromOrUntil { continue }
                        }
                        if let before, before.isLetter, !particles.contains(before) { continue }
                    }
                    result += term
                    index = end
                    replaced = true
                    break
                }
            }
            if !replaced { result.append(text[index]); index = text.index(after: index) }
        }
        return result
    }
}
