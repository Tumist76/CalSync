//
//  MeetingCueAudioPlayer.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

@preconcurrency import AVFoundation
import Foundation

@MainActor
protocol MeetingCueAudioPlaying: AnyObject, Sendable {
    func playSegment(
        source: MeetingCueAudioSource,
        from startTime: TimeInterval,
        to endTime: TimeInterval,
        volume: Float
    ) async throws -> UUID
    func waitForCompletion(playbackID: UUID) async throws
    func setVolume(_ volume: Float)
    func fadeOutAndStop()
    func fadeOutAndStop(playbackID: UUID)
    func stop()
    func stop(playbackID: UUID)
}

nonisolated enum MeetingCueAudioError: LocalizedError, Sendable {
    case bookmarkStale
    case bookmarkAccessDenied
    case invalidSegment
    case missingAudioTrack
    case waveformReadFailed
    case seekFailed
    case playbackPreparationFailed
    case playbackCompletionUnavailable
    case playbackFailed(String)

    var errorDescription: String? {
        switch self {
        case .bookmarkStale:
            return "Доступ к выбранному аудио устарел. Выберите файл заново."
        case .bookmarkAccessDenied:
            return "CalSync не удалось открыть выбранное аудио."
        case .invalidSegment:
            return "Указан некорректный диапазон аудио."
        case .missingAudioTrack:
            return "В выбранном файле нет поддерживаемой аудиодорожки."
        case .waveformReadFailed:
            return "Не удалось построить форму выбранной аудиодорожки."
        case .seekFailed:
            return "Не удалось перейти к началу аудиофрагмента."
        case .playbackPreparationFailed:
            return "Не удалось подготовить аудио к воспроизведению."
        case .playbackCompletionUnavailable:
            return "Не удалось подтвердить завершение аудиофрагмента."
        case .playbackFailed(let message):
            return message
        }
    }
}

@MainActor
final class MeetingCueAudioPlayer: MeetingCueAudioPlaying {
    private struct CompletionWaiter {
        let playbackID: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private var player: AVPlayer?
    private var boundaryObserver: UncheckedSendableBox<Any>?
    private var playbackEndObserver: NSObjectProtocol?
    private var playbackFailureObserver: NSObjectProtocol?
    private var audioResource: MeetingCueAudioResource?
    private var currentPlaybackID: UUID?
    private var terminalResult: (playbackID: UUID, result: Result<Void, Error>)?
    private var completionWaiter: CompletionWaiter?
    private var outputUnmuteTask: Task<Void, Never>?
    private var fadeOutTask: Task<Void, Never>?
    private var targetVolume: Float = MeetingCueAudioSettings.defaultVolume

    deinit {
        fadeOutTask?.cancel()
        outputUnmuteTask?.cancel()
        player?.cancelPendingPrerolls()
        player?.pause()
        if let player, let boundaryObserver {
            player.removeTimeObserver(boundaryObserver.value)
        }
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
        }
        if let playbackFailureObserver {
            NotificationCenter.default.removeObserver(playbackFailureObserver)
        }
        audioResource?.stopAccessing()
    }

    func playSegment(
        source: MeetingCueAudioSource,
        from startTime: TimeInterval,
        to endTime: TimeInterval,
        volume: Float
    ) async throws -> UUID {
        guard
            startTime >= 0,
            endTime > startTime,
            endTime - startTime
                <= MeetingCueAudioSettings.maximumClipDuration
                    + MeetingCueAudioSettings.clipDurationTolerance
        else {
            throw MeetingCueAudioError.invalidSegment
        }

        if let fadeOutTask {
            await fadeOutTask.value
            try Task.checkCancellation()
        }
        stop()
        terminalResult = nil
        targetVolume = Self.clampVolume(volume)
        let playbackID = UUID()
        currentPlaybackID = playbackID
        do {
            let resource = try MeetingCueAudioResource(source: source)
            audioResource = resource
            let asset = AVURLAsset(url: resource.url)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard let audioTrack = tracks.first else {
                throw MeetingCueAudioError.missingAudioTrack
            }
            try Task.checkCancellation()
            guard currentPlaybackID == playbackID else {
                throw CancellationError()
            }

            let item = AVPlayerItem(asset: asset)
            item.audioMix = makeAudioMix(
                track: audioTrack,
                startTime: startTime,
                endTime: endTime
            )
            let player = AVPlayer(playerItem: item)
            player.volume = 0
            self.player = player

            let playbackStartTime = max(
                0,
                startTime - MeetingCueFadeEnvelope.decoderLookBehindDuration
            )
            let decoderLookBehindStart = CMTime(
                seconds: playbackStartTime,
                preferredTimescale: MeetingCueFadeEnvelope.timeScale
            )
            let didSeekToLookBehind = await seek(
                player,
                to: decoderLookBehindStart
            )
            try ensureCurrentPlayback(playbackID)
            guard didSeekToLookBehind else {
                throw MeetingCueAudioError.seekFailed
            }
            try await waitUntilReady(
                player,
                item: item,
                playbackID: playbackID
            )
            let didPrerollLookBehind = await player.preroll(atRate: 1)
            try ensureCurrentPlayback(playbackID)
            guard didPrerollLookBehind else {
                throw MeetingCueAudioError.playbackPreparationFailed
            }
            let selectedStart = CMTime(
                seconds: startTime,
                preferredTimescale: MeetingCueFadeEnvelope.timeScale
            )
            let didSeekToSelection = await seek(player, to: selectedStart)
            try ensureCurrentPlayback(playbackID)
            guard didSeekToSelection else {
                throw MeetingCueAudioError.seekFailed
            }
            let didPrerollSelection = await player.preroll(atRate: 1)
            try ensureCurrentPlayback(playbackID)
            guard didPrerollSelection else {
                throw MeetingCueAudioError.playbackPreparationFailed
            }

            let end = CMTime(
                seconds: endTime,
                preferredTimescale: MeetingCueFadeEnvelope.timeScale
            )
            boundaryObserver = UncheckedSendableBox(
                player.addBoundaryTimeObserver(
                    forTimes: [NSValue(time: end)],
                    queue: .main
                ) { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.completePlayback(
                            playbackID: playbackID,
                            result: .success(())
                        )
                    }
                }
            )
            playbackEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.completePlayback(
                        playbackID: playbackID,
                        result: .success(())
                    )
                }
            }
            playbackFailureObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] notification in
                let message = (
                    notification.userInfo?[
                        AVPlayerItemFailedToPlayToEndTimeErrorKey
                    ] as? Error
                )?.localizedDescription
                    ?? (notification.object as? AVPlayerItem)?
                        .error?.localizedDescription
                    ?? MeetingCueAudioError.playbackCompletionUnavailable
                        .localizedDescription
                let error = MeetingCueAudioError.playbackFailed(message)
                Task { @MainActor [weak self] in
                    self?.completePlayback(
                        playbackID: playbackID,
                        result: .failure(error)
                    )
                }
            }
            player.play()
            scheduleOutputUnmute(
                for: player,
                playbackID: playbackID
            )
            return playbackID
        } catch {
            stop(playbackID: playbackID)
            throw error
        }
    }

    func waitForCompletion(playbackID: UUID) async throws {
        try Task.checkCancellation()
        if let terminalResult, terminalResult.playbackID == playbackID {
            return try terminalResult.result.get()
        }
        guard currentPlaybackID == playbackID else {
            throw CancellationError()
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let terminalResult, terminalResult.playbackID == playbackID {
                    continuation.resume(with: terminalResult.result)
                } else if
                    currentPlaybackID == playbackID,
                    completionWaiter == nil
                {
                    completionWaiter = CompletionWaiter(
                        playbackID: playbackID,
                        continuation: continuation
                    )
                } else {
                    continuation.resume(
                        throwing: MeetingCueAudioError.playbackCompletionUnavailable
                    )
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelCompletionWaiter(playbackID: playbackID)
            }
        }
    }

    func setVolume(_ volume: Float) {
        targetVolume = Self.clampVolume(volume)
        if outputUnmuteTask == nil, fadeOutTask == nil {
            player?.volume = targetVolume
        }
    }

    func fadeOutAndStop() {
        guard let currentPlaybackID else {
            return
        }
        fadeOutAndStop(playbackID: currentPlaybackID)
    }

    func fadeOutAndStop(playbackID: UUID) {
        guard playbackID == currentPlaybackID else {
            return
        }
        guard fadeOutTask == nil else {
            return
        }
        guard let player, player.volume > 0 else {
            stop(playbackID: playbackID)
            return
        }

        cancelPlaybackCompletion(playbackID: playbackID)
        outputUnmuteTask?.cancel()
        outputUnmuteTask = nil
        removePlaybackObservers(from: player)
        fadeOutTask?.cancel()

        let initialVolume = player.volume
        fadeOutTask = Task { [weak self, weak player] in
            guard let self, let player else {
                return
            }
            let stepCount = MeetingCueFadeEnvelope.interactiveFadeStepCount
            let stepDuration = MeetingCueFadeEnvelope.defaultDuration
                / Double(stepCount)
            for step in 1...stepCount {
                do {
                    try await Task.sleep(for: .seconds(stepDuration))
                } catch {
                    return
                }
                guard
                    currentPlaybackID == playbackID,
                    self.player === player
                else {
                    return
                }
                player.volume = MeetingCueFadeEnvelope.fadeOutVolume(
                    from: initialVolume,
                    progress: Double(step) / Double(stepCount)
                )
            }

            guard
                currentPlaybackID == playbackID,
                self.player === player
            else {
                return
            }
            fadeOutTask = nil
            tearDownPlayback()
        }
    }

    func stop() {
        if let currentPlaybackID {
            cancelPlaybackCompletion(playbackID: currentPlaybackID)
        }
        tearDownPlayback()
    }

    func stop(playbackID: UUID) {
        guard playbackID == currentPlaybackID else {
            return
        }
        stop()
    }

    private func completePlayback(
        playbackID: UUID,
        result: Result<Void, Error>
    ) {
        guard Self.shouldAcceptCompletion(
            playbackID: playbackID,
            currentPlaybackID: currentPlaybackID,
            terminalPlaybackID: terminalResult?.playbackID
        ) else {
            return
        }
        terminalResult = (playbackID: playbackID, result: result)
        resumeCompletionWaiter(playbackID: playbackID, result: result)
        tearDownPlayback()
    }

    nonisolated static func shouldAcceptCompletion(
        playbackID: UUID,
        currentPlaybackID: UUID?,
        terminalPlaybackID: UUID?
    ) -> Bool {
        playbackID == currentPlaybackID
            && terminalPlaybackID != playbackID
    }

    private func resumeCompletionWaiter(
        playbackID: UUID,
        result: Result<Void, Error>
    ) {
        guard completionWaiter?.playbackID == playbackID else {
            return
        }
        let continuation = completionWaiter?.continuation
        completionWaiter = nil
        continuation?.resume(with: result)
    }

    private func cancelPlaybackCompletion(playbackID: UUID) {
        let result: Result<Void, Error> = .failure(CancellationError())
        terminalResult = (playbackID: playbackID, result: result)
        resumeCompletionWaiter(playbackID: playbackID, result: result)
    }

    private func cancelCompletionWaiter(playbackID: UUID) {
        guard completionWaiter?.playbackID == playbackID else {
            return
        }
        let continuation = completionWaiter?.continuation
        completionWaiter = nil
        continuation?.resume(throwing: CancellationError())
    }

    private func tearDownPlayback() {
        fadeOutTask?.cancel()
        fadeOutTask = nil
        outputUnmuteTask?.cancel()
        outputUnmuteTask = nil
        player?.cancelPendingPrerolls()
        player?.pause()
        if let player {
            removePlaybackObservers(from: player)
        }
        player = nil
        audioResource?.stopAccessing()
        audioResource = nil
        currentPlaybackID = nil
    }

    private func removePlaybackObservers(from player: AVPlayer) {
        if let boundaryObserver {
            player.removeTimeObserver(boundaryObserver.value)
        }
        boundaryObserver = nil
        if let playbackEndObserver {
            NotificationCenter.default.removeObserver(playbackEndObserver)
        }
        playbackEndObserver = nil
        if let playbackFailureObserver {
            NotificationCenter.default.removeObserver(playbackFailureObserver)
        }
        playbackFailureObserver = nil
    }

    private func makeAudioMix(
        track: AVAssetTrack,
        startTime: TimeInterval,
        endTime: TimeInterval
    ) -> AVAudioMix {
        let rampTimeRanges = MeetingCueFadeEnvelope.playbackRampTimeRanges(
            startTime: startTime,
            endTime: endTime
        )
        let preRollStart = CMTime(
            seconds: max(
                0,
                startTime - MeetingCueFadeEnvelope.decoderLookBehindDuration
            ),
            preferredTimescale: MeetingCueFadeEnvelope.timeScale
        )
        let end = CMTime(
            seconds: endTime,
            preferredTimescale: MeetingCueFadeEnvelope.timeScale
        )

        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.setVolume(0, at: preRollStart)
        Self.applyGainCurve(
            to: parameters,
            timeRanges: rampTimeRanges.fadeIn,
            isFadingIn: true
        )
        Self.applyGainCurve(
            to: parameters,
            timeRanges: rampTimeRanges.fadeOut,
            isFadingIn: false
        )
        parameters.setVolume(0, at: end)
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = [parameters]
        return audioMix
    }

    static func applyGainCurve(
        to parameters: AVMutableAudioMixInputParameters,
        startTime: TimeInterval,
        duration: TimeInterval,
        isFadingIn: Bool
    ) {
        let timeRanges = MeetingCueFadeEnvelope.rampTimeRanges(
            startTime: startTime,
            duration: duration
        )
        applyGainCurve(
            to: parameters,
            timeRanges: timeRanges,
            isFadingIn: isFadingIn
        )
    }

    private static func applyGainCurve(
        to parameters: AVMutableAudioMixInputParameters,
        timeRanges: [CMTimeRange],
        isFadingIn: Bool
    ) {
        let segmentCount = timeRanges.count
        for (segmentIndex, timeRange) in timeRanges.enumerated() {
            let startProgress = Double(segmentIndex) / Double(segmentCount)
            let endProgress = Double(segmentIndex + 1) / Double(segmentCount)
            let startGain = MeetingCueFadeEnvelope.gain(at: startProgress)
            let endGain = MeetingCueFadeEnvelope.gain(at: endProgress)
            parameters.setVolumeRamp(
                fromStartVolume: isFadingIn ? startGain : 1 - startGain,
                toEndVolume: isFadingIn ? endGain : 1 - endGain,
                timeRange: timeRange
            )
        }
    }

    private static func clampVolume(_ volume: Float) -> Float {
        min(max(volume.isFinite ? volume : 0, 0), 1)
    }

    private func seek(
        _ player: AVPlayer,
        to time: CMTime
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            player.seek(
                to: time,
                toleranceBefore: .zero,
                toleranceAfter: .zero
            ) { finished in
                continuation.resume(returning: finished)
            }
        }
    }

    private func waitUntilReady(
        _ player: AVPlayer,
        item: AVPlayerItem,
        playbackID: UUID
    ) async throws {
        for _ in 0..<500 {
            guard player.status == .unknown || item.status == .unknown else {
                break
            }
            try Task.checkCancellation()
            guard currentPlaybackID == playbackID else {
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        try ensureCurrentPlayback(playbackID)
        guard
            player.status == .readyToPlay,
            item.status == .readyToPlay
        else {
            throw player.error
                ?? item.error
                ?? MeetingCueAudioError.playbackPreparationFailed
        }
    }

    private func ensureCurrentPlayback(_ playbackID: UUID) throws {
        try Task.checkCancellation()
        guard currentPlaybackID == playbackID else {
            throw CancellationError()
        }
    }

    private func scheduleOutputUnmute(
        for player: AVPlayer,
        playbackID: UUID
    ) {
        outputUnmuteTask?.cancel()
        outputUnmuteTask = Task { [weak self, weak player] in
            do {
                try await Task.sleep(for: MeetingCueFadeEnvelope.outputUnmuteDelay)
                guard
                    let self,
                    let player,
                    currentPlaybackID == playbackID
                else {
                    return
                }
                outputUnmuteTask = nil
                player.volume = targetVolume
            } catch {
                return
            }
        }
    }
}

nonisolated private final class UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}
