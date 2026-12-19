import Foundation

public enum LocalDictationError: LocalizedError, Equatable, Sendable {
    case emptyTranscript
    case incompleteTranscript
    case polishingFailed(String)
    public var errorDescription: String? {
        switch self {
        case .emptyTranscript: return "音声が聞き取れませんでした。"
        case .incompleteTranscript: return "録音の一部を聞き取れなかったため、入力を止めました"
        case .polishingFailed(let detail): return "文章整形に失敗しました（\(detail)）。"
        }
    }
}

protocol TextPolishing: Sendable {
    func polishJapanese(text: String, allowCorrections: Bool) async throws -> String
}

/// Result produced by ``GeminiPipeline``.
public struct DictationOutcome: Sendable, Equatable {
    /// Raw transcript returned by Gemini before dictionary/filler processing.
    public let rawText: String
    /// Final text ready for clipboard pasting.
    public let finalText: String
    /// Whether the Gemini polishing or translation request completed.
    public let wasPolished: Bool

    /// Creates a completed dictation outcome.
    public init(
        rawText: String,
        finalText: String,
        wasPolished: Bool
    ) {
        self.rawText = rawText
        self.finalText = finalText
        self.wasPolished = wasPolished
    }
}
