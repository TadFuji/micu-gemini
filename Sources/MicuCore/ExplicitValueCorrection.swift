// SPDX-License-Identifier: MIT
import Foundation

/// Only remove an old value when the speaker explicitly restarts the same
/// field. In particular, never infer 午前 or 午後 from the discarded value.
enum ExplicitValueCorrection {
    private static let boundary = #"(?:^|(?<=[。！？!?\n]))[ 　]*"#
    private static let marker = #"(?:いや|やっぱり|訂正して|じゃなくて|じゃなかった|ではなくて)"#
    private static let repair = #"[、, 　]*"# + marker + #"[。、, 　]*"#
    private static let age = #"[0-9０-９]{1,3}[ 　]*(?:歳|才)"#
    private static let ageRepair = try! NSRegularExpression(
        pattern: boundary + #"(私は|僕は|年齢は)?(現在は?|今は)?[ 　]*"# + age + #"(?:で(?=じゃなかった))?"#
            + repair + #"(?:(現在は?|今は)。?)?[ 　]*("# + age + #")です(?=[。！!\n]|$)"#
    )
    private static let minutes = #"(?:半|[ 　]?[0-5０-５]?[0-9０-９]分)?"#
    // A pause can split a single request at either the hesitation or the
    // particle で. Only consume these fragments between two complete times.
    private static let timeRepair = #"[、, 　]*。?[ 　]*(?:"# + marker + #"|いやと)[。、, 　]*"#
        + #"(?:(?:え[ーえ]?っ?と(?:ね)?|あのね|ね)[。、, 　]*)?"#
    private static let otherTimeContext = #"前回|前々回|初回|以前|先日|昨日|一昨日|先週|先月|昨年|去年|一昨年|当初|従来|過去|昔|かつて|元々|もともと|さっき|前者|後者|一方|他方|片方|対して|対比|対照|比較|比べ|反対に|逆に|^前[はの]|その前[はの]"#
    private static let priorTimeContext = #"(?:^|[。！？!?\n、,])[ 　]*(?:"# + otherTimeContext
        + #")(?:は|では|については)?[、,][ 　]*$"#
    private static let timeRepairs = [
        ("", #"(?:[01０１]?[0-9０-９]|[2２][0-3０-３])"#),
        (#"(?:午前|午後)[ 　]?"#, #"(?:[0０]?[0-9０-９]|[1１][0-2０-２])"#)
    ].map { period, hour in
        // A repeated recognition token ("午後 3 3時") is only tolerated
        // in the discarded time, and only when both numbers are identical.
        let oldTime = period + "(" + hour + #")(?:[ 　]+\2)?時"# + minutes
        let newTime = period + hour + "時" + minutes
        return try! NSRegularExpression(
            pattern: #"(?:^|(?<=[。、！？!?\n]))[ 　]*([^\d。！？!?\n、]{1,24}?[はをに])[ 　]*"# + oldTime + timeRepair
                + "(" + newTime + #")(で。?お願いします|にします|にしてください|に変更してください)(?=[。！!\n]|$)"#
        )
    }

    static func referencesOtherTime(_ text: String) -> Bool {
        text.range(of: otherTimeContext, options: .regularExpression) != nil
    }

    static func apply(_ text: String, protectedTerms: [String]) -> String {
        guard text.contains("歳") || text.contains("才") || text.contains("時") else { return text }
        let span = NSRange(text.startIndex..., in: text)
        let protected = LocalPromptBuilder.protectedRanges(in: text, terms: protectedTerms)
        let repairs = ([ageRepair] + timeRepairs).flatMap { $0.matches(in: text, range: span) }
        // Each pattern accepts a single marker and a complete affirmative
        // ending. Process separate repairs in reverse, keeping source offsets.
        var result = text
        var limit = span.length
        for match in repairs.sorted(by: { $0.range.location > $1.range.location }) {
            guard NSMaxRange(match.range) <= limit, let range = Range(match.range, in: text),
                  let destination = Range(match.range, in: result),
                  !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { continue }
            func capture(_ i: Int) -> String {
                Range(match.range(at: i), in: text).map { String(text[$0]) } ?? ""
            }
            let value: String
            if match.regularExpression === ageRepair {
                let current = capture(3).isEmpty ? capture(2) : capture(3)
                value = capture(1) + current + capture(4).filter { !$0.isWhitespace } + "です"
            } else {
                let label = capture(1)
                // An earlier occurrence or a comparison can refer to a different
                // event. The next request need not correct its time.
                guard !referencesOtherTime(label),
                      text[..<range.lowerBound].range(of: priorTimeContext, options: .regularExpression) == nil
                else { continue }
                let ending = capture(4).replacingOccurrences(of: "で。お願いします", with: "でお願いします")
                value = label + capture(3).filter { !$0.isWhitespace } + ending
            }
            let indentation = text[range].prefix(while: \.isWhitespace)
            result.replaceSubrange(destination, with: indentation + value)
            limit = match.range.location
        }
        return result
    }
}
