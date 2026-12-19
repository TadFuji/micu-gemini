// SPDX-License-Identifier: MIT
import Foundation

/// Applies only clearly delimited, explicit spoken layout commands.
public enum SpokenLayout {
    public static func apply(_ text: String, protectedTerms: [String] = []) -> String {
        // Lists are deliberately limited to a complete, explicitly numbered utterance.
        if let list = numberedList(text, protectedTerms: protectedTerms) { return list }
        guard text.contains("改行") || text.contains("次の行") || text.contains("段落") else { return text }
        let pattern = #"([。！？!?])([ \t]*)(改行|次の行へ|次の行|新しい段落|段落を変えて)(?:[、,][ \t]*|(?=[^\n、,]))(?=[^\n])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let original = text as NSString
        let protected = LocalPromptBuilder.protectedRanges(in: text, terms: protectedTerms)
        let result = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: original.length)).reversed() {
            let commandRange = match.range(at: 3)
            guard !protected.contains(where: { NSIntersectionRange($0, commandRange).length > 0 }) else { continue }
            guard let end = Range(match.range, in: text)?.upperBound else { continue }
            let following = text[end...].prefix(120).prefix { !"。！？!?\n".contains($0) }
            // A description or negation is not a command to change the document.
            let rejected = ["しな", "しません", "不要", "とは", "という", "と言", "と書", "の意味",
                            "のこと", "について", "を入れない", "です", "があります", "しよう", "してください",
                            "必要です", "必要でした", "必要ありません"]
            guard let first = following.first, !first.isWhitespace, !"、,」』".contains(first),
                  !rejected.contains(where: { following.hasPrefix($0) }) else { continue }
            let command = original.substring(with: commandRange)
            let matched = original.substring(with: match.range)
            if !matched.contains("、") && !matched.contains(",") {
                guard command != "改行", isSeparateSentence(after: command, following: String(following)) else { continue }
            }
            let replaceRange = NSRange(location: match.range(at: 2).location,
                                       length: NSMaxRange(match.range) - match.range(at: 2).location)
            result.replaceCharacters(in: replaceRange, with: ["改行", "次の行", "次の行へ"].contains(command) ? "\n" : "\n\n")
        }
        return result as String
    }

    // Transcription can omit the pause after an instruction. Require a word boundary
    // and a complete polite clause to avoid cutting compounds such as 次の行動.
    private static func isSeparateSentence(after command: String, following: String) -> Bool {
        let ambiguous = ["を", "は", "が", "の", "に", "も", "で", "へ", "から", "まで", "なら", "には", "だけ",
                         "進", "移", "戻", "送", "書", "続", "変え", "入れ", "分け", "開始", "追加", "挿入", "番号",
                         "動", "事", "程", "先", "列", "間", "末", "頭", "目", "って", "とし", "すると", "する"]
        guard !ambiguous.contains(where: { following.hasPrefix($0) }),
              ["です", "ます", "ました", "でした", "ません", "ください", "でしょうか", "ますか", "ですか"]
                .contains(where: { following.hasSuffix($0) }) else { return false }
        let sample = command + following
        let boundary = command.utf16.count
        guard let tokenizer = CFStringTokenizerCreate(nil, sample as CFString, CFRange(location: 0, length: sample.utf16.count),
                                                      kCFStringTokenizerUnitWord, Locale(identifier: "ja_JP") as CFLocale)
        else { return false }
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            if range.location + range.length >= boundary { return range.location + range.length == boundary }
        }
        return false
    }

    private static func numberedList(_ text: String, protectedTerms: [String]) -> String? {
        guard text.hasPrefix("箇条書き"), !text.contains("\n") else { return nil }
        let source = text as NSString
        let prefixLength = ("箇条書き" as NSString).length
        let numberPattern = #"(?:[0-9０-９]+|[一二三四五六七八九十]+)つ目"#
        let pattern = #"(?:[、,][ \t]*|[ \t]+)("# + numberPattern + #")[、,][ \t]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let anyOrdinal = try? NSRegularExpression(pattern: numberPattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(location: prefixLength, length: source.length - prefixLength))
        guard (2...10).contains(matches.count), matches.first?.range.location == prefixLength else { return nil }
        let kanji = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
        var items: [String] = []
        var itemRanges: [NSRange] = []
        for (index, match) in matches.enumerated() {
            let ordinal = source.substring(with: match.range(at: 1)).precomposedStringWithCompatibilityMapping
            guard ordinal == "\(index + 1)つ目" || ordinal == "\(kanji[index])つ目" else { return nil }
            let start = NSMaxRange(match.range)
            let end = index + 1 < matches.count ? matches[index + 1].range.location : source.length
            guard end > start else { return nil }
            let range = NSRange(location: start, length: end - start)
            let item = source.substring(with: range)
            guard !item.trimmingCharacters(in: .whitespaces).isEmpty,
                  !item.contains("、"), !item.contains(","),
                  !item.contains("しない"), !item.contains("とは"), !item.contains("と言"),
                  anyOrdinal.firstMatch(in: item, range: NSRange(location: 0, length: (item as NSString).length)) == nil else { return nil }
            items.append(item)
            itemRanges.append(range)
        }
        // A protected phrase may be an item, but must not overlap the instructions.
        let protected = LocalPromptBuilder.protectedRanges(in: text, terms: protectedTerms)
        guard !protected.contains(where: { range in
            !itemRanges.contains(where: { NSIntersectionRange($0, range) == range })
        }) else { return nil }
        return items.map { "・" + $0 }.joined(separator: "\n")
    }
}
