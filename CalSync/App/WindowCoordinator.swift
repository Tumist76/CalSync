//
//  WindowCoordinator.swift
//  CalSync
//
//  Created by Тумашев Дмитрий Сергеевич on 27.01.2026.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class WindowCoordinator: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let viewModel: AppViewModel
    private let meetingCueExperimentViewModel: MeetingCueExperimentViewModel
    private let meetingCueController: MeetingCueController
    private var meetingCueConfigurationObservation: AnyCancellable?
    private var meetingCueRuntimeObservation: AnyCancellable?
    private var latestMeetingCueConfiguration: MeetingCueConfiguration?
    private var didStart = false

    override init() {
        let settingsStore = UserDefaultsSettingsStore()
        let eventKitGateway = EventKitGatewayImpl()
        let audioPlayer = MeetingCueAudioPlayer()
        let applicationLauncher = SystemMeetingCueApplicationLauncher()
        viewModel = AppViewModel(
            eventKitGateway: eventKitGateway,
            settingsStore: settingsStore
        )
        meetingCueExperimentViewModel = MeetingCueExperimentViewModel(
            settingsStore: settingsStore,
            applicationLauncher: applicationLauncher,
            audioPlayer: audioPlayer
        )
        meetingCueController = MeetingCueController(
            gateway: eventKitGateway,
            audioPlayer: audioPlayer,
            applicationLauncher: applicationLauncher
        )
        super.init()
        observeMeetingCueConfiguration()
        observeMeetingCueRuntime()
    }

    var statusPublisher: AnyPublisher<AppViewModel.Status, Never> {
        viewModel.$status
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    var meetingCuePublisher: AnyPublisher<MeetingCueState, Never> {
        Publishers.CombineLatest3(
            meetingCueController.$state,
            meetingCueExperimentViewModel.$previewState,
            meetingCueController.$errorMessage
        )
        .map { runtimeState, previewState, errorMessage in
            if let errorMessage {
                return .error(message: errorMessage)
            }
            return MeetingCueState.statusBarState(
                runtimeState: runtimeState,
                previewState: previewState
            )
        }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }

    func onAppStart() async {
        await viewModel.onAppStart()
        didStart = true
        if let latestMeetingCueConfiguration {
            meetingCueController.configure(latestMeetingCueConfiguration)
        }
    }

    func showMainWindow() {
        let window = window ?? createWindow()
        NSApp.setActivationPolicy(.regular)
        // A status-item click is explicit user intent. Plain `activate()` can leave
        // a background menu-bar app behind the current app (FB23508310).
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
    }

    func handleStatusItemPrimaryAction() {
        let action = StatusBarPrimaryAction.resolve(
            runtimeState: meetingCueController.state,
            runtimeErrorMessage: meetingCueController.errorMessage,
            hasRuntimeApplicationSelection:
                latestMeetingCueConfiguration?.applicationSelection != nil,
            previewState: meetingCueExperimentViewModel.previewState,
            hasPreviewApplicationSelection:
                meetingCueExperimentViewModel.applicationSelection != nil
        )

        switch action {
        case .openMainWindow:
            showMainWindow()
        case .skipRuntimeCue(let opensMainWindow):
            meetingCueController.skipActiveCueAndLaunchApplication()
            if opensMainWindow {
                showMainWindow()
            }
        case .skipPreviewCue(let opensMainWindow):
            meetingCueExperimentViewModel.skipPreviewAndLaunchApplication()
            if opensMainWindow {
                showMainWindow()
            }
        }
    }

    func syncNow() {
        viewModel.syncNow()
    }

    func resetSync() {
        viewModel.resetSync()
    }

    func windowWillClose(_ notification: Notification) {
        meetingCueExperimentViewModel.stopPreview()
        NSApp.setActivationPolicy(.accessory)
    }

    private func observeMeetingCueConfiguration() {
        // Meeting cues intentionally consume the already filtered Child calendar.
        // This keeps cue scheduling independent from the source-to-child sync flow.
        meetingCueConfigurationObservation = Publishers.CombineLatest4(
            viewModel.$childCalendarId,
            meetingCueExperimentViewModel.$isEnabled,
            meetingCueExperimentViewModel.$audioSettings,
            meetingCueExperimentViewModel.$applicationSelection
        )
        .map {
            childCalendarId,
            isEnabled,
            audioSettings,
            applicationSelection in
            MeetingCueConfiguration(
                isEnabled: isEnabled,
                childCalendarId: childCalendarId,
                audioSettings: audioSettings,
                applicationSelection: applicationSelection
            )
        }
        .removeDuplicates()
        .sink { [weak self] configuration in
            guard let self else {
                return
            }
            latestMeetingCueConfiguration = configuration
            guard didStart else {
                return
            }
            meetingCueController.configure(configuration)
        }
    }

    private func observeMeetingCueRuntime() {
        meetingCueRuntimeObservation = Publishers.CombineLatest(
            meetingCueController.$state,
            meetingCueController.$errorMessage
        )
            .sink { [weak meetingCueExperimentViewModel] state, errorMessage in
                meetingCueExperimentViewModel?.updateRuntimeState(
                    state,
                    errorMessage: errorMessage
                )
            }
    }

    private func createWindow() -> NSWindow {
        let view = MainWindowView()
            .environmentObject(viewModel)
            .environmentObject(meetingCueExperimentViewModel)
        let hostingView = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "CalSync"
        window.center()
        window.contentView = hostingView
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        return window
    }
}
