import Foundation

public final class GeminiPipeline {
    private let apiKey: String
    private let client: GeminiClient
    public private(set) var usageRecord: UsageRecord?

    public init(apiKey: String, transport: HTTPTransport = URLSessionTransport()) {
        self.apiKey = apiKey
        self.client = GeminiClient(transport: transport)
    }

    public func execute(audioFileURL: URL, mode: DictationMode, settings: AppSettings,
                        entries: [DictionaryEntry], learnedEntries: [DictionaryEntry] = [],
                        onStageChange: (@Sendable (AppPhase) async -> Void)? = nil) async throws -> DictationOutcome {
        usageRecord = nil
        try Task.checkCancellation()
        let needsPolish = mode == .english || (settings.enablePolish && !(settings.fastJapaneseInput && settings.usesJapaneseFormatting))
        // Validate the second stage before sending any audio or consuming quota.
        let polishModel = needsPolish ? try GeminiClient.resolvedPolishModel(settings.polishModel) : ""
        await onStageChange?(.transcribing(mode: mode))
        try Task.checkCancellation()
        let learned = mode == .normal && settings.enableEditLearning ? learnedEntries : []
        let hints = settings.sendDictionaryHints ? DictionaryStore.speechRecognitionHints(from: entries + learned, isJapanese: settings.languagePreset == .japanese, limit: 100) : []
        let audio = try Data(contentsOf: audioFileURL)
        // Preserve the recording used for manual retries. Long gaps in the WAV
        // can cause smart transcription to stop at the first complete passage.
        let parts = settings.languagePreset == .japanese ? DictationPauses.segments(audio) : [audio]
        var transcribeUsage = TokenUsage.zero
        var passages = [String]()
        for part in parts {
            try Task.checkCancellation()
            let transcript = try await client.transcribeWithUsage(
                audioData: part, languageCodes: [settings.languagePreset.localeIdentifier],
                customVocabulary: hints, apiKey: apiKey
            )
            transcribeUsage = transcribeUsage + transcript.usage
            usageRecord = UsageRecord(transcribeModel: GeminiClient.transcribeModel, transcribeUsage: transcribeUsage)
            try Task.checkCancellation()
            // Never type a partial dictation if the remaining request failed.
            let passage = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !passage.isEmpty else {
                if parts.count > 1 { throw LocalDictationError.incompleteTranscript }
                throw LocalDictationError.emptyTranscript
            }
            passages.append(passage)
        }
        let raw = passages.joined(separator: "\n\n")
        let protected = DictionaryStore.uniqueTerms(from: entries) + entries.compactMap(\.alias)
        var text = raw
        let protectedTerms = protected + learned.map(\.term) + learned.compactMap(\.alias)
        let japanese = mode == .normal && settings.languagePreset == .japanese
        let correctJapanese = japanese && settings.usesJapaneseFormatting && settings.enableJapaneseCorrections
        if correctJapanese {
            text = JapaneseFormatting.correctExplicitRepairs(raw, protectedTerms: protectedTerms)
        }
        if mode == .normal && settings.usesJapaneseFormatting && settings.enableSpokenLayout {
            text = SpokenLayout.apply(text, protectedTerms: protectedTerms)
        }
        let readyReply = japanese && settings.usesJapaneseFormatting && !settings.sendDictionaryHints
            && JapaneseFormatting.isFinishedReply(text)
        if needsPolish && !readyReply {
            await onStageChange?(.polishing(mode: mode))
            try Task.checkCancellation()
            let result = try await client.polishWithUsage(text: text, entries: settings.sendDictionaryHints ? entries + learned : [], model: polishModel, apiKey: apiKey, mode: mode, allowCorrections: japanese ? correctJapanese : settings.enableJapaneseCorrections)
            usageRecord = UsageRecord(transcribeModel: GeminiClient.transcribeModel, transcribeUsage: transcribeUsage, polishModel: polishModel, polishUsage: result.usage)
            let candidate = LocalPromptBuilder.cleanModelOutput(result.text, originalInput: text)
            // Compare against an explicitly corrected time only if Gemini actually made that edit.
            let baseline = correctJapanese
                ? Self.timeCorrectionBaseline(text, candidate: candidate, protectedTerms: protectedTerms) : text
            var suspicious = LocalPromptBuilder.isSuspiciousOutput(candidate, original: baseline, isTranslation: mode == .english)
            if mode == .normal {
                if text.filter({ $0 == "\n" }).count > candidate.filter({ $0 == "\n" }).count { suspicious = true }
                let locked = LocalPromptBuilder.protectedRanges(in: text, terms: protectedTerms)
                let literals = locked.compactMap { Range($0, in: text).map { String(text[$0]) } }
                for term in Set(literals) where !term.isEmpty {
                    if candidate.components(separatedBy: term).count < text.components(separatedBy: term).count { suspicious = true }
                }
                if Self.japaneseNumberTokens(baseline) != Self.japaneseNumberTokens(candidate) { suspicious = true }
                if japanese && JapaneseFormatting.containsJapanese(baseline) {
                    if !JapaneseFormatting.preservesWording(candidate, original: baseline,
                                                            protectedTerms: protectedTerms,
                                                            allowCorrections: correctJapanese) { suspicious = true }
                } else {
                    if Self.endsInNegation(baseline) != Self.endsInNegation(candidate) { suspicious = true }
                }
            }
            if suspicious {
                if mode == .english { throw LocalDictationError.polishingFailed("不適切な応答が返されました") }
                // Keep the original transcription (with deterministic corrections) for normal mode.
            } else {
                text = candidate
            }
        }
        if mode == .normal {
            text = DictionaryStore.applyLocalReplacements(to: text, entries: entries, allowKanjiReadingMatch: settings.enableKanjiReadingReplacement)
            text = LearnedSpelling.apply(text, entries: learned, protected: protected)
        } else {
            text = DictionaryStore.applyLocalReplacements(to: text, entries: DictionaryStore.englishSafeEntries(from: entries), allowKanjiReadingMatch: false)
        }
        if mode == .normal && settings.usesJapaneseFormatting {
            text = try await JapaneseFormatting.format(text, protectedTerms: protectedTerms, allowCorrections: settings.enableJapaneseCorrections, using: nil)
        }
        try Task.checkCancellation()
        return DictationOutcome(rawText: raw, finalText: text, wasPolished: usageRecord?.polishUsage != nil)
    }

    private static func endsInNegation(_ text: String) -> Bool {
        text.range(of: #"(?:ない|なかった|ません|ませんでした)(?:です|よ|ね|か)?[。！？!?\s]*$"#, options: .regularExpression) != nil
    }

    private static func timeCorrectionBaseline(_ text: String, candidate: String, protectedTerms: [String]) -> String {
        guard text.contains("時"), text.count <= 240,
              !ExplicitValueCorrection.referencesOtherTime(text),
              LocalPromptBuilder.protectedRanges(in: text, terms: protectedTerms).isEmpty else { return text }
        let hour = #"(?:[01]?[0-9]|2[0-3])時(?:半|[0-5]?[0-9]分)?"#
        let pattern = #"(^|[はをに])[ 　]*"# + hour + #"[、, ]+(?:いや|やっぱり|訂正して)[、, ]*("# + hour
            + #")(?=(?:です|でお願いします|にしてください)?[。！!]?$)"#
        let corrected = text.replacingOccurrences(of: pattern, with: "$1$2", options: .regularExpression)
        let punctuation = CharacterSet(charactersIn: "。！! ")
        return corrected.trimmingCharacters(in: punctuation) == candidate.trimmingCharacters(in: punctuation) ? corrected : text
    }

    private static func japaneseNumberTokens(_ text: String) -> [String] {
        let pattern = #"[0-9０-９一二三四五六七八九十百千万億兆零〇壱弐参]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }
}
