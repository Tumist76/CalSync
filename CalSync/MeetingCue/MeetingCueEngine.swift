//
//  MeetingCueEngine.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import Foundation
import os

nonisolated protocol MeetingCueClock: Sendable {
    func sleep(for duration: Duration) async throws
}

nonisolated struct ContinuousMeetingCueClock: MeetingCueClock {
    private let clock = ContinuousClock()

    func sleep(for duration: Duration) async throws {
        try await clock.sleep(for: duration)
    }
}

actor MeetingCueEngine {
    nonisolated static let defaultLiveDisplayDuration =
        MeetingCueTiming.liveDisplayDuration
    nonisolated static let defaultLookAheadInterval: TimeInterval = 24 * 60 * 60
    nonisolated static let defaultRefreshInterval: Duration = .seconds(15 * 60)
    nonisolated private static let eventRefreshSearchRadius: TimeInterval =
        24 * 60 * 60
    nonisolated private static let playedEventRetentionInterval: TimeInterval =
        24 * 60 * 60
    nonisolated private static let playbackCompletionGraceDuration: Duration =
        .seconds(2)

    typealias DateProvider = @Sendable () -> Date
    typealias UpdateHandler = @MainActor @Sendable (MeetingCueState) async -> Void
    typealias ErrorHandler = @MainActor @Sendable (String?) async -> Void

    private let gateway: EventKitGateway
    private let audioPlayer: any MeetingCueAudioPlaying
    private let applicationLauncher: any MeetingCueApplicationLaunching
    private let clock: any MeetingCueClock
    private let dateProvider: DateProvider
    private let liveDisplayDuration: Duration
    private let lookAheadInterval: TimeInterval
    private let refreshInterval: Duration
    private let storeChangeDebounceDuration: Duration
    private let onUpdate: UpdateHandler?
    private let onError: ErrorHandler?
    private let logger = Logger(subsystem: "CalSync", category: "MeetingCue")

    private var configuration = MeetingCueConfiguration(
        isEnabled: true,
        childCalendarId: nil,
        audioSettings: nil,
        applicationSelection: nil
    )
    private var eventStoreObserver: (any EventStoreObservation)?
    private var scheduleTask: Task<Void, Never>?
    private var storeChangeDebounceTask: Task<Void, Never>?
    private var playedEvents: [MeetingCueEventKey: Date] = [:]
    private var currentState = MeetingCueState.idle
    private var isCueActive = false
    private var didRequestApplicationLaunchForActiveCue = false
    private var needsActiveCueValidation = false
    private var scheduleGeneration = UUID()

    init(
        gateway: EventKitGateway,
        audioPlayer: any MeetingCueAudioPlaying,
        applicationLauncher: any MeetingCueApplicationLaunching,
        clock: any MeetingCueClock = ContinuousMeetingCueClock(),
        dateProvider: @escaping DateProvider = { .now },
        liveDisplayDuration: Duration = MeetingCueEngine.defaultLiveDisplayDuration,
        lookAheadInterval: TimeInterval = MeetingCueEngine.defaultLookAheadInterval,
        refreshInterval: Duration = MeetingCueEngine.defaultRefreshInterval,
        storeChangeDebounceDuration: Duration = .seconds(1),
        onUpdate: UpdateHandler? = nil,
        onError: ErrorHandler? = nil
    ) {
        self.gateway = gateway
        self.audioPlayer = audioPlayer
        self.applicationLauncher = applicationLauncher
        self.clock = clock
        self.dateProvider = dateProvider
        self.liveDisplayDuration = liveDisplayDuration
        self.lookAheadInterval = lookAheadInterval
        self.refreshInterval = refreshInterval
        self.storeChangeDebounceDuration = storeChangeDebounceDuration
        self.onUpdate = onUpdate
        self.onError = onError
    }

    deinit {
        scheduleTask?.cancel()
        storeChangeDebounceTask?.cancel()
    }

    func configure(_ configuration: MeetingCueConfiguration) async {
        guard self.configuration != configuration || scheduleTask == nil else {
            return
        }
        let previousVolume = self.configuration.audioSettings?.volume
        let shouldResetPlayedEvents = (
            !self.configuration.isEnabled && configuration.isEnabled
        )
            || self.configuration.childCalendarId != configuration.childCalendarId
            || !configuration.hasSamePlaybackSegment(as: self.configuration)
        let shouldRestartSchedule = configuration.requiresScheduleRestart(
            comparedTo: self.configuration
        )
            || scheduleTask == nil
        self.configuration = configuration
        if shouldResetPlayedEvents {
            playedEvents.removeAll()
        }
        if
            previousVolume != configuration.audioSettings?.volume,
            let volume = configuration.audioSettings?.volume
        {
            await audioPlayer.setVolume(volume)
        }
        if configuration.canSchedule {
            await startObservingEventStoreChangesIfNeeded()
        } else {
            eventStoreObserver = nil
        }
        if shouldRestartSchedule {
            await restartSchedule(stopActiveCue: true)
        }
    }

    func forceReschedule() async {
        await restartSchedule(stopActiveCue: true)
    }

    func stop() async {
        scheduleGeneration = UUID()
        scheduleTask?.cancel()
        scheduleTask = nil
        storeChangeDebounceTask?.cancel()
        storeChangeDebounceTask = nil
        eventStoreObserver = nil
        isCueActive = false
        needsActiveCueValidation = false
        await audioPlayer.stop()
        await emit(.idle)
    }

    func skipActiveCueAndLaunchApplication() async {
        guard isCueActive else {
            return
        }

        let applicationSelection = configuration.applicationSelection
        let shouldLaunchApplication = applicationSelection != nil
            && !didRequestApplicationLaunchForActiveCue
        if shouldLaunchApplication {
            didRequestApplicationLaunchForActiveCue = true
        }
        let interruptionGeneration = UUID()
        scheduleGeneration = interruptionGeneration
        scheduleTask?.cancel()
        scheduleTask = nil
        storeChangeDebounceTask?.cancel()
        storeChangeDebounceTask = nil
        isCueActive = false
        needsActiveCueValidation = false

        await audioPlayer.fadeOutAndStop()
        guard scheduleGeneration == interruptionGeneration else {
            return
        }
        await emit(.idle)
        guard scheduleGeneration == interruptionGeneration else {
            return
        }

        if shouldLaunchApplication, let applicationSelection {
            do {
                try await applicationLauncher.launch(applicationSelection)
                guard scheduleGeneration == interruptionGeneration else {
                    return
                }
                await onError?(nil)
            } catch {
                guard scheduleGeneration == interruptionGeneration else {
                    return
                }
                let message =
                    "Не удалось открыть приложение: "
                    + error.localizedDescription
                logger.error(
                    "Meeting cue application launch failed: \(message, privacy: .public)"
                )
                await onError?(message)
            }
        }
        guard scheduleGeneration == interruptionGeneration else {
            return
        }
        await restartSchedule(stopActiveCue: false)
    }

    nonisolated static func nextEligibleEvent(
        in events: [EventInfo],
        now: Date,
        excluding playedEventKeys: Set<MeetingCueEventKey> = []
    ) -> EventInfo? {
        events
            .lazy
            .filter { event in
                event.startDate > now
                    && !event.isAllDay
                    && event.status != .canceled
                    && !playedEventKeys.contains(MeetingCueEventKey(event: event))
            }
            .min { lhs, rhs in
                if lhs.startDate != rhs.startDate {
                    return lhs.startDate < rhs.startDate
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
    }

    private func startObservingEventStoreChangesIfNeeded() async {
        guard eventStoreObserver == nil else {
            return
        }
        eventStoreObserver = await gateway.observeStoreChanges { [weak self] in
            guard let self else {
                return
            }
            Task {
                await self.handleEventStoreChanged()
            }
        }
    }

    private func handleEventStoreChanged() async {
        if isCueActive {
            needsActiveCueValidation = true
            return
        }
        storeChangeDebounceTask?.cancel()
        let delay = storeChangeDebounceDuration
        storeChangeDebounceTask = Task { [weak self, clock, delay] in
            do {
                if delay > .zero {
                    try await clock.sleep(for: delay)
                }
                await self?.flushStoreChangeReschedule()
            } catch {
                return
            }
        }
    }

    private func flushStoreChangeReschedule() async {
        storeChangeDebounceTask = nil
        guard !isCueActive else {
            needsActiveCueValidation = true
            return
        }
        await restartSchedule(stopActiveCue: false)
    }

    private func restartSchedule(stopActiveCue: Bool) async {
        let generation = UUID()
        scheduleGeneration = generation
        storeChangeDebounceTask?.cancel()
        storeChangeDebounceTask = nil
        scheduleTask?.cancel()
        scheduleTask = nil
        needsActiveCueValidation = false

        if stopActiveCue {
            isCueActive = false
            await audioPlayer.stop()
            guard generation == scheduleGeneration else {
                return
            }
            await emit(.idle)
            guard generation == scheduleGeneration else {
                return
            }
        }

        guard
            configuration.isEnabled,
            let childCalendarId = configuration.childCalendarId,
            let audioSettings = configuration.audioSettings
        else {
            return
        }

        scheduleTask = Task { [weak self] in
            await self?.runScheduleLoop(
                childCalendarId: childCalendarId,
                audioSettings: audioSettings,
                generation: generation
            )
        }
    }

    private func runScheduleLoop(
        childCalendarId: String,
        audioSettings: MeetingCueAudioSettings,
        generation: UUID
    ) async {
        do {
            while !Task.isCancelled {
                do {
                    prunePlayedEvents(now: dateProvider())
                    guard let event = try await fetchNextEvent(childCalendarId: childCalendarId) else {
                        await emit(.idle)
                        try await clock.sleep(for: refreshInterval)
                        continue
                    }

                    await emit(
                        .scheduled(
                            title: event.title,
                            startDate: event.startDate
                        )
                    )
                    let cueStart = event.startDate.addingTimeInterval(
                        -MeetingCueTiming.countdownDuration(
                            for: audioSettings.clipDuration
                        )
                    )
                    guard try await waitUntilCueStartOrRefresh(cueStart) else {
                        continue
                    }
                    try Task.checkCancellation()

                    guard
                        let refreshedEvent = try await refreshScheduledEvent(
                            event,
                            childCalendarId: childCalendarId
                        ),
                        refreshedEvent.startDate == event.startDate,
                        refreshedEvent.startDate > dateProvider()
                    else {
                        continue
                    }

                    await runCue(
                        for: refreshedEvent,
                        childCalendarId: childCalendarId,
                        audioSettings: audioSettings,
                        generation: generation
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    logger.error(
                        "Meeting cue scheduling failed: \(error.localizedDescription, privacy: .public)"
                    )
                    await audioPlayer.stop()
                    isCueActive = false
                    await emit(.idle)
                    try await clock.sleep(for: refreshInterval)
                }
            }
        } catch is CancellationError {
            guard generation == scheduleGeneration else {
                return
            }
            await audioPlayer.stop()
            isCueActive = false
            await emit(.idle)
        } catch {
            guard generation == scheduleGeneration else {
                return
            }
            logger.error(
                "Meeting cue recovery failed: \(error.localizedDescription, privacy: .public)"
            )
            await audioPlayer.stop()
            isCueActive = false
            await emit(.idle)
        }
    }

    private func fetchNextEvent(
        childCalendarId: String
    ) async throws -> EventInfo? {
        let now = dateProvider()
        let events = try await gateway.fetchEvents(
            calendarId: childCalendarId,
            from: now,
            to: now.addingTimeInterval(lookAheadInterval)
        )
        return Self.nextEligibleEvent(
            in: events,
            now: now,
            excluding: Set(playedEvents.keys)
        )
    }

    private func refreshScheduledEvent(
        _ event: EventInfo,
        childCalendarId: String
    ) async throws -> EventInfo? {
        let key = MeetingCueEventKey(event: event)
        let events = try await gateway.fetchEvents(
            calendarId: childCalendarId,
            from: event.startDate.addingTimeInterval(-Self.eventRefreshSearchRadius),
            to: event.startDate.addingTimeInterval(Self.eventRefreshSearchRadius)
        )
        return events.first { MeetingCueEventKey(event: $0) == key }
    }

    private func runCue(
        for initialEvent: EventInfo,
        childCalendarId: String,
        audioSettings: MeetingCueAudioSettings,
        generation: UUID
    ) async {
        var event = initialEvent
        let eventKey = MeetingCueEventKey(event: event)
        isCueActive = true
        didRequestApplicationLaunchForActiveCue = false
        playedEvents[eventKey] = dateProvider()
        defer {
            if generation == scheduleGeneration {
                isCueActive = false
            }
        }

        let now = dateProvider()
        let initialSecondsRemaining = max(
            1,
            Int(ceil(event.startDate.timeIntervalSince(now)))
        )
        await emit(
            .countingDown(
                title: event.title,
                secondsRemaining: initialSecondsRemaining
            )
        )
        guard generation == scheduleGeneration, !Task.isCancelled else {
            return
        }
        guard
            let currentAudioSettings = configuration.audioSettings,
            currentAudioSettings.hasSamePlaybackSegment(as: audioSettings)
        else {
            return
        }
        let audioSettings = currentAudioSettings
        let elapsedCueTime = max(
            0,
            now.timeIntervalSince(
                event.startDate.addingTimeInterval(
                    -MeetingCueTiming.countdownDuration(
                        for: audioSettings.clipDuration
                    )
                )
            )
        )
        let mediaStart = min(
            audioSettings.clipEnd,
            audioSettings.clipStart + elapsedCueTime
        )
        var playbackID: UUID?
        var playbackExpectedEndDate: Date?
        if mediaStart < audioSettings.clipEnd {
            do {
                let startedPlaybackID = try await audioPlayer.playSegment(
                    source: audioSettings.source,
                    from: mediaStart,
                    to: audioSettings.clipEnd,
                    volume: audioSettings.volume
                )
                guard generation == scheduleGeneration, !Task.isCancelled else {
                    await audioPlayer.stop(playbackID: startedPlaybackID)
                    return
                }
                playbackID = startedPlaybackID
                playbackExpectedEndDate = dateProvider().addingTimeInterval(
                    audioSettings.clipEnd - mediaStart
                )
                await onError?(nil)
                guard generation == scheduleGeneration, !Task.isCancelled else {
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                guard generation == scheduleGeneration, !Task.isCancelled else {
                    return
                }
                let message = "Не удалось воспроизвести сигнал: \(error.localizedDescription)"
                logger.error("Meeting cue audio failed: \(message, privacy: .public)")
                await onError?(message)
                return
            }
        }

        do {
            try Task.checkCancellation()
            while dateProvider() < event.startDate {
                if needsActiveCueValidation {
                    needsActiveCueValidation = false
                    guard
                        let refreshedEvent = try await refreshScheduledEvent(
                            event,
                            childCalendarId: childCalendarId
                        ),
                        Self.isSameActiveCueEvent(
                            refreshedEvent,
                            as: event
                        )
                    else {
                        playedEvents[eventKey] = nil
                        await audioPlayer.stop()
                        await emit(.idle)
                        return
                    }
                    event = refreshedEvent
                }

                let secondsRemaining = max(
                    1,
                    Int(ceil(event.startDate.timeIntervalSince(dateProvider())))
                )
                await emit(
                    .countingDown(
                        title: event.title,
                        secondsRemaining: secondsRemaining
                    )
                )
                let sleepInterval = min(
                    1,
                    max(0, event.startDate.timeIntervalSince(dateProvider()))
                )
                if sleepInterval > 0 {
                    try await clock.sleep(for: .seconds(sleepInterval))
                }
            }

            await emit(.live(title: event.title))
            let audioTailDuration = min(
                liveDisplayDuration,
                .seconds(
                    MeetingCueTiming.audioTailDuration(
                        for: audioSettings.clipDuration
                    )
                )
            )
            if let playbackID {
                do {
                    try await waitForPlaybackCompletion(
                        playbackID: playbackID,
                        expectedDuration: playbackExpectedEndDate.map {
                            .seconds(
                                max(
                                    0,
                                    $0.timeIntervalSince(dateProvider())
                                )
                            )
                        } ?? audioTailDuration
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard generation == scheduleGeneration, !Task.isCancelled else {
                        return
                    }
                    let message =
                        "Воспроизведение сигнала завершилось с ошибкой: "
                        + error.localizedDescription
                    logger.error(
                        "Meeting cue audio completion failed: \(message, privacy: .public)"
                    )
                    await audioPlayer.stop(playbackID: playbackID)
                    guard generation == scheduleGeneration, !Task.isCancelled else {
                        return
                    }
                    await onError?(message)
                    guard generation == scheduleGeneration, !Task.isCancelled else {
                        return
                    }
                    await emit(.idle)
                    return
                }
            } else if audioTailDuration > .zero {
                try await clock.sleep(for: audioTailDuration)
            }
            try Task.checkCancellation()
            guard generation == scheduleGeneration else {
                throw CancellationError()
            }
            if
                let applicationSelection = configuration.applicationSelection,
                !didRequestApplicationLaunchForActiveCue
            {
                didRequestApplicationLaunchForActiveCue = true
                guard
                    let refreshedEvent = try await refreshScheduledEvent(
                        event,
                        childCalendarId: childCalendarId
                    ),
                    Self.isSameActiveCueEvent(
                        refreshedEvent,
                        as: event
                    )
                else {
                    playedEvents[eventKey] = nil
                    await emit(.idle)
                    return
                }
                do {
                    try await applicationLauncher.launch(applicationSelection)
                    guard generation == scheduleGeneration, !Task.isCancelled else {
                        return
                    }
                    await onError?(nil)
                } catch {
                    guard generation == scheduleGeneration, !Task.isCancelled else {
                        return
                    }
                    let message =
                        "Не удалось открыть приложение: "
                        + error.localizedDescription
                    logger.error(
                        "Meeting cue application launch failed: \(message, privacy: .public)"
                    )
                    await onError?(message)
                }
            }
            guard generation == scheduleGeneration, !Task.isCancelled else {
                return
            }
            let remainingLiveDisplayDuration =
                liveDisplayDuration - audioTailDuration
            if remainingLiveDisplayDuration > .zero {
                try await clock.sleep(for: remainingLiveDisplayDuration)
            }
            await emit(.idle)
        } catch is CancellationError {
            guard generation == scheduleGeneration else {
                return
            }
            await audioPlayer.stop()
            await emit(.idle)
        } catch {
            guard generation == scheduleGeneration else {
                return
            }
            logger.error("Meeting cue failed: \(error.localizedDescription, privacy: .public)")
            await audioPlayer.stop()
            await emit(.idle)
        }
    }

    private func prunePlayedEvents(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.playedEventRetentionInterval)
        let expiredKeys = playedEvents.compactMap { key, playedAt in
            playedAt < cutoff ? key : nil
        }
        for key in expiredKeys {
            playedEvents[key] = nil
        }
    }

    private static func isSameActiveCueEvent(
        _ candidate: EventInfo,
        as original: EventInfo
    ) -> Bool {
        MeetingCueEventKey(event: candidate) == MeetingCueEventKey(event: original)
            && candidate.startDate == original.startDate
            && !candidate.isAllDay
            && candidate.status != .canceled
    }

    private func waitForPlaybackCompletion(
        playbackID: UUID,
        expectedDuration: Duration
    ) async throws {
        let timeout = expectedDuration + Self.playbackCompletionGraceDuration
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [audioPlayer] in
                try await audioPlayer.waitForCompletion(
                    playbackID: playbackID
                )
            }
            group.addTask { [clock] in
                try await clock.sleep(for: timeout)
                throw MeetingCueAudioError.playbackCompletionUnavailable
            }
            defer {
                group.cancelAll()
            }
            guard let result = try await group.next() else {
                throw MeetingCueAudioError.playbackCompletionUnavailable
            }
            return result
        }
    }

    private func waitUntilCueStartOrRefresh(_ cueStart: Date) async throws -> Bool {
        let timeUntilCue = cueStart.timeIntervalSince(dateProvider())
        guard timeUntilCue > 0 else {
            return true
        }

        try await clock.sleep(
            for: min(refreshInterval, .seconds(timeUntilCue))
        )
        return dateProvider() >= cueStart
    }

    private func emit(_ state: MeetingCueState) async {
        guard currentState != state else {
            return
        }
        currentState = state
        if let onUpdate {
            await onUpdate(state)
        }
    }
}
