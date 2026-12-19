// SPDX-License-Identifier: MIT

import Foundation

/// Modifier key used to trigger push-to-talk dictation.
public enum TriggerKey: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Right Command key (`kVK_RightCommand`, key code `54`).
    case rightCommand
    /// Right Option key (`kVK_RightOption`, key code `61`).
    case rightOption
    /// Function / Globe key (`kVK_Function`, key code `63`).
    case functionKey

    public var id: String { rawValue }

    /// macOS virtual key code corresponding to this trigger key.
    public var keyCode: UInt16 {
        switch self {
        case .rightCommand: return 54
        case .rightOption: return 61
        case .functionKey: return 63
        }
    }

    /// Localized Japanese display label shown in settings UI.
    public var displayName: String {
        switch self {
        case .rightCommand: return "右 Command キー長押し"
        case .rightOption: return "右 Option キー長押し"
        case .functionKey: return "Fn（地球儀）キー長押し"
        }
    }

    /// Compact badge label for menu bar and status indicators.
    public var shortName: String {
        switch self {
        case .rightCommand: return "右 ⌘"
        case .rightOption: return "右 ⌥"
        case .functionKey: return "Fn"
        }
    }
}

/// Speech recognition language preset.
public enum LanguagePreset: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Japanese (`ja-JP`).
    case japanese
    /// English (`en-US`).
    case english

    public var id: String { rawValue }

    /// BCP-47 language identifier sent to Gemini.
    public var localeIdentifier: String {
        switch self {
        case .japanese: return "ja-JP"
        case .english: return "en-US"
        }
    }

    /// Localized Japanese display label shown in settings UI.
    public var displayName: String {
        switch self {
        case .japanese: return "日本語（おすすめ）"
        case .english: return "英語"
        }
    }
}

/// Persisted user preferences for hotkey behavior, Gemini polishing, and pasting.
public struct AppSettings: Codable, Sendable, Equatable {
    public static let defaultPolishModel = "gemini-3.5-flash-lite"
    private static let defaultsKey = "dev.micu.gemini.app.settings"
    public var polishModel: String = defaultPolishModel
    public var sendDictionaryHints: Bool = false

    /// Modifier key held down to record dictation.
    public var triggerKey: TriggerKey
    /// Preferred speech recognition language preset.
    public var languagePreset: LanguagePreset
    /// Whether normal-mode dictation performs cleanup after transcription.
    public var enablePolish: Bool
    /// Preserve this choice even when cleanup is temporarily disabled.
    public var enableJapaneseFormatting: Bool
    /// Permit contextual spelling and explicit weekday repairs in Japanese normal mode.
    public var enableJapaneseCorrections: Bool
    /// Learn and use explicit spelling corrections in supported, authorized inputs.
    public var enableEditLearning: Bool
    /// Interpret explicit line, paragraph and numbered list commands in Japanese.
    public var enableSpokenLayout: Bool
    /// Skip generative polishing in Japanese normal mode only.
    public var fastJapaneseInput: Bool

    /// Whether to request punctuation and paragraph breaks for normal Japanese dictation.
    public var usesJapaneseFormatting: Bool {
        enablePolish && languagePreset == .japanese && enableJapaneseFormatting
    }
    /// Whether a soft short chime plays when recording begins.
    public var playStartSound: Bool
    /// Whether the user's previous clipboard contents are restored after pasting dictated text.
    public var restoreClipboard: Bool
    /// Whether hiragana dictionary aliases may also match kanji/mixed words by reading (opt-in; default false).
    public var enableKanjiReadingReplacement: Bool
    /// Minimum hold duration, in seconds, required before a recording is transcribed rather than discarded.
    public var minRecordingSeconds: Double

    /// Creates a settings value with explicit or default options.
    public init(
        triggerKey: TriggerKey = .rightOption,
        languagePreset: LanguagePreset = .japanese,
        enablePolish: Bool = true,
        enableJapaneseFormatting: Bool = true,
        enableJapaneseCorrections: Bool = true,
        enableEditLearning: Bool = true,
        enableSpokenLayout: Bool = true,
        fastJapaneseInput: Bool = false,
        playStartSound: Bool = true,
        restoreClipboard: Bool = true,
        enableKanjiReadingReplacement: Bool = false,
        minRecordingSeconds: Double = 0.35
    ) {
        self.triggerKey = triggerKey
        self.languagePreset = languagePreset
        self.enablePolish = enablePolish
        self.enableJapaneseFormatting = enableJapaneseFormatting
        self.enableJapaneseCorrections = enableJapaneseCorrections
        self.enableEditLearning = enableEditLearning
        self.enableSpokenLayout = enableSpokenLayout
        self.fastJapaneseInput = fastJapaneseInput
        self.playStartSound = playStartSound
        self.restoreClipboard = restoreClipboard
        self.enableKanjiReadingReplacement = enableKanjiReadingReplacement
        self.minRecordingSeconds = minRecordingSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case polishModel
        case sendDictionaryHints = "sendSharedDictionaryHints"
        case triggerKey, languagePreset, enablePolish, enableJapaneseFormatting
        case enableJapaneseCorrections, enableEditLearning, enableSpokenLayout, fastJapaneseInput
        case playStartSound, restoreClipboard, enableKanjiReadingReplacement, minRecordingSeconds
    }

    /// Decodes persisted settings with forward-compatible defaults for missing fields.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        self.polishModel = try container.decodeIfPresent(String.self, forKey: .polishModel) ?? Self.defaultPolishModel
        self.sendDictionaryHints = try container.decodeIfPresent(Bool.self, forKey: .sendDictionaryHints) ?? false
        self.triggerKey = try container.decodeIfPresent(TriggerKey.self, forKey: .triggerKey) ?? defaults.triggerKey
        self.languagePreset = try container.decodeIfPresent(LanguagePreset.self, forKey: .languagePreset) ?? defaults.languagePreset
        self.enablePolish = try container.decodeIfPresent(Bool.self, forKey: .enablePolish) ?? defaults.enablePolish
        self.enableJapaneseFormatting = try container.decodeIfPresent(Bool.self, forKey: .enableJapaneseFormatting) ?? defaults.enableJapaneseFormatting
        self.enableJapaneseCorrections = try container.decodeIfPresent(Bool.self, forKey: .enableJapaneseCorrections) ?? defaults.enableJapaneseCorrections
        self.enableEditLearning = try container.decodeIfPresent(Bool.self, forKey: .enableEditLearning) ?? defaults.enableEditLearning
        self.enableSpokenLayout = try container.decodeIfPresent(Bool.self, forKey: .enableSpokenLayout) ?? defaults.enableSpokenLayout
        self.fastJapaneseInput = try container.decodeIfPresent(Bool.self, forKey: .fastJapaneseInput) ?? defaults.fastJapaneseInput
        self.playStartSound = try container.decodeIfPresent(Bool.self, forKey: .playStartSound) ?? defaults.playStartSound
        self.restoreClipboard = try container.decodeIfPresent(Bool.self, forKey: .restoreClipboard) ?? defaults.restoreClipboard
        self.enableKanjiReadingReplacement =
            try container.decodeIfPresent(Bool.self, forKey: .enableKanjiReadingReplacement) ?? defaults.enableKanjiReadingReplacement
        self.minRecordingSeconds = try container.decodeIfPresent(Double.self, forKey: .minRecordingSeconds) ?? defaults.minRecordingSeconds
    }

    /// Loads settings from `UserDefaults` for this edition only, returning default ``AppSettings`` if absent or unreadable.
    public static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        if let data = defaults.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            return decoded
        }
        return AppSettings()
    }

    /// Encodes and persists the settings as JSON in `UserDefaults`.
    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// Output mode for a dictation session.
public enum DictationMode: String, Codable, Sendable, Equatable {
    /// Standard dictation mode preserving the spoken language.
    case normal
    /// English translation and organization mode triggered by holding Shift alongside the trigger key.
    case english
}

/// Single recorded dictation entry storing both raw transcription and final output text.
public struct HistoryItem: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let rawText: String
    public let finalText: String
    public let mode: DictationMode
    /// Whether this dictation was polished by the pipeline.
    public let wasPolished: Bool

    /// Creates a history item capturing raw transcription, pasted text, mode, and cleanup state.
    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        rawText: String,
        finalText: String,
        mode: DictationMode = .normal,
        wasPolished: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.rawText = rawText
        self.finalText = finalText
        self.mode = mode
        self.wasPolished = wasPolished
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.timestamp = try container.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
        self.rawText = try container.decode(String.self, forKey: .rawText)
        self.finalText = try container.decode(String.self, forKey: .finalText)
        self.mode = try container.decodeIfPresent(DictationMode.self, forKey: .mode) ?? .normal
        self.wasPolished = try container.decodeIfPresent(Bool.self, forKey: .wasPolished) ?? false
    }
}

/// Observable lifecycle state of the dictation pipeline for HUD and menu bar presentation.
public enum AppPhase: Sendable, Equatable {
    case idle
    case recording(elapsed: TimeInterval, level: Float, mode: DictationMode)
    case transcribing(mode: DictationMode)
    case polishing(mode: DictationMode)
    case done(String)
    case error(String)
}
