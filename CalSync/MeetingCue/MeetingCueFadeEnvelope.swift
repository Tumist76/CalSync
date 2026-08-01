//
//  MeetingCueFadeEnvelope.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import CoreMedia
import Foundation

nonisolated struct MeetingCueFadeEnvelope: Equatable, Sendable {
    static let defaultDuration: TimeInterval = 0.8
    static let decoderLookBehindDuration: TimeInterval = 0.25
    static let outputUnmuteDelay: Duration = .milliseconds(100)
    static let curveSegmentCount = 12
    static let interactiveFadeStepCount = 40
    static let timeScale: CMTimeScale = 600

    let fadeInDuration: TimeInterval
    let fadeOutDuration: TimeInterval

    init(segmentDuration: TimeInterval) {
        let duration = min(
            Self.defaultDuration,
            max(0, segmentDuration) / 2
        )
        fadeInDuration = duration
        fadeOutDuration = duration
    }

    static func gain(at progress: Double) -> Float {
        let normalizedProgress = min(max(progress, 0), 1)
        return Float(
            normalizedProgress
                * normalizedProgress
                * (3 - 2 * normalizedProgress)
        )
    }

    static func fadeOutVolume(
        from initialVolume: Float,
        progress: Double
    ) -> Float {
        max(0, initialVolume) * (1 - gain(at: progress))
    }

    static func rampTimeRanges(
        startTime: TimeInterval,
        duration: TimeInterval
    ) -> [CMTimeRange] {
        let start = CMTime(
            seconds: startTime,
            preferredTimescale: timeScale
        )
        let resolvedDuration = CMTime(
            seconds: max(0, duration),
            preferredTimescale: timeScale
        )
        return rampTimeRanges(
            start: start,
            duration: resolvedDuration
        )
    }

    private static func rampTimeRanges(
        start: CMTime,
        duration: CMTime
    ) -> [CMTimeRange] {
        guard CMTimeCompare(duration, .zero) > 0 else {
            return []
        }

        let boundaries = (0...curveSegmentCount).map { index in
            CMTimeAdd(
                start,
                CMTimeMultiplyByRatio(
                    duration,
                    multiplier: Int32(index),
                    divisor: Int32(curveSegmentCount)
                )
            )
        }
        return zip(boundaries, boundaries.dropFirst()).compactMap { start, end in
            guard CMTimeCompare(start, end) < 0 else {
                return nil
            }
            return CMTimeRange(start: start, end: end)
        }
    }

    static func playbackRampTimeRanges(
        startTime: TimeInterval,
        endTime: TimeInterval
    ) -> (fadeIn: [CMTimeRange], fadeOut: [CMTimeRange]) {
        let segmentDuration = max(0, endTime - startTime)
        guard segmentDuration > 0 else {
            return ([], [])
        }
        let envelope = MeetingCueFadeEnvelope(
            segmentDuration: segmentDuration
        )
        let fadeIn = rampTimeRanges(
            startTime: startTime,
            duration: envelope.fadeInDuration
        )
        let selectedEnd = CMTime(
            seconds: endTime,
            preferredTimescale: timeScale
        )
        let requestedFadeOutStart = CMTime(
            seconds: endTime - envelope.fadeOutDuration,
            preferredTimescale: timeScale
        )
        let fadeInEnd = fadeIn.last?.end ?? CMTime(
            seconds: startTime,
            preferredTimescale: timeScale
        )
        let fadeOutStart = CMTimeCompare(
            requestedFadeOutStart,
            fadeInEnd
        ) >= 0 ? requestedFadeOutStart : fadeInEnd
        let availableFadeOutDuration = CMTimeSubtract(
            selectedEnd,
            fadeOutStart
        )
        let requestedFadeOutDuration = CMTime(
            seconds: envelope.fadeOutDuration,
            preferredTimescale: timeScale
        )
        let fadeOutDuration = CMTimeCompare(
            requestedFadeOutDuration,
            availableFadeOutDuration
        ) <= 0 ? requestedFadeOutDuration : availableFadeOutDuration
        let fadeOut = rampTimeRanges(
            start: fadeOutStart,
            duration: fadeOutDuration
        )
        return (fadeIn, fadeOut)
    }
}
