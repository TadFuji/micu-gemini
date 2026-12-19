// SPDX-License-Identifier: MIT

import Foundation
import XCTest
@testable import MicuCore

final class DictationPausesTests: XCTestCase {
    // Each segment specifies a sample value and its duration in 20 ms windows.
    private func pcm(_ segments: [(Int16, Int)]) -> Data {
        var samples: [Int16] = []
        for (value, windows) in segments {
            samples.append(contentsOf: repeatElement(value.littleEndian, count: windows * 320))
        }
        return samples.withUnsafeBytes { Data($0) }
    }

    private func littleEndian<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private func chunk(_ id: String, _ body: Data) -> Data {
        var result = Data(id.utf8)
        result.append(littleEndian(UInt32(body.count)))
        result.append(body)
        if body.count % 2 != 0 { result.append(0x7f) }
        return result
    }

    private func format(sampleRate: UInt32 = 16_000, extended: Bool = false) -> Data {
        var result = littleEndian(UInt16(1))
        result.append(littleEndian(UInt16(1)))
        result.append(littleEndian(sampleRate))
        result.append(littleEndian(sampleRate * 2))
        result.append(littleEndian(UInt16(2)))
        result.append(littleEndian(UInt16(16)))
        if extended { result.append(littleEndian(UInt16(0))) }
        return chunk("fmt ", result)
    }

    private func riff(_ chunks: [Data]) -> Data {
        var body = Data("WAVE".utf8)
        for chunk in chunks { body.append(chunk) }
        var result = Data("RIFF".utf8)
        result.append(littleEndian(UInt32(body.count)))
        result.append(body)
        return result
    }

    private func wave(_ segments: [(Int16, Int)]) -> Data {
        riff([format(), chunk("data", pcm(segments))])
    }

    func testMultiplePausesKeepBothSidesAndLeadingAndTrailingSilence() {
        let original = wave([(0, 50), (2_000, 800), (32, 60), (-32_768, 20), (-32, 30), (33, 600), (0, 50)])
        let expected = wave([(0, 50), (2_000, 800), (32, 16), (-32_768, 20), (-32, 16), (33, 600), (0, 50)])
        XCTAssertEqual(DictationPauses.compact(original), expected)
    }

    func testShortRecordingShortPauseAndEntireSilenceRemainIdentical() {
        for original in [
            wave([(1_000, 700), (0, 99), (1_000, 700)]), // 29.98 seconds
            wave([(1_000, 750), (0, 29), (-1_000, 750)]),
            wave([(0, 1600)]),
            wave([(0, 200), (1_000, 1300), (0, 200)]),
        ] {
            XCTAssertEqual(DictationPauses.compact(original), original)
        }
    }

    func testExactDurationThresholdAndWindowContainingNoise() {
        var pause = pcm([(0, 60)])
        let noiseOffset = (29 * 320 + 10) * 2
        pause.replaceSubrange(noiseOffset..<(noiseOffset + 2), with: littleEndian(Int16(-33)))
        let before = pcm([(1_000, 700)])
        let after = pcm([(1_000, 740)])
        let original = riff([format(), chunk("data", before + pause + after)])
        // The noise splits the pause into a 580 ms run and a 600 ms run.
        let expected = riff([format(), chunk("data", before + pause.prefix(30 * 640) + pcm([(0, 16)]) + after)])
        XCTAssertEqual(DictationPauses.compact(original), expected)
    }

    func testPreservesPaddedAncillaryChunksAndExtendedPcmFormat() {
        let prefix = chunk("JUNK", Data([1, 2, 3]))
        let suffix = chunk("LIST", Data("INFO".utf8))
        let original = riff([prefix, format(extended: true), chunk("FLLR", Data([0, 0])), chunk("data", pcm([(1_000, 750), (0, 40), (-1_000, 750)])), suffix])
        let expected = riff([prefix, format(extended: true), chunk("FLLR", Data([0, 0])), chunk("data", pcm([(1_000, 750), (0, 16), (-1_000, 750)])), suffix])
        XCTAssertEqual(DictationPauses.compact(original), expected)
        let sliced = (Data([1, 2, 3]) + original).dropFirst(3)
        XCTAssertEqual(DictationPauses.compact(sliced), expected)
    }

    func testSegmentsChooseNearestMiddlePauseAtExactDurationThreshold() {
        let before = chunk("JUNK", Data([1, 2, 3]))
        let after = chunk("LIST", Data("INFO".utf8))
        func wrapped(_ samples: [(Int16, Int)]) -> Data {
            riff([before, format(), chunk("data", pcm(samples)), after])
        }
        let original = wrapped([
            (0, 20), (1_000, 730), (0, 40), (33, 1700), (-32, 40),
            (-33, 450), (32, 40), (-32_768, 1000), (0, 30), (4_000, 1930), (0, 20),
        ])
        let expected = [
            wrapped([(0, 20), (1_000, 730), (0, 16), (33, 1700), (-32, 16), (-33, 450), (32, 8)]),
            wrapped([(32, 8), (-32_768, 1000), (0, 16), (4_000, 1930), (0, 20)]),
        ]
        XCTAssertEqual(DictationPauses.segments(original), expected)
        XCTAssertEqual(DictationPauses.compact(original), wrapped([
            (0, 20), (1_000, 730), (0, 16), (33, 1700), (-32, 16),
            (-33, 450), (32, 16), (-32_768, 1000), (0, 16), (4_000, 1930), (0, 20),
        ]))
    }

    func testSegmentsFallBackToSingleCompactedRecordingWithoutEligiblePause() {
        for original in [
            wave([(1_000, 2980), (0, 40), (2_000, 2979)]), // 119.98 seconds
            wave([(1_000, 2980), (0, 39), (2_000, 2981)]), // 780 ms pause
            wave([(1_000, 1000), (0, 100), (2_000, 4900)]), // outside middle third
            wave([(0, 3000), (1_000, 3000)]), // leading silence
            wave([(1_000, 3000), (0, 3000)]), // trailing silence
            wave([(0, 6000)]), // entirely silent
        ] {
            XCTAssertEqual(DictationPauses.segments(original), [DictationPauses.compact(original)])
        }
    }

    func testUnsafeOrUnsupportedWavesAreUnchanged() {
        let audio = chunk("data", pcm([(1_000, 750), (0, 40), (-1_000, 750)]))
        let valid = riff([format(), audio])
        var outOfBounds = valid
        outOfBounds.replaceSubrange(40..<44, with: littleEndian(UInt32.max))
        var invalidAlignment = valid
        invalidAlignment.replaceSubrange(32..<34, with: littleEndian(UInt16(1)))
        let inputs = [
            Data(), Data("RIFF".utf8), Data(valid.dropLast()), outOfBounds, invalidAlignment,
            riff([format(sampleRate: 8_000), audio]), riff([audio, format()]),
            riff([format(), format(), audio]), riff([format(), audio, audio]),
            riff([format(), chunk("data", pcm([(1_000, 1500)]) + Data([0]))]),
            riff([format(), audio, chunk("cue ", Data([0, 0, 0, 0]))]),
            riff([format(), audio, Data("SHORT".utf8)]),
        ]
        for input in inputs {
            XCTAssertEqual(DictationPauses.compact(input), input)
            XCTAssertEqual(DictationPauses.segments(input), [input])
        }
    }

    func testBackgroundNoiseSplitKeepsEverySampleAndNeedsLoudSpeechOnBothSides() {
        for (length, pause) in [(1_500, 40), (3_000, 16)] {
            let recording = wave([(6_000, length), (-380, pause), (-32_768, length)])
            XCTAssertEqual(DictationPauses.segments(recording), [
                wave([(6_000, length), (-380, pause / 2)]),
                wave([(-380, pause / 2), (-32_768, length)])
            ])
            for uninterrupted in [
                wave([(6_000, length), (385, pause), (6_000, length)]),
                wave([(6_000, length), (200, pause - 1), (6_000, length)]),
                wave([(6_000, length), (200, pause), (1_000, length)]),
                wave([(1_000, length), (200, pause), (6_000, length)])
            ] {
                XCTAssertEqual(DictationPauses.segments(uninterrupted), [uninterrupted])
            }
        }
    }
}
