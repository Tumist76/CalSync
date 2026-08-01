//
//  MeetingCueTiming.swift
//  CalSync
//
//  Created by Codex on 25.07.2026.
//

import Foundation

nonisolated enum MeetingCueTiming {
    static let liveDisplayDuration: Duration = .seconds(5)
    static let preferredAudioTailDuration: TimeInterval = 2
    static let minimumCountdownDuration: TimeInterval = 1
    static let attentionCountdownThreshold = 10
    static let rapidBlinkCountdownThreshold = 3
    static let tickPulseDuration: TimeInterval = 0.2
    static let blinkInterval: TimeInterval = 0.5

    static func audioTailDuration(for clipDuration: TimeInterval) -> TimeInterval {
        min(
            preferredAudioTailDuration,
            max(0, clipDuration - minimumCountdownDuration)
        )
    }

    static func countdownDuration(for clipDuration: TimeInterval) -> TimeInterval {
        max(0, clipDuration - audioTailDuration(for: clipDuration))
    }
}
