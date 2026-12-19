// SPDX-License-Identifier: MIT

import Foundation

/// Local cleanup, followed by tightly bounded, optional validated proposals.
enum JapaneseFormatting {
    // Require a repeated phrase ending in a particle, at a clause boundary and
    // followed by more speech. Keep emphasis ("すごくすごく") and full sentences.
    private static let restart = try? NSRegularExpression(
        pattern: #"(?:^|(?<=[、。！？!?\s]))([\p{Han}\p{Hiragana}\p{Katakana}ー々]{2,23}?[はがを])(?:、[ 　]?|[ 　])?(\1)(?=[ 　]?[\p{L}\p{N}「『])"#
    )
    // An object can be restarted mid-clause, with or without the first を.
    private static let repeatedObject = try? NSRegularExpression(
        pattern: #"(?:^|(?<=[のはがにで、。！？!?\s]))([\p{Han}\p{Katakana}ー]{2,12})(を、?[ 　]?)?(\1)(?=を[\p{L}])"#
    )
    // Without an intervening particle the repeated word could be intentional
    // (ドキドキを, ハラハラを). Limit this case to familiar dictation objects.
    private static let restartObjects: Set<Substring> = ["資料", "書類", "議事録", "メール", "文章", "原稿", "ファイル"]
    // A hesitant start after a sentence break can survive even smart mode.
    // Keep emphatic repetitions, interjections on their own and quoted text.
    private static let hesitantStart = try? NSRegularExpression(
        pattern: #"(?:^|(?<=[。！？!?\n]))(?:えっと|えーと|ええと)、[ 　]?(?=[\p{L}\p{N}])"#
    )
    private static let repeatedDate = try? NSRegularExpression(
        pattern: #"(?:^|(?<=[。！？!?\n])|(?<=えっと、)|(?<=えーと、)|(?<=ええと、))(今日|昨日|明日|明後日|来週|今週|来月|今月)\1(?=の[\p{Han}\p{Katakana}])"#
    )
    // Speech recognition sometimes emits "午後 3時". Never join two numbers or an English label.
    private static let speechGap = try? NSRegularExpression(
        pattern: #"(?<=[はがをに約前後らのとで]) (?=\d+(?:[.,]\d+)*[年月日時分秒円万億人個件回％%])|(?<=\d時) (?=\d{1,2}分)|(?<=[ぁ-ゖァ-ヺ\p{Han}]) (?=[！？])"#
    )
    // A finished polite clause followed by an explicit transition or request.
    // Apply even when the transcript omits a sentence boundary.
    private static let boundary = try? NSRegularExpression(
        pattern: #"(?:です|ます|ました|でした|ません|ください|でしょうか|ますか|ですか)(?=(?:それから(?![のは])|それと(?!も)|別件ですが|次に|最後に|ところで|よろしくお願|ご(?:確認|連絡|検討|対応)|[\p{Han}]{2,6}(?:したら|してから|を|に)[^。！？!?\n]{0,48}(?:ください|ます|ました|ません|です)(?:[。！？!?\n]|$)))"#
    )
    private static let literal = try? NSRegularExpression(
        pattern: #"https?://[!-~]+|(?:\d+(?:[.,:]\d+)*[年月日時分秒円万億人個件回％%]+)+|[A-Za-z0-9０-９]+(?:[+_./@%:,-][A-Za-z0-9０-９]+)*"#
    )

    static let minimumModelLength = 8

    // Only skip complete, familiar replies. A length or sentence-ending test alone
    // would also exclude requests containing recognition errors ("資料を天賦…").
    private static let finishedReply = try? NSRegularExpression(
        pattern: #"^(?:(?:はい|ええ)、)?(?:(?:どうも|本当に|いつも)?ありがとうございます|ありがとうございました|(?:どうぞ|引き続き|今後とも|こちらこそ)?よろしくお願い(?:いた)?します|(?:それ|これ|その内容|その方向|そのまま)でお願い(?:いた)?します|(?:了解|承知|確認)(?:いた)?しました|わかりました|分かりました|かしこまりました|お疲れ(?:様|さま)です|お世話になっております|問題ありません|大丈夫です)[。！!]$"#
    )

    static func isFinishedReply(_ text: String) -> Bool {
        guard text.utf8.count <= 72 else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return finishedReply?.firstMatch(in: text, range: range)?.range == range
    }

    static func shouldUseModel(_ text: String) -> Bool {
        text.count >= minimumModelLength && containsJapanese(text)
    }

    static func containsJapanese(_ text: String) -> Bool {
        text.range(of: #"[\p{Hiragana}\p{Katakana}\p{Han}]"#, options: .regularExpression) != nil
    }

    // The same numbers and the same negative ending do not establish that the
    // actors, units and exceptions still match. Check the entire utterance in
    // order. Only remove fillers from the reference, never from the proposal.
    static func preservesWording(_ proposal: String, original: String,
                                 protectedTerms: [String], allowCorrections: Bool) -> Bool {
        if original == proposal { return true }
        func matches(_ reference: String) -> Bool {
            proposal == reference || validated(
                proposal, for: reference[...], in: reference,
                protected: LocalPromptBuilder.protectedRanges(in: reference, terms: protectedTerms),
                allowCorrections: allowCorrections
            ) == proposal
        }
        if matches(original) { return true }
        let spoken = LocalPromptBuilder.removeObviousFillers(original, protectedTerms: protectedTerms)
        if spoken != original && matches(spoken) { return true }
        guard allowCorrections else { return false }
        let reference = JapaneseCorrections.corrected(
            spoken, protected: LocalPromptBuilder.protectedRanges(in: spoken, terms: protectedTerms)
        )
        return reference != spoken && matches(reference)
    }

    static func correctExplicitRepairs(_ text: String, protectedTerms: [String]) -> String {
        let revised = ExplicitValueCorrection.apply(
            SpokenIntroduction.correctingBirthplace(text, protectedTerms: protectedTerms),
            protectedTerms: protectedTerms
        )
        let whole = LocalPromptBuilder.protectedRanges(in: revised, terms: protectedTerms).isEmpty
            ? QuantityCorrection.apply(revised) : revised
        return whole == revised ? QuantityCorrection.correctingLists(in: revised, protectedTerms: protectedTerms) : whole
    }

    static func format(
        _ text: String, protectedTerms: [String], allowCorrections: Bool = true, using model: (any TextPolishing)?,
        onModelStart: (@Sendable () async -> Void)? = nil
    ) async throws -> String {
        try Task.checkCancellation()
        func lockedRanges(_ value: String) -> [NSRange] {
            let range = NSRange(value.startIndex..., in: value)
            let literals = literal?.matches(in: value, range: range).map(\.range) ?? []
            return literals + LocalPromptBuilder.protectedRanges(in: value, terms: protectedTerms)
        }
        let originalRanges = lockedRanges(text)
        let cleaned = cleaningSpeech(text, protected: originalRanges)
        let cleanRanges = cleaned == text ? originalRanges : lockedRanges(cleaned)
        let corrected = allowCorrections ? JapaneseCorrections.corrected(cleaned, protected: cleanRanges) : cleaned
        let source = allowCorrections ? correctExplicitRepairs(corrected, protectedTerms: protectedTerms) : corrected
        let protected = source == cleaned ? cleanRanges : lockedRanges(source)

        func finish(_ text: String) -> String {
            addParagraphs(text, protected: text == source ? protected : lockedRanges(text))
        }
        // A successful quantity edit has parsed and reconstructed the *entire*
        // utterance. No other prose is left for the model to correct.
        guard let model, source == corrected, !isFinishedReply(source) else { return finish(source) }
        var didStartModel = false

        // Prefer sentence boundaries. An unpunctuated monologue still needs formatting.
        var result = ""
        var remaining = source[...]
        while !remaining.isEmpty {
            try Task.checkCancellation()
            let window = remaining.prefix(360)
            let end: String.Index
            if window.endIndex == source.endIndex {
                end = source.endIndex
            } else if let boundary = window.dropFirst(120).lastIndex(where: { "。！？!?\n".contains($0) }) {
                end = source.index(after: boundary)
            } else {
                end = window.endIndex
            }

            let chunk = remaining[..<end]
            remaining = remaining[end...]
            // Preserve leading/trailing whitespace independently of model trimming.
            guard let start = chunk.firstIndex(where: { !$0.isWhitespace }),
                  let last = chunk.lastIndex(where: { !$0.isWhitespace }) else {
                result += chunk
                continue
            }
            let body = chunk[start...last]
            result += chunk[..<start]
            let input = String(body)
            guard shouldUseModel(input) else {
                result += chunk[start...]
                continue
            }
            do {
                if !didStartModel {
                    didStartModel = true
                    await onModelStart?()
                    try Task.checkCancellation()
                }
                let output = try await model.polishJapanese(text: input, allowCorrections: allowCorrections)
                try Task.checkCancellation()
                result += validated(
                    output, for: body, in: source, protected: protected, allowCorrections: allowCorrections
                ) ?? input
                result += chunk[body.endIndex...]
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                // Don't wait through a timeout for each subsequent chunk.
                return finish(result + source[start...])
            }
        }
        return finish(result)
    }

    // Apply sentence and paragraph breaks across the complete text, even across chunk boundaries
    // or if a model response was rejected. Never change a literal or quoted span.
    private static func addParagraphs(_ text: String, protected: [NSRange]) -> String {
        let matches = boundary?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        let breaks = Set(matches.map { NSMaxRange($0.range) })
        var result = ""
        var insertedStop = false
        for index in text.indices {
            let ch = text[index]
            result.append(ch)
            let next = text.index(after: index)
            let position = next.utf16Offset(in: text)
            let addStop = breaks.contains(position)
            guard addStop || "。！？!?".contains(ch) else { continue }
            guard !protected.contains(where: { NSLocationInRange(position - 1, $0) }) else { continue }
            if addStop {
                result.append("。")
                insertedStop = true
            }
            if startsNewTopic(text[next...]) { result.append("\n") }
        }
        if insertedStop, ["です", "ます", "ました", "でした", "ません", "ください"].contains(where: result.hasSuffix) {
            result.append("。")
        }
        return result
    }

    private static func cleaningSpeech(_ text: String, protected: [NSRange]) -> String {
        let fullRange = NSRange(text.startIndex..., in: text)
        func isEditable(_ range: NSRange) -> Bool {
            !protected.contains { NSIntersectionRange($0, range).length > 0 }
        }
        var removals = speechGap?.matches(in: text, range: fullRange).map(\.range).filter(isEditable) ?? []
        removals += hesitantStart?.matches(in: text, range: fullRange).map(\.range).filter(isEditable) ?? []
        for match in repeatedDate?.matches(in: text, range: fullRange) ?? [] where isEditable(match.range) {
            removals.append(match.range(at: 1))
        }
        for match in restart?.matches(in: text, range: fullRange) ?? [] {
            let first = match.range(at: 1)
            guard isEditable(match.range), let phrase = Range(first, in: text),
                  text[phrase].range(of: #"[\p{Han}\p{Katakana}]"#, options: .regularExpression) != nil
            else { continue }
            removals.append(NSRange(location: first.location, length: match.range(at: 2).location - first.location))
        }
        for match in repeatedObject?.matches(in: text, range: fullRange) ?? [] {
            let first = match.range(at: 1)
            guard isEditable(match.range), let phrase = Range(first, in: text),
                  text[phrase].range(of: #"[〇一二三四五六七八九十百千万億兆々]"#, options: .regularExpression) == nil
            else { continue }
            guard match.range(at: 2).location != NSNotFound || restartObjects.contains(text[phrase]) else { continue }
            removals.append(NSRange(location: first.location, length: match.range(at: 3).location - first.location))
        }
        var result = text
        var limit = fullRange.length
        for removal in removals.sorted(by: { $0.location > $1.location }) {
            if NSMaxRange(removal) <= limit, let range = Range(removal, in: result) {
                limit = removal.location
                result.removeSubrange(range)
            }
        }
        return result
    }

    // Align punctuation with the unchanged source. The only lexical exception
    // consumes a checked two-kanji word, without moving the source offsets.
    private static func validated(
        _ output: String, for chunk: Substring, in source: String, protected: [NSRange], allowCorrections: Bool
    ) -> String? {
        let cleaned = output.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
        var candidate = cleaned[...]
        var original = chunk
        var result = ""
        // Short conversational phrases can come back with a comma after every word.
        // Discard excessive comma insertions without losing valid sentence boundaries.
        let extraCommas = cleaned.filter { $0 == "、" }.count - chunk.filter { $0 == "、" }.count
        let tooManyCommas = extraCommas > max(1, chunk.count / 10)
        while !original.isEmpty || !candidate.isEmpty {
            let gap = original.prefix(while: isSeparator)
            let proposal = candidate.prefix(while: isSeparator)
            original = original[gap.endIndex...]
            candidate = candidate[proposal.endIndex...]

            // A period invented at a hard chunk boundary would split a word or phrase.
            if original.isEmpty, candidate.isEmpty, chunk.endIndex != source.endIndex, gap.isEmpty, proposal == "。" {
                break
            }
            var separator = proposal
            if gap != proposal {
                let offset = gap.startIndex.utf16Offset(in: source)
                let limit = gap.endIndex.utf16Offset(in: source)
                if proposal == "、", gap.isEmpty, tooManyCommas {
                    separator = gap
                } else {
                    guard !result.isEmpty,
                          !protected.contains(where: { $0.location < limit && offset < NSMaxRange($0) }),
                          allowedChange(from: gap, to: proposal, before: original, after: result)
                    else { return nil }
                }
            }
            result += separator
            if allowCorrections, !original.isEmpty, !candidate.isEmpty,
               original.prefix(2) != candidate.prefix(2),
               JapaneseCorrections.acceptsProposal(
                   from: original, to: candidate, after: result,
                   offset: original.startIndex.utf16Offset(in: source), protected: protected
               ) {
                result += candidate.prefix(2)
                original = original.dropFirst(2)
                candidate = candidate.dropFirst(2)
                continue
            }
            guard original.first == candidate.first else { return nil }
            guard let next = original.popFirst() else { break }
            result.append(next)
            candidate.removeFirst()
        }
        return result
    }

    private static func isSeparator(_ char: Character) -> Bool {
        char == "、" || char == "。" || char == "\n"
    }

    private static func isHiragana(_ character: Character) -> Bool {
        ("ぁ"..."ゖ").contains(character)
    }

    private static func startsNewTopic(_ text: Substring) -> Bool {
        if text.hasPrefix("それと"), !text.hasPrefix("それとも") { return true }
        if text.hasPrefix("それから") { return !text.hasPrefix("それからの") && !text.hasPrefix("それからは") }
        return ["ところで", "別件ですが", "話は変わ", "次に", "最後に"].contains { text.hasPrefix($0) }
    }

    private static func allowedChange(
        from old: Substring, to new: Substring, before remainder: Substring, after prefix: String
    ) -> Bool {
        let next = remainder.first
        guard let previous = prefix.last, !previous.isWhitespace else { return false }
        if new == "\n" { return old.isEmpty && "！？!?".contains(previous) && next != nil }
        if old == "。" { return new == "。\n" && next != nil }
        guard old.isEmpty || old == "、", !"「『（【！？!?".contains(previous) else { return false }
        if let next {
            guard !"」』）】！？!?".contains(next), !next.isWhitespace else { return false }
            if previous.isNumber && next.isNumber { return false }
            if ["ません", "ないで", "なかった", "なくて", "なければ", "ている", "ていま", "てくださ"].contains(where: remainder.hasPrefix) {
                return false
            }
            if new.hasPrefix("。") {
                let endings = ["です", "ます", "ました", "でした", "ません", "ください", "でしょう", "でしょうか", "くださいね",
                               "ましたか", "ますか", "ですか", "ませんか", "たよ", "たね", "るね", "てね", "るよ",
                               "だよ", "だね", "ですね", "ますね", "ますよ", "ですけど", "ありがとう", "思う", "だった"]
                guard endings.contains(where: prefix.hasSuffix),
                      !["が", "けど", "ので", "から", "のに", "よね", "んで", "という", "って"].contains(where: remainder.hasPrefix)
                else { return false }
            }
            // A different break in a kana sequence can give it a different
            // reading. Do not decide which side of a particle the word starts on.
            if old == "、" || new == "、" {
                if previous == "し" && remainder.hasPrefix("ない") { return false }
                if previous == "ま" && remainder.hasPrefix("せん") { return false }
                if ("では".contains(previous) && remainder.prefix(2).allSatisfy(isHiragana)
                    && prefix.suffix(3).allSatisfy(isHiragana)) { return false }
            }
            if previous.isASCII && next.isASCII && (previous.isLetter || previous.isNumber)
                && (next.isLetter || next.isNumber) { return false }
        } else {
            return new == "。"
        }
        return new == "。" || new == "。\n" || new == "、" || (old == "、" && new.isEmpty)
    }
}
