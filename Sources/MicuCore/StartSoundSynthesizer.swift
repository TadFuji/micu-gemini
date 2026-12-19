// SPDX-License-Identifier: MIT

import Foundation

/// Synthesizes soft, short in-memory WAV chimes played when voice recording begins.
public enum StartSoundSynthesizer {
    public static let sampleRate: Int = 44_100
    public static let durationSeconds: Double = 0.117

    private struct Note {
        let frequency: Double
        let startTime: Double
        let duration: Double
        let decayTau: Double
        let amplitude: Double
    }

    /// Returns a 44.1 kHz 16-bit mono PCM WAV clip (~0.117 s) tailored to the active dictation mode.
    public static func makeStartChimeWAV(for mode: DictationMode) -> Data {
        let notes: [Note]
        switch mode {
        case .normal:
            // Soft warm two-note waterdrop / marimba pop (G5 -> C6)
            notes = [
                Note(frequency: 784.0, startTime: 0.0, duration: 0.055, decayTau: 0.022, amplitude: 0.14),
                Note(frequency: 1046.5, startTime: 0.032, duration: 0.085, decayTau: 0.030, amplitude: 0.18)
            ]
        case .english:
            // Slightly brighter ascending chime for English Mode (A5 -> E6)
            notes = [
                Note(frequency: 880.0, startTime: 0.0, duration: 0.055, decayTau: 0.022, amplitude: 0.14),
                Note(frequency: 1318.5, startTime: 0.032, duration: 0.085, decayTau: 0.030, amplitude: 0.17)
            ]
        }

        let totalSamples = Int((Double(sampleRate) * durationSeconds).rounded())
        var pcm = [Int16](repeating: 0, count: totalSamples)
        let attackSeconds = 0.004
        let releaseSeconds = 0.006

        for i in 0..<totalSamples {
            let t = Double(i) / Double(sampleRate)
            var mixed = 0.0

            for note in notes {
                let localT = t - note.startTime
                guard localT >= 0.0 && localT <= note.duration else { continue }

                let attackGain: Double
                if localT < attackSeconds {
                    attackGain = 0.5 * (1.0 - cos(.pi * localT / attackSeconds))
                } else {
                    attackGain = 1.0
                }

                let decayGain = exp(-localT / note.decayTau)
                let tailRemaining = note.duration - localT
                let releaseGain: Double
                if tailRemaining < releaseSeconds {
                    releaseGain = 0.5 * (1.0 - cos(.pi * max(0.0, tailRemaining) / releaseSeconds))
                } else {
                    releaseGain = 1.0
                }

                let fundamental = sin(2.0 * .pi * note.frequency * localT)
                let harmonic2 = 0.14 * sin(2.0 * .pi * (note.frequency * 2.0) * localT)
                mixed += note.amplitude * attackGain * decayGain * releaseGain * (fundamental + harmonic2)
            }

            let clamped = max(-0.95, min(0.95, mixed))
            pcm[i] = Int16((clamped * Double(Int16.max)).rounded())
        }

        return encodeWAV(samples: pcm, sampleRate: UInt32(sampleRate))
    }

    private static func encodeWAV(samples: [Int16], sampleRate: UInt32) -> Data {
        let dataByteCount = UInt32(samples.count * MemoryLayout<Int16>.size)
        let riffChunkSize = UInt32(36) + dataByteCount
        let byteRate = sampleRate * UInt32(2)

        var data = Data(capacity: 44 + Int(dataByteCount))
        data.append(contentsOf: "RIFF".utf8)
        appendLittleEndian(riffChunkSize, to: &data)
        data.append(contentsOf: "WAVE".utf8)

        // fmt subchunk (PCM, mono, 16-bit)
        data.append(contentsOf: "fmt ".utf8)
        appendLittleEndian(UInt32(16), to: &data)
        appendLittleEndian(UInt16(1), to: &data)
        appendLittleEndian(UInt16(1), to: &data)
        appendLittleEndian(sampleRate, to: &data)
        appendLittleEndian(byteRate, to: &data)
        appendLittleEndian(UInt16(2), to: &data)
        appendLittleEndian(UInt16(16), to: &data)

        // data subchunk
        data.append(contentsOf: "data".utf8)
        appendLittleEndian(dataByteCount, to: &data)
        for sample in samples {
            appendLittleEndian(sample, to: &data)
        }

        return data
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes in
            data.append(contentsOf: bytes)
        }
    }
}
