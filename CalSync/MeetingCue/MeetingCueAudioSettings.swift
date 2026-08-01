//
//  MeetingCueAudioSettings.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import Foundation

nonisolated struct MeetingCueAudioSettings: Equatable, Sendable {
    static let minimumClipDuration: TimeInterval = 1
    static let maximumClipDuration: TimeInterval = 60
    static let clipDurationTolerance: TimeInterval = 0.000_001
    static let clipSelectionStep: TimeInterval = 0.1
    static let initialClipDuration: TimeInterval = 23
    static let defaultVolume: Float = 1

    let source: MeetingCueAudioSource
    let displayName: String
    let assetDuration: TimeInterval
    let clipStart: TimeInterval
    let clipEnd: TimeInterval
    let volume: Float

    var clipDuration: TimeInterval {
        clipEnd - clipStart
    }

    var clipStartRange: ClosedRange<TimeInterval> {
        let minimum = max(0, clipEnd - Self.maximumClipDuration)
        let maximum = max(
            minimum,
            clipEnd - min(Self.minimumClipDuration, assetDuration)
        )
        return minimum...maximum
    }

    var clipEndRange: ClosedRange<TimeInterval> {
        let minimum = min(
            assetDuration,
            clipStart + min(Self.minimumClipDuration, assetDuration)
        )
        let maximum = max(
            minimum,
            min(assetDuration, clipStart + Self.maximumClipDuration)
        )
        return minimum...maximum
    }

    init(
        source: MeetingCueAudioSource,
        displayName: String,
        assetDuration: TimeInterval,
        clipStart: TimeInterval,
        clipEnd: TimeInterval,
        volume: Float = defaultVolume
    ) {
        let duration = Self.finiteNonnegative(assetDuration)
        let minimumDuration = min(Self.minimumClipDuration, duration)
        let latestStart = max(0, duration - minimumDuration)
        let start = min(
            Self.quantized(Self.finiteNonnegative(clipStart)),
            latestStart
        )
        let earliestEnd = start + minimumDuration
        let latestEnd = min(
            duration,
            start + min(Self.maximumClipDuration, duration)
        )
        let requestedEnd = Self.quantized(Self.finiteNonnegative(clipEnd))

        self.source = source
        self.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.assetDuration = duration
        self.clipStart = start
        self.clipEnd = min(max(requestedEnd, earliestEnd), latestEnd)
        self.volume = min(max(volume.isFinite ? volume : 0, 0), 1)
    }

    static func custom(
        bookmarkData: Data,
        displayName: String,
        assetDuration: TimeInterval,
        volume: Float
    ) -> MeetingCueAudioSettings {
        MeetingCueAudioSettings(
            source: .securityScopedBookmark(bookmarkData),
            displayName: displayName,
            assetDuration: assetDuration,
            clipStart: 0,
            clipEnd: min(initialClipDuration, assetDuration),
            volume: volume
        )
    }

    func settingClipStart(_ value: TimeInterval) -> MeetingCueAudioSettings {
        replacing(
            clipStart: min(
                max(Self.finiteNonnegative(value), clipStartRange.lowerBound),
                clipStartRange.upperBound
            ),
            clipEnd: clipEnd
        )
    }

    func settingClipEnd(_ value: TimeInterval) -> MeetingCueAudioSettings {
        replacing(
            clipStart: clipStart,
            clipEnd: min(
                max(Self.finiteNonnegative(value), clipEndRange.lowerBound),
                clipEndRange.upperBound
            )
        )
    }

    func settingClipRange(
        start: TimeInterval,
        end: TimeInterval
    ) -> MeetingCueAudioSettings {
        replacing(
            clipStart: start,
            clipEnd: end
        )
    }

    func settingVolume(_ value: Float) -> MeetingCueAudioSettings {
        replacing(volume: value)
    }

    func hasSamePlaybackSegment(as other: MeetingCueAudioSettings) -> Bool {
        source == other.source
            && clipStart == other.clipStart
            && clipEnd == other.clipEnd
    }

    private func replacing(
        clipStart: TimeInterval? = nil,
        clipEnd: TimeInterval? = nil,
        volume: Float? = nil
    ) -> MeetingCueAudioSettings {
        MeetingCueAudioSettings(
            source: source,
            displayName: displayName,
            assetDuration: assetDuration,
            clipStart: clipStart ?? self.clipStart,
            clipEnd: clipEnd ?? self.clipEnd,
            volume: volume ?? self.volume
        )
    }

    private static func finiteNonnegative(_ value: TimeInterval) -> TimeInterval {
        value.isFinite ? max(0, value) : 0
    }

    private static func quantized(_ value: TimeInterval) -> TimeInterval {
        (value / clipSelectionStep).rounded() * clipSelectionStep
    }
}
