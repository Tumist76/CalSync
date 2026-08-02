//
//  MeetingCueController.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

@preconcurrency import AppKit
import Combine
import Foundation

@MainActor
final class MeetingCueController {
    @Published private(set) var state = MeetingCueState.idle
    @Published private(set) var errorMessage: String?

    private var engine: MeetingCueEngine?
    private var engineCommandTask: Task<Void, Never>?
    private var notificationObservers: [NSObjectProtocol] = []

    convenience init() {
        self.init(
            gateway: EventKitGatewayImpl(),
            audioPlayer: MeetingCueAudioPlayer(),
            applicationLauncher: SystemMeetingCueApplicationLauncher()
        )
    }

    init(
        gateway: EventKitGateway,
        audioPlayer: any MeetingCueAudioPlaying,
        applicationLauncher: any MeetingCueApplicationLaunching
    ) {
        engine = MeetingCueEngine(
            gateway: gateway,
            audioPlayer: audioPlayer,
            applicationLauncher: applicationLauncher,
            onUpdate: { [weak self] state in
                self?.state = state
            },
            onError: { [weak self] message in
                self?.errorMessage = message
            }
        )
        observeSystemScheduleChanges()
    }

    deinit {
        engineCommandTask?.cancel()
        notificationObservers.forEach(NotificationCenter.default.removeObserver)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func configure(_ configuration: MeetingCueConfiguration) {
        errorMessage = nil
        enqueueEngineCommand { engine in
            await engine.configure(configuration)
        }
    }

    func stop() {
        errorMessage = nil
        enqueueEngineCommand { engine in
            await engine.stop()
        }
    }

    func skipActiveCueAndLaunchApplication() {
        errorMessage = nil
        enqueueEngineCommand { engine in
            await engine.skipActiveCueAndLaunchApplication()
        }
    }

    private func observeSystemScheduleChanges() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            .NSSystemClockDidChange,
            .NSSystemTimeZoneDidChange,
            .NSCalendarDayChanged,
        ]
        notificationObservers = names.map { name in
            center.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.forceReschedule()
                }
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func workspaceDidWake() {
        forceReschedule()
    }

    private func forceReschedule() {
        enqueueEngineCommand { engine in
            await engine.forceReschedule()
        }
    }

    private func enqueueEngineCommand(
        _ command: @escaping @Sendable (MeetingCueEngine) async -> Void
    ) {
        let previousTask = engineCommandTask
        let engine = engine
        engineCommandTask = Task {
            await previousTask?.value
            guard !Task.isCancelled, let engine else {
                return
            }
            await command(engine)
        }
    }
}
