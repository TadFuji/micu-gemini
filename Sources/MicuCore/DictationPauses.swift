// SPDX-License-Identifier: MIT

import Foundation

/// Shortens long, nearly silent pauses in PCM recordings while preserving the
/// original recording when its layout cannot be processed safely.
public enum DictationPauses {
    public static func compact(_ data: Data) -> Data {
        processed(data, splitLongRecording: false)[0]
    }

    public static func segments(_ data: Data) -> [Data] {
        processed(data, splitLongRecording: true)
    }

    private static func processed(_ data: Data, splitLongRecording: Bool) -> [Data] {
        data.withUnsafeBytes { bytes in
            guard let audio = pcmRange(in: bytes), audio.count >= 30 * 16_000 * 2 else {
                return [data]
            }

            // Scan in 20 ms windows. Every sample must be within the quiet
            // threshold. A single louder sample makes the whole window active.
            let windowSize = 320 * 2
            let minimumPause = 9_600 * 2
            let padding = 2_560 * 2
            var hasActiveAudio = false
            var pauseStart: Int?
            var removals: [Range<Int>] = []
            for start in stride(from: audio.lowerBound, to: audio.upperBound, by: windowSize) {
                let end = min(start + windowSize, audio.upperBound)
                var quiet = true
                for sampleOffset in stride(from: start, to: end, by: 2) {
                    let sample = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: sampleOffset, as: Int16.self))
                    if sample < -32 || sample > 32 {
                        quiet = false
                        break
                    }
                }
                if quiet {
                    if hasActiveAudio && pauseStart == nil {
                        pauseStart = start
                    }
                } else {
                    if let pauseStart, start - pauseStart >= minimumPause {
                        removals.append((pauseStart + padding)..<(start - padding))
                    }
                    pauseStart = nil
                    hasActiveAudio = true
                }
            }
            if removals.isEmpty {
                guard splitLongRecording, let cut = quietBoundary(in: bytes, audio: audio) else { return [data] }
                // Background noise is not silence. Do not drop even one sample.
                return [audio.lowerBound..<cut, cut..<audio.upperBound].map {
                    rebuiltWave(bytes, audio: audio, retained: $0, removals: [])
                }
            }

            if splitLongRecording, audio.count >= 120 * 16_000 * 2 {
                let middle = audio.lowerBound + audio.count / 2
                // The removed range is symmetric around the original pause's
                // midpoint, and its length excludes both retained pads.
                let split = removals.indices.filter { index in
                    let removal = removals[index]
                    let center = removal.lowerBound + removal.count / 2 - audio.lowerBound
                    return removal.count + 2 * padding >= 12_800 * 2
                        && 3 * center >= audio.count && 3 * center <= 2 * audio.count
                }.min { first, second in
                    let a = removals[first]
                    let b = removals[second]
                    return abs(a.lowerBound + a.count / 2 - middle)
                        < abs(b.lowerBound + b.count / 2 - middle)
                }
                if let split {
                    return [
                        rebuiltWave(bytes, audio: audio,
                                    retained: audio.lowerBound..<removals[split].lowerBound,
                                    removals: removals[..<split]),
                        rebuiltWave(bytes, audio: audio,
                                    retained: removals[split].upperBound..<audio.upperBound,
                                    removals: removals[(split + 1)...]),
                    ]
                }
            }
            return [rebuiltWave(bytes, audio: audio, retained: audio, removals: removals[...])]
        }
    }

    // A quiet room can stay well above the absolute silence threshold. Only
    // consider low peaks in the middle third with sustained, much louder audio
    // on both sides. Never cut at a fixed time or inside a continuous voice.
    private static func quietBoundary(in bytes: UnsafeRawBufferPointer, audio: Range<Int>) -> Int? {
        guard audio.count >= 60 * 32_000 else { return nil }
        let window = 640
        let minimum = audio.count >= 120 * 32_000 ? 16 : 40 // 320 or 800 ms
        let middle = audio.lowerBound + audio.count / 2
        var loud = 0
        var quiet = 0
        var options = [(offset: Int, preceding: Int)]()
        for start in stride(from: audio.lowerBound, to: audio.upperBound, by: window) {
            var peak = 0
            for i in stride(from: start, to: min(start + window, audio.upperBound), by: 2) {
                let sample = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: Int16.self))
                peak = max(peak, abs(Int(sample)))
                if peak >= 4_608 { break }
            }
            if peak <= 384 {
                quiet += 1
                continue
            }
            if quiet >= minimum && loud >= 25 {
                let offset = start - quiet * (window / 2)
                if abs(offset - middle) <= audio.count / 6 {
                    options.append((offset, loud))
                }
            }
            quiet = 0
            if peak >= 4_608 { loud += 1 }
        }
        return options.filter { loud - $0.preceding >= 25 }
            .min { abs($0.offset - middle) < abs($1.offset - middle) }?.offset
    }

    private static func rebuiltWave(
        _ bytes: UnsafeRawBufferPointer,
        audio: Range<Int>,
        retained: Range<Int>,
        removals: ArraySlice<Range<Int>>
    ) -> Data {
        let retainedBytes = retained.count - removals.reduce(0) { $0 + $1.count }
        var result = Data()
        result.reserveCapacity(bytes.count - audio.count + retainedBytes)
        let base = bytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
        result.append(base, count: audio.lowerBound)
        var offset = retained.lowerBound
        for removal in removals {
            result.append(base.advanced(by: offset), count: removal.lowerBound - offset)
            offset = removal.upperBound
        }
        result.append(base.advanced(by: offset), count: retained.upperBound - offset)
        result.append(base.advanced(by: audio.upperBound), count: bytes.count - audio.upperBound)
        let riffSize = UInt32(result.count - 8).littleEndian
        let audioSize = UInt32(retainedBytes).littleEndian
        withUnsafeBytes(of: riffSize) { result.replaceSubrange(4..<8, with: $0) }
        let sizeOffset = audio.lowerBound - 4
        withUnsafeBytes(of: audioSize) { result.replaceSubrange(sizeOffset..<(sizeOffset + 4), with: $0) }
        return result
    }

    private static func pcmRange(in bytes: UnsafeRawBufferPointer) -> Range<Int>? {
        guard bytes.count >= 12,
              matches("RIFF", in: bytes, at: 0),
              Int(readUInt32(bytes, at: 4)) == bytes.count - 8,
              matches("WAVE", in: bytes, at: 8)
        else { return nil }

        var position = 12
        var foundFormat = false
        var audio: Range<Int>?
        while position < bytes.count {
            guard bytes.count - position >= 8 else { return nil }
            let size = Int(readUInt32(bytes, at: position + 4))
            let content = position + 8
            let paddedSize = size + size % 2
            guard paddedSize <= bytes.count - content else { return nil }

            if matches("fmt ", in: bytes, at: position) {
                guard !foundFormat, audio == nil,
                      size == 16 || (size == 18 && readUInt16(bytes, at: content + 16) == 0),
                      readUInt16(bytes, at: content) == 1, // integer PCM
                      readUInt16(bytes, at: content + 2) == 1,
                      readUInt32(bytes, at: content + 4) == 16_000,
                      readUInt32(bytes, at: content + 8) == 32_000,
                      readUInt16(bytes, at: content + 12) == 2,
                      readUInt16(bytes, at: content + 14) == 16
                else { return nil }
                foundFormat = true
            } else if matches("data", in: bytes, at: position) {
                guard foundFormat, audio == nil, size % 2 == 0 else { return nil }
                audio = content..<(content + size)
            } else if ["fact", "cue ", "smpl", "plst", "PEAK"].contains(where: {
                matches($0, in: bytes, at: position)
            }) {
                // These chunks can describe sample offsets or counts.
                return nil
            }
            position = content + paddedSize
        }
        return audio
    }

    private static func matches(_ id: String, in bytes: UnsafeRawBufferPointer, at offset: Int) -> Bool {
        bytes[offset..<(offset + 4)].elementsEqual(id.utf8)
    }

    private static func readUInt16(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
        UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
    }

    private static func readUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }
}
