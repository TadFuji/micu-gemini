// SPDX-License-Identifier: MIT

import AppKit
import MicuCore

/// Plays a gentle, short chime on recording start without loading external sound files.
@MainActor
final class StartSoundPlayer {
    private lazy var normalWAV: Data = StartSoundSynthesizer.makeStartChimeWAV(for: .normal)
    private lazy var englishWAV: Data = StartSoundSynthesizer.makeStartChimeWAV(for: .english)
    private var activeSound: NSSound?

    func play(mode: DictationMode) {
        let wavData = mode == .english ? englishWAV : normalWAV
        guard let sound = NSSound(data: wavData) else { return }
        activeSound?.stop()
        sound.volume = 0.75
        activeSound = sound
        sound.play()
    }
}
