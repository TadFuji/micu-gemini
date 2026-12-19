// SPDX-License-Identifier: MIT
import Foundation

/// A restarted introduction can assign the same place to two roles before
/// stating a new birthplace. Two conflicting places alone are not a correction.
enum SpokenIntroduction {
    // Require an opening in first person or a greeting followed by a name.
    // Do not resolve conflicting biographical facts in arbitrary prose.
    private static let audience = #"(?:皆さん|みなさん|皆さま|皆様|みなさま)"#
    private static let hello = #"(?:こんにちは|こんばんは|おはようございます)"#
    private static let greeting = #"(?:"# + audience + #"、?)?"# + hello + #"([。！!、]?)"#
    private static let salutation = try! NSRegularExpression(pattern: "^" + audience + "(?=" + hello + "([。！!]?))")
    private static let name = #"[\p{Han}々ヶァ-ヺーA-Za-z]{1,10}(?:[ 　][\p{Han}ァ-ヺーA-Za-z]{1,10})?"#
    private static let opener = try! NSRegularExpression(
        pattern: #"^(?:"# + greeting + #"(?:私は|僕は)?"# + name + #"(?:です|と申します)|(?:私は|僕は)"#
            + name + #"です|"# + name + #"と申します)[。！!]"#
    )

    static func layout(in text: String) -> (end: Int, missingStop: Int?)? {
        guard let match = opener.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let gap = match.range(at: 1)
        let stop = gap.location != NSNotFound && gap.length == 0 ? gap.location : nil
        return (NSMaxRange(match.range), stop)
    }

    static func comma(in text: String, hasIntroduction: Bool) -> Int? {
        guard let match = salutation.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              hasIntroduction || match.range(at: 1).length > 0 else { return nil }
        return NSMaxRange(match.range)
    }

    // Limit implicit repairs to adjacent, subjectless statements with explicit
    // administrative suffixes. Do not infer a speaker change or a missing place.
    private static let place = #"[\p{Han}々ヶケヵァ-ヺー]{1,20}[都道府県市区町村]"#
    private static let birth = #"(?:で|に)(?:生まれ|産まれ)ました"#
    private static let residence = #"に(?:住んで|暮らして|居住して)。?(?:います|おります)"#
    private static let separator = #"[。、]?[ 　]?"#
    private static let statement = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[。！？!?\n]))("# + place + ")" + birth + separator
            + #"(いや[、 　]?)?((?:今は|現在は?)?\1"# + residence + ")" + separator
            + #"((?:[\p{Han}々ヶケヵ]{1,4}[都道府県]。)?"# + place + ")(" + birth + #")(?=[。！!\n]|$)"#
    )

    static func correctingBirthplace(_ text: String, protectedTerms: [String]) -> String {
        guard text.contains("まれました"), text.contains("住") || text.contains("暮らして") else { return text }
        let span = NSRange(text.startIndex..., in: text)
        let matches = statement.matches(in: text, range: span)
        guard matches.count == 1, let match = matches.first, layout(in: text)?.end == match.range.location,
              !LocalPromptBuilder.protectedRanges(in: text, terms: protectedTerms).contains(where: {
                  NSIntersectionRange($0, match.range).length > 0
              }),
              let range = Range(match.range, in: text),
              let first = Range(match.range(at: 1), in: text),
              let residence = Range(match.range(at: 3), in: text),
              let last = Range(match.range(at: 4), in: text),
              let predicate = Range(match.range(at: 5), in: text) else { return text }

        // Recognition may insert a stop inside a place or before an auxiliary.
        // Only join these fragments inside the fully matched three clauses.
        let birthplace = text[last].replacingOccurrences(of: "。", with: "")
        let previous = text[first]
        guard !birthplace.hasSuffix(previous), !previous.hasSuffix(birthplace),
              !birthplace.hasPrefix(previous), !previous.hasPrefix(birthplace) else { return text }
        // Differing administrative levels can describe the same birthplace.
        // Without an explicit repair marker, only compare places at the same level.
        if match.range(at: 2).location == NSNotFound {
            let administrativeLevels = ["都道府県", "市", "区", "町", "村"]
            guard let firstSuffix = previous.last, let lastSuffix = birthplace.last,
                  administrativeLevels.firstIndex(where: { $0.contains(firstSuffix) })
                    == administrativeLevels.firstIndex(where: { $0.contains(lastSuffix) }) else { return text }
        }
        let home = text[residence].replacingOccurrences(of: "。", with: "")
        return text.replacingCharacters(in: range, with: home + "。" + birthplace + text[predicate])
    }
}
