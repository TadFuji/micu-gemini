// SPDX-License-Identifier: MIT

import XCTest
@testable import MicuCore

final class ModelsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "dev.micu2.tests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
    }

    func testTriggerKeyAndLanguagePresetProperties() {
        XCTAssertEqual(TriggerKey.allCases, [.rightCommand, .rightOption, .functionKey])
        XCTAssertEqual(TriggerKey.rightCommand.keyCode, 54)
        XCTAssertEqual(TriggerKey.rightOption.keyCode, 61)
        XCTAssertEqual(TriggerKey.functionKey.keyCode, 63)

        XCTAssertEqual(LanguagePreset.allCases, [.japanese, .english])
        XCTAssertEqual(LanguagePreset.japanese.localeIdentifier, "ja-JP")
        XCTAssertEqual(LanguagePreset.english.localeIdentifier, "en-US")
    }

    func testAppSettingsLoadDefaultsAndRoundTrip() {
        let initial = AppSettings.load(from: defaults)
        XCTAssertEqual(initial, AppSettings())
        XCTAssertEqual(initial.triggerKey, .rightOption)
        XCTAssertEqual(initial.languagePreset, .japanese)
        XCTAssertTrue(initial.enablePolish)
        XCTAssertTrue(initial.enableJapaneseFormatting)
        XCTAssertTrue(initial.enableJapaneseCorrections)
        XCTAssertTrue(initial.enableEditLearning)
        XCTAssertTrue(initial.enableSpokenLayout)
        XCTAssertFalse(initial.fastJapaneseInput)
        XCTAssertTrue(initial.usesJapaneseFormatting)
        XCTAssertTrue(initial.playStartSound)
        XCTAssertTrue(initial.restoreClipboard)
        XCTAssertEqual(initial.minRecordingSeconds, 0.35, accuracy: 0.0001)

        let custom = AppSettings(
            triggerKey: .functionKey,
            languagePreset: .english,
            enablePolish: false,
            enableJapaneseFormatting: false,
            enableJapaneseCorrections: false,
            enableEditLearning: false,
            enableSpokenLayout: false,
            fastJapaneseInput: true,
            playStartSound: false,
            restoreClipboard: false,
            minRecordingSeconds: 0.5
        )
        custom.save(to: defaults)

        let reloaded = AppSettings.load(from: defaults)
        XCTAssertEqual(reloaded, custom)
        XCTAssertNotNil(defaults.data(forKey: "dev.micu.gemini.app.settings"))
    }

    func testAppSettingsPartialJSONAndCorruptedDataFallback() {
        defaults.set(Data("{invalid".utf8), forKey: "dev.micu.gemini.app.settings")
        XCTAssertEqual(AppSettings.load(from: defaults), AppSettings())

        let partial = #"{"triggerKey":"rightOption","enablePolish":false}"#
        defaults.set(Data(partial.utf8), forKey: "dev.micu.gemini.app.settings")
        let loaded = AppSettings.load(from: defaults)
        XCTAssertEqual(loaded.triggerKey, .rightOption)
        XCTAssertFalse(loaded.enablePolish)
        XCTAssertTrue(loaded.enableJapaneseFormatting)
        XCTAssertTrue(loaded.enableJapaneseCorrections)
        XCTAssertTrue(loaded.enableEditLearning)
        XCTAssertTrue(loaded.enableSpokenLayout)
        XCTAssertFalse(loaded.fastJapaneseInput)
        XCTAssertFalse(loaded.usesJapaneseFormatting)
        XCTAssertEqual(loaded.languagePreset, .japanese)
        XCTAssertTrue(loaded.playStartSound)
        XCTAssertTrue(loaded.restoreClipboard)
    }

    func testSharedDictionaryHintsRequireNewConsent() throws {
        let key = "dev.micu.gemini.app.settings"
        let legacy = #"{"sendDictionaryHints":true,"triggerKey":"functionKey","polishModel":"gemini-test","enablePolish":false,"enableEditLearning":false,"minRecordingSeconds":0.75}"#
        defaults.set(Data(legacy.utf8), forKey: key)

        var expected = AppSettings(triggerKey: .functionKey, enablePolish: false,
                                   enableEditLearning: false, minRecordingSeconds: 0.75)
        expected.polishModel = "gemini-test"
        var loaded = AppSettings.load(from: defaults)
        XCTAssertEqual(loaded, expected)

        for consent in [true, false] {
            loaded.sendDictionaryHints = consent
            loaded.save(to: defaults)
            expected.sendDictionaryHints = consent
            let reopened = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            XCTAssertEqual(AppSettings.load(from: reopened), expected)
            let data = try XCTUnwrap(reopened.data(forKey: key))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["sendSharedDictionaryHints"] as? Bool, consent)
            XCTAssertNil(json["sendDictionaryHints"])
        }
    }

    func testLegacyPreferencesAreNotMigrated() {
        defaults.set(Data(#"{"triggerKey":"functionKey"}"#.utf8), forKey: "dev.micu.local.app.settings")
        XCTAssertEqual(AppSettings.load(from: defaults), AppSettings())
    }

    func testHistoryItemRoundTrip() throws {
        let item = HistoryItem(
            id: UUID(),
            timestamp: Date(timeIntervalSince1970: 1_750_000_000),
            rawText: "raw",
            finalText: "final",
            mode: .english,
            wasPolished: true
        )
        let data = try JSONEncoder().encode(item)
        let decoded = try JSONDecoder().decode(HistoryItem.self, from: data)
        XCTAssertEqual(decoded, item)
    }

    func testStartSoundSynthesizerProducesValidShortLowAmplitudeWAV() {
        for mode in [DictationMode.normal, DictationMode.english] {
            let wav = StartSoundSynthesizer.makeStartChimeWAV(for: mode)
            let expectedSamples = Int((Double(StartSoundSynthesizer.sampleRate) * StartSoundSynthesizer.durationSeconds).rounded())
            XCTAssertEqual(wav.count, 44 + expectedSamples * 2)

            XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
            XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
            XCTAssertEqual(String(data: wav.subdata(in: 36..<40), encoding: .ascii), "data")

            var peakAmplitude: Int16 = 0
            for idx in 0..<expectedSamples {
                let offset = 44 + idx * 2
                let rawSample = UInt16(wav[offset]) | (UInt16(wav[offset + 1]) << 8)
                let sample = Int16(bitPattern: rawSample)
                let absSample = sample == Int16.min ? Int16.max : abs(sample)
                if absSample > peakAmplitude {
                    peakAmplitude = absSample
                }
            }

            XCTAssertGreaterThan(peakAmplitude, 1_000)
            XCTAssertLessThan(Double(peakAmplitude), Double(Int16.max) * 0.35)

            // Starts smoothly from zero to avoid speaker clicks
            let firstSample = Int16(bitPattern: UInt16(wav[44]) | (UInt16(wav[45]) << 8))
            XCTAssertEqual(firstSample, 0)
        }
    }
}
