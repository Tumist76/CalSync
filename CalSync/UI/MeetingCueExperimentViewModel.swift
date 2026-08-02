//
//  MeetingCueExperimentViewModel.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import Combine
import Foundation

@MainActor
final class MeetingCueExperimentViewModel: ObservableObject {
    nonisolated static let previewMeetingTitle = "Test Team Meeting"
    nonisolated static let previewLiveDisplayDuration =
        MeetingCueTiming.liveDisplayDuration
    nonisolated private static let waveformSampleCount = 240

    @Published var isEnabled: Bool {
        didSet {
            settingsStore.isMeetingCueEnabled = isEnabled
        }
    }
    @Published private(set) var audioSettings: MeetingCueAudioSettings?
    @Published private(set) var applicationSelection: MeetingCueApplicationSelection?
    @Published private(set) var isChoosingAudio = false
    @Published private(set) var isChoosingApplication = false
    @Published private(set) var isPreviewing = false
    @Published private(set) var isRuntimeCueActive = false
    @Published private(set) var previewState = MeetingCueState.idle
    @Published private(set) var isLoadingWaveform = false
    @Published private(set) var waveformSamples: [Float] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var runtimeErrorMessage: String?

    private let settingsStore: SettingsStore
    private let audioPicker: any MeetingCueAudioPicking
    private let applicationPicker: any MeetingCueApplicationPicking
    private let applicationLauncher: any MeetingCueApplicationLaunching
    private let audioPlayer: any MeetingCueAudioPlaying
    private let waveformLoader: any MeetingCueWaveformLoading
    private let clock: any MeetingCueClock
    private var previewTask: Task<Void, Never>?
    private var waveformTask: Task<Void, Never>?
    private var previewPlaybackID: UUID?
    private var didRequestPreviewApplicationLaunch = false
    private var activePreviewSessionID: UUID?
    private var applicationLaunchRequestID: UUID?

    init(
        settingsStore: SettingsStore = UserDefaultsSettingsStore(),
        audioPicker: (any MeetingCueAudioPicking)? = nil,
        applicationPicker: (any MeetingCueApplicationPicking)? = nil,
        applicationLauncher: (any MeetingCueApplicationLaunching)? = nil,
        audioPlayer: (any MeetingCueAudioPlaying)? = nil,
        waveformLoader: (any MeetingCueWaveformLoading)? = nil,
        clock: any MeetingCueClock = ContinuousMeetingCueClock()
    ) {
        self.settingsStore = settingsStore
        self.audioPicker = audioPicker ?? SystemMeetingCueAudioPicker()
        self.applicationPicker =
            applicationPicker ?? SystemMeetingCueApplicationPicker()
        self.applicationLauncher =
            applicationLauncher ?? SystemMeetingCueApplicationLauncher()
        self.audioPlayer = audioPlayer ?? MeetingCueAudioPlayer()
        self.waveformLoader = waveformLoader ?? MeetingCueWaveformLoader()
        self.clock = clock
        self.isEnabled = settingsStore.isMeetingCueEnabled
        self.audioSettings = settingsStore.meetingCueAudioSettings
        self.applicationSelection = settingsStore.meetingCueApplicationSelection
        if audioSettings != nil {
            reloadWaveform()
        }
    }

    deinit {
        previewTask?.cancel()
        waveformTask?.cancel()
    }

    func chooseAudio() async {
        guard !isChoosingAudio else {
            return
        }
        isChoosingAudio = true
        defer { isChoosingAudio = false }

        do {
            guard let selection = try await audioPicker.pickAudio() else {
                return
            }
            apply(
                MeetingCueAudioSettings.custom(
                    bookmarkData: selection.bookmarkData,
                    displayName: selection.displayName,
                    assetDuration: selection.duration,
                    volume: audioSettings?.volume
                        ?? MeetingCueAudioSettings.defaultVolume
                )
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setClipStart(_ value: TimeInterval) {
        guard let audioSettings else {
            return
        }
        apply(audioSettings.settingClipStart(value))
    }

    func chooseApplication() async {
        guard !isChoosingApplication else {
            return
        }
        isChoosingApplication = true
        defer { isChoosingApplication = false }

        do {
            guard let selection = try await applicationPicker.pickApplication() else {
                return
            }
            errorMessage = nil
            applicationSelection = selection
            settingsStore.meetingCueApplicationSelection = selection
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearApplicationSelection() {
        errorMessage = nil
        applicationSelection = nil
        settingsStore.meetingCueApplicationSelection = nil
    }

    func setClipEnd(_ value: TimeInterval) {
        guard let audioSettings else {
            return
        }
        apply(audioSettings.settingClipEnd(value))
    }

    func setClipRange(start: TimeInterval, end: TimeInterval) {
        guard let audioSettings else {
            return
        }
        apply(audioSettings.settingClipRange(start: start, end: end))
    }

    func setVolume(_ value: Float) {
        guard let audioSettings else {
            return
        }
        let settings = audioSettings.settingVolume(value)
        self.audioSettings = settings
        settingsStore.meetingCueAudioSettings = settings
        audioPlayer.setVolume(settings.volume)
    }

    func togglePreview() {
        guard audioSettings != nil, !isRuntimeCueActive else {
            return
        }
        if isPreviewing {
            stopPreview()
        } else {
            startPreview()
        }
    }

    var visibleErrorMessage: String? {
        errorMessage ?? runtimeErrorMessage
    }

    func updateRuntimeState(
        _ state: MeetingCueState,
        errorMessage: String?
    ) {
        let isActive = state.blocksPreview
        runtimeErrorMessage = errorMessage
        guard isRuntimeCueActive != isActive else {
            return
        }
        isRuntimeCueActive = isActive
        if isActive {
            stopPreview()
        }
    }

    func stopPreview() {
        let task = previewTask
        let playbackID = previewPlaybackID
        clearPreviewState()
        task?.cancel()
        if let playbackID {
            audioPlayer.stop(playbackID: playbackID)
        }
    }

    func skipPreviewAndLaunchApplication() {
        guard isPreviewing, previewState.blocksPreview else {
            return
        }

        let applicationSelection = applicationSelection
        let shouldLaunchApplication = applicationSelection != nil
            && !didRequestPreviewApplicationLaunch
        if shouldLaunchApplication {
            didRequestPreviewApplicationLaunch = true
        }
        let task = previewTask
        let playbackID = previewPlaybackID
        clearPreviewState()
        task?.cancel()
        errorMessage = nil
        if let playbackID {
            audioPlayer.fadeOutAndStop(playbackID: playbackID)
        }

        guard shouldLaunchApplication, let applicationSelection else {
            return
        }
        let launchRequestID = UUID()
        applicationLaunchRequestID = launchRequestID
        Task { [weak self, applicationLauncher] in
            do {
                try await applicationLauncher.launch(applicationSelection)
                guard self?.applicationLaunchRequestID == launchRequestID else {
                    return
                }
                self?.errorMessage = nil
            } catch {
                guard self?.applicationLaunchRequestID == launchRequestID else {
                    return
                }
                self?.errorMessage =
                    "Не удалось открыть приложение: "
                    + error.localizedDescription
            }
        }
    }

    private func apply(_ settings: MeetingCueAudioSettings) {
        let didChangeSource = settings.source != audioSettings?.source
        stopPreview()
        errorMessage = nil
        audioSettings = settings
        settingsStore.meetingCueAudioSettings = settings
        if didChangeSource {
            reloadWaveform()
        }
    }

    private func startPreview() {
        guard let settings = audioSettings else {
            return
        }
        let sessionID = UUID()
        activePreviewSessionID = sessionID
        applicationLaunchRequestID = nil
        errorMessage = nil
        isPreviewing = true
        didRequestPreviewApplicationLaunch = false
        previewTask = Task {
            [weak self, applicationLauncher, audioPlayer, clock] in
            var ownedPlaybackID: UUID?
            do {
                let playbackID = try await audioPlayer.playSegment(
                    source: settings.source,
                    from: settings.clipStart,
                    to: settings.clipEnd,
                    volume: settings.volume
                )
                ownedPlaybackID = playbackID
                guard
                    let self,
                    activePreviewSessionID == sessionID,
                    !Task.isCancelled
                else {
                    audioPlayer.stop(playbackID: playbackID)
                    return
                }
                previewPlaybackID = playbackID
                var timeRemaining = MeetingCueTiming.countdownDuration(
                    for: settings.clipDuration
                )
                while timeRemaining > 0 {
                    guard
                        activePreviewSessionID == sessionID,
                        !Task.isCancelled
                    else {
                        return
                    }
                    previewState = .countingDown(
                        title: Self.previewMeetingTitle,
                        secondsRemaining: max(1, Int(ceil(timeRemaining)))
                    )
                    let step = min(1, timeRemaining)
                    try await clock.sleep(for: .seconds(step))
                    timeRemaining -= step
                }
                guard
                    activePreviewSessionID == sessionID,
                    !Task.isCancelled
                else {
                    return
                }
                previewState = .live(title: Self.previewMeetingTitle)
                let audioTailDuration = min(
                    Self.previewLiveDisplayDuration,
                    .seconds(
                        MeetingCueTiming.audioTailDuration(
                            for: settings.clipDuration
                        )
                    )
                )
                if audioTailDuration > .zero {
                    try await clock.sleep(for: audioTailDuration)
                }
                try await audioPlayer.waitForCompletion(
                    playbackID: playbackID
                )
                guard
                    activePreviewSessionID == sessionID,
                    !Task.isCancelled
                else {
                    return
                }
                if previewPlaybackID == playbackID {
                    previewPlaybackID = nil
                }
                if
                    let applicationSelection,
                    !didRequestPreviewApplicationLaunch
                {
                    didRequestPreviewApplicationLaunch = true
                    let launchRequestID = UUID()
                    applicationLaunchRequestID = launchRequestID
                    do {
                        try await applicationLauncher.launch(
                            applicationSelection
                        )
                        guard
                            activePreviewSessionID == sessionID,
                            applicationLaunchRequestID == launchRequestID,
                            !Task.isCancelled
                        else {
                            return
                        }
                        errorMessage = nil
                    } catch {
                        guard
                            activePreviewSessionID == sessionID,
                            applicationLaunchRequestID == launchRequestID,
                            !Task.isCancelled
                        else {
                            return
                        }
                        errorMessage =
                            "Не удалось открыть приложение: "
                            + error.localizedDescription
                    }
                }
                let remainingLiveDisplayDuration =
                    Self.previewLiveDisplayDuration - audioTailDuration
                if remainingLiveDisplayDuration > .zero {
                    try await clock.sleep(for: remainingLiveDisplayDuration)
                }
                guard
                    activePreviewSessionID == sessionID,
                    !Task.isCancelled
                else {
                    return
                }
                clearPreviewState()
            } catch is CancellationError {
                guard
                    let self,
                    activePreviewSessionID == sessionID
                else {
                    return
                }
                clearPreviewState()
            } catch {
                guard
                    let self,
                    activePreviewSessionID == sessionID
                else {
                    return
                }
                if let playbackID = ownedPlaybackID {
                    audioPlayer.stop(playbackID: playbackID)
                }
                clearPreviewState()
                errorMessage = error.localizedDescription
            }
        }
    }

    private func reloadWaveform() {
        waveformTask?.cancel()
        guard let source = audioSettings?.source else {
            waveformSamples = []
            isLoadingWaveform = false
            waveformTask = nil
            return
        }
        isLoadingWaveform = true
        waveformTask = Task { [weak self, waveformLoader] in
            do {
                let samples = try await waveformLoader.loadSamples(
                    for: source,
                    sampleCount: Self.waveformSampleCount
                )
                guard
                    !Task.isCancelled,
                    self?.audioSettings?.source == source
                else {
                    return
                }
                self?.waveformSamples = samples
                self?.isLoadingWaveform = false
                self?.waveformTask = nil
            } catch is CancellationError {
                return
            } catch {
                guard self?.audioSettings?.source == source else {
                    return
                }
                self?.waveformSamples = []
                self?.isLoadingWaveform = false
                self?.waveformTask = nil
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    private func clearPreviewState() {
        activePreviewSessionID = nil
        applicationLaunchRequestID = nil
        previewTask = nil
        previewPlaybackID = nil
        isPreviewing = false
        previewState = .idle
    }
}
