//
//  StatusBarController.swift
//  CalSync
//
//  Created by Тумашев Дмитрий Сергеевич on 27.01.2026.
//

import AppKit
import Combine
import os

@MainActor
final class StatusBarController {
    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private weak var appCoordinator: AppCoordinator?
    private var statusObservation: AnyCancellable?
    private var attentionTask: Task<Void, Never>?
    private var isAttentionVisible = false
    private var currentPresentation: StatusBarPresentation?
    private let logger = Logger(subsystem: "CalSync", category: "StatusBar")

    init(
        appCoordinator: AppCoordinator,
        statusPublisher: AnyPublisher<AppViewModel.Status, Never>,
        meetingCuePublisher: AnyPublisher<MeetingCueState, Never>
    ) {
        self.appCoordinator = appCoordinator
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu = NSMenu()
        configureStatusItem()
        configureMenu()
        observeStatus(
            statusPublisher,
            meetingCuePublisher: meetingCuePublisher
        )
    }

    deinit {
        attentionTask?.cancel()
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        button.layer?.masksToBounds = true
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("CalSync")
        button.setAccessibilityHelp("Нажмите, чтобы открыть окно CalSync.")
        apply(StatusBarPresentation(status: .idle))
    }

    private func observeStatus(
        _ statusPublisher: AnyPublisher<AppViewModel.Status, Never>,
        meetingCuePublisher: AnyPublisher<MeetingCueState, Never>
    ) {
        statusObservation = Publishers.CombineLatest(
            statusPublisher,
            meetingCuePublisher
        )
        .sink { [weak self] status, meetingCue in
            Task { @MainActor [weak self] in
                self?.apply(
                    StatusBarPresentation(
                        status: status,
                        meetingCue: meetingCue
                    )
                )
            }
        }
    }

    private func apply(_ presentation: StatusBarPresentation) {
        guard let button = statusItem.button else { return }
        currentPresentation = presentation
        statusItem.length = presentation.title.isEmpty
            ? NSStatusItem.squareLength
            : NSStatusItem.variableLength
        let symbolImage = NSImage(
            systemSymbolName: presentation.symbolName,
            accessibilityDescription: presentation.accessibilityValue
        )
        let meetingCueFallback = presentation.isMeetingCue
            ? NSImage(
                systemSymbolName: "speaker.wave.2.fill",
                accessibilityDescription: presentation.accessibilityValue
            )
            : nil
        let image = symbolImage
            ?? meetingCueFallback
            ?? NSImage(systemSymbolName: "calendar", accessibilityDescription: "CalSync")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = presentation.title.isEmpty ? .imageOnly : .imageLeading
        button.title = presentation.title.isEmpty && presentation.isError && symbolImage == nil
            ? "!"
            : presentation.title
        button.toolTip = presentation.toolTip
        button.setAccessibilityHelp(
            presentation.isActiveMeetingCue
                ? "Нажмите, чтобы плавно завершить сигнал и открыть выбранное приложение; без него откроется CalSync."
                : "Нажмите, чтобы открыть окно CalSync."
        )
        button.setAccessibilityValue(presentation.accessibilityValue)
        updateAttention(for: presentation)
    }

    private func updateAttention(for presentation: StatusBarPresentation) {
        attentionTask?.cancel()
        attentionTask = nil

        switch presentation.attentionStyle {
        case .none:
            isAttentionVisible = false
            renderAttention()
        case .live:
            isAttentionVisible = true
            renderAttention()
        case .tickPulse:
            isAttentionVisible = true
            renderAttention()
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                return
            }
            scheduleTickPulseEnd()
        case .blink:
            isAttentionVisible = true
            renderAttention()
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                return
            }
            scheduleBlinking()
        }
    }

    private func scheduleTickPulseEnd() {
        attentionTask = Task { [weak self] in
            do {
                try await Task.sleep(
                    for: .seconds(MeetingCueTiming.tickPulseDuration)
                )
            } catch {
                return
            }
            guard
                let self,
                currentPresentation?.attentionStyle == .tickPulse
            else {
                return
            }
            isAttentionVisible = false
            renderAttention()
        }
    }

    private func scheduleBlinking() {
        attentionTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(
                        for: .seconds(MeetingCueTiming.blinkInterval)
                    )
                } catch {
                    return
                }
                guard
                    let self,
                    currentPresentation?.attentionStyle == .blink
                else {
                    return
                }
                isAttentionVisible.toggle()
                renderAttention()
            }
        }
    }

    private func renderAttention() {
        guard let button = statusItem.button else {
            return
        }
        let attentionStyle = currentPresentation?.attentionStyle ?? .none
        let isEmphasized = switch attentionStyle {
        case .live:
            true
        case .tickPulse, .blink:
            isAttentionVisible
        case .none:
            false
        }
        if let layer = button.layer {
            layer.backgroundColor = isEmphasized
                ? NSColor.systemRed.cgColor
                : NSColor.clear.cgColor
        }

        let normalTint = currentPresentation?.isError == true ? NSColor.systemRed : nil
        let emphasizedTint: NSColor = button.layer == nil ? .systemRed : .black
        button.contentTintColor = isEmphasized ? emphasizedTint : normalTint
        if !button.title.isEmpty {
            button.attributedTitle = NSAttributedString(
                string: button.title,
                attributes: [
                    .foregroundColor: isEmphasized
                        ? emphasizedTint
                        : NSColor.labelColor,
                ]
            )
        }
    }

    private func configureMenu() {
        menu.addItem(NSMenuItem(
            title: "Открыть CalSync",
            action: #selector(openMainWindow),
            keyEquivalent: ""
        ))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(
            title: "Синхронизировать",
            action: #selector(syncNow),
            keyEquivalent: ""
        ))
        menu.addItem(NSMenuItem(
            title: "Сбросить копии",
            action: #selector(resetSync),
            keyEquivalent: ""
        ))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(
            title: "Завершить CalSync",
            action: #selector(quitApp),
            keyEquivalent: "q"
        ))
        menu.items.forEach { $0.target = self }
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            guard StatusBarPrimaryAction.shouldHandlePrimaryClick(
                clickCount: event?.clickCount ?? 1
            ) else {
                return
            }
            appCoordinator?.handleStatusItemPrimaryAction()
        }
    }

    private func showMenu() {
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openMainWindow() {
        appCoordinator?.showMainWindow()
    }

    @objc private func syncNow() {
        appCoordinator?.syncNowFromStatusBar()
        logger.info("Sync now triggered.")
    }

    @objc private func resetSync() {
        appCoordinator?.resetSyncFromStatusBar()
        logger.info("Reset sync triggered.")
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
