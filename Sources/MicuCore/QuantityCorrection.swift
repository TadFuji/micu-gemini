// SPDX-License-Identifier: MIT
import Foundation

// Only accept a complete list followed by a single explicit correction.
enum QuantityCorrection {
    private static let quantity = #"([1-9１-９][0-9０-９]{0,2}|[一二三四五六七八九]?十[一二三四五六七八九]?|[一二三四五六七八九])[ 　]*(個|房|本|枚|袋|箱|冊)"#
    private static let name = #"([ぁ-ゖァ-ヺー\p{Han}&&[^一二三四五六七八九十百千万億円]]{1,18}?)"#
    private static let item = try! NSRegularExpression(pattern: "^" + name + #"(を|は)?[ 　]*"# + quantity + "$")
    private static let correction = try! NSRegularExpression(
        pattern: #"^(.+?)[、,， 　]*(?:やっぱり|やはり|訂正して)[、,， 　]*"# + name + #"(?:は|を)[ 　]*"# + quantity + #"(にしてください|でお願いします|に変更してください)?([。！!]?)$"#
    )
    private static let delimiter = try! NSRegularExpression(pattern: #"[、,，][ 　]*"#)
    private static let markers = ["やっぱり", "やはり", "訂正して"]
    private static func normalize(_ text: String) -> String {
        let result = text.applyingTransform(.hiraganaToKatakana, reverse: false) ?? text
        return result
    }
    private static func captures(_ regex: NSRegularExpression, _ s: String) -> [String]? {
        let range = NSRange(s.startIndex..., in:s)
        guard let m = regex.firstMatch(in:s, range:range), m.range == range else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at:i), in:s).map { String(s[$0]) } ?? ""
        }
    }

    // A pause after a spoken counter can produce a spurious stop, or no
    // separator at all. Only bridge it before another explicit item + を.
    private static let bunches = [
        "ひと": "1", "ふた": "2", "み": "3", "よん": "4", "ご": "5",
        "ろく": "6", "なな": "7", "はち": "8", "きゅう": "9", "じゅう": "10", "じゅっ": "10"
    ]
    private static let bunch = "(?:" + bunches.keys.sorted().joined(separator: "|") + ")ふさ"
    private static let nextItem = #"(?=[ァ-ヺー\p{Han}]{1,18}を[ 　]*[1-9１-９][0-9０-９]{0,2}[ 　]*[個房本枚袋箱冊])"#
    private static let interrupted = #"(?<=を"# + bunch + #")。?[ 　]*"# + nextItem
    private static let spokenBunch = try! NSRegularExpression(
        pattern: #"(?<=[をはァ-ヺー\p{Han}]|ばなな|ぶどう)"# + bunch + #"(?=[、,，]|$)"#
    )
    private static let clause = #"[^。！？!?\r\n]"#
    private static let separateRequest = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[。！？!?\n]))((?:"# + clause + #"{1,120}?(?<=を"# + bunch + #")。[ 　]*"# + nextItem
            + #")?"# + clause + #"{1,180}?)(?:。[ 　]*|[、,， 　]*)(?:あ[、,，]?[ 　]*)?"#
            + #"((?:やっぱり|やはり|訂正して)[、,， 　]*"# + name + #"(?:は|を)[ 　]*"# + quantity
            + #")(?:にしてください|でお願いします|に変更してください)(?=[。！!]|$)"#
    )

    static func correctingLists(in text: String, protectedTerms: [String]) -> String {
        guard markers.reduce(0, { $0 + text.components(separatedBy: $1).count - 1 }) == 1,
              let match = separateRequest.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let list = Range(match.range(at: 1), in: text), text[list].contains(where: { "、,，".contains($0) }),
              let request = Range(match.range(at: 2), in: text),
              let whole = Range(match.range, in: text),
              !LocalPromptBuilder.protectedRanges(in: text, terms: protectedTerms).contains(where: {
                  NSIntersectionRange($0, match.range).length > 0
              }) else { return text }

        // Use the same checks for units, duplicate names and additional quantities
        // as a single spoken list. Preserve the source verbatim if parsing fails.
        var normalizedList = String(text[list]).replacingOccurrences(
            of: interrupted, with: "、", options: .regularExpression
        )
        for counter in spokenBunch.matches(in: normalizedList, range: NSRange(normalizedList.startIndex..., in: normalizedList)).reversed() {
            guard let range = Range(counter.range, in: normalizedList),
                  let number = bunches[String(normalizedList[range].dropLast(2))] else { return text }
            normalizedList.replaceSubrange(range, with: number + "房")
        }
        let ending = text[whole].hasSuffix("に変更してください") ? "に変更してください" : "でお願いします"
        let joined = normalizedList + "、" + text[request] + ending
        let corrected = apply(String(joined))
        guard corrected != joined else { return text }
        return text.replacingCharacters(in: whole, with: corrected)
    }

    static func apply(_ input: String) -> String {
        guard input.count <= 240, markers.reduce(0, { $0 + input.components(separatedBy:$1).count - 1 }) == 1,
              let edit = captures(correction, input) else { return input }
        let prefix = edit[1]
        let list = delimiter.stringByReplacingMatches(in: prefix, range:NSRange(prefix.startIndex...,in:prefix),withTemplate:"、")
            .components(separatedBy:"、")
        var output: [String] = []
        var matched = false
        var unique = Set<String>()
        for raw in list {
            let value = raw.replacingOccurrences(of:#"^(バナナ|ばなな)(を|は)?[ 　]*(?:(?:じゅう|じゅっ|ジュウ|ジュッ)(?:ふさ|フサ|房)|(?:10|１０|十)[ 　]*(?:ふさ|フサ))$"#,with:"$1$2"+" 10房",options:.regularExpression)
            guard let parts = captures(item, value) else { return input }
            let key = normalize(parts[1])
            guard unique.insert(key).inserted,
                  !["アト","追加","プラス","合計","全部","別ニ","残リ"].contains(where: key.hasSuffix)
            else { return input }
            let replace = key == normalize(edit[2])
            if replace {
                guard edit[4] == parts[4] else { return input }
                matched = true
            }
            output.append(parts[1]+parts[2]+(replace ? edit[3] : parts[3])+parts[4])
        }
        guard matched else { return input }
        let ending = edit[5]
        return output.joined(separator:"、") + ending + edit[6]
    }
}
