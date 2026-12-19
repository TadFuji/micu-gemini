// SPDX-License-Identifier: MIT

import Foundation

/// The most recent interrupted recording is kept only for the current session.
public struct AudioRecovery: Sendable {
    public struct Recording: Sendable {
        public let data: Data
        public let mode: DictationMode
        public let language: LanguagePreset
        public let recordedAt: Date

        public var modeDescription: String {
            switch (language, mode) {
            case (.japanese, .normal): "日本語"
            case (.japanese, .english): "日本語 → 英語"
            case (.english, _): "英語"
            }
        }
    }
    public enum Attempt: Sendable { case new, retryToInput, retryToHistory }
    public private(set) var recording: Recording?
    public init() {}

    public mutating func failed(
        data: Data, mode: DictationMode, language: LanguagePreset, attempt: Attempt, at: Date
    ) {
        guard case .new = attempt else { return }
        recording = Recording(data: data, mode: mode, language: language, recordedAt: at)
    }

    public mutating func succeeded(attempt: Attempt) {
        switch attempt {
        case .new: break
        case .retryToInput, .retryToHistory: recording = nil
        }
    }
    public mutating func clear() { recording = nil }
}
