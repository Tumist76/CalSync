//
//  StatusBarPresentation.swift
//  CalSync
//
//  Created by Codex on 12.07.2026.
//

import Foundation

nonisolated enum StatusBarAttentionStyle: Equatable, Sendable {
    case none
    case tickPulse
    case blink
    case live

    static func countdown(secondsRemaining: Int) -> StatusBarAttentionStyle {
        guard
            (1...MeetingCueTiming.attentionCountdownThreshold)
                .contains(secondsRemaining)
        else {
            return .none
        }
        return secondsRemaining <= MeetingCueTiming.rapidBlinkCountdownThreshold
            ? .blink
            : .tickPulse
    }
}

nonisolated enum StatusBarPrimaryAction: Equatable, Sendable {
    case openMainWindow
    case skipRuntimeCue(opensMainWindow: Bool)
    case skipPreviewCue(opensMainWindow: Bool)

    static func shouldHandlePrimaryClick(clickCount: Int) -> Bool {
        clickCount <= 1
    }

    static func resolve(
        runtimeState: MeetingCueState,
        runtimeErrorMessage: String?,
        hasRuntimeApplicationSelection: Bool,
        previewState: MeetingCueState,
        hasPreviewApplicationSelection: Bool
    ) -> StatusBarPrimaryAction {
        if runtimeErrorMessage != nil {
            return .openMainWindow
        }
        if runtimeState.blocksPreview {
            return .skipRuntimeCue(
                opensMainWindow: !hasRuntimeApplicationSelection
            )
        }
        if previewState.blocksPreview {
            return .skipPreviewCue(
                opensMainWindow: !hasPreviewApplicationSelection
            )
        }
        return .openMainWindow
    }
}

nonisolated struct StatusBarPresentation: Equatable, Sendable {
    let symbolName: String
    let title: String
    let toolTip: String
    let accessibilityValue: String
    let isError: Bool
    let isMeetingCue: Bool
    let attentionStyle: StatusBarAttentionStyle

    var isUrgent: Bool {
        switch attentionStyle {
        case .tickPulse, .blink:
            return true
        case .none, .live:
            return false
        }
    }

    var isActiveMeetingCue: Bool {
        isMeetingCue && !isError && !title.isEmpty
    }

    init(
        status: AppViewModel.Status,
        meetingCue: MeetingCueState = .idle
    ) {
        switch meetingCue {
        case .countingDown(let title, let secondsRemaining):
            let displayTitle = Self.displayTitle(title)
            let normalizedSeconds = max(0, secondsRemaining)
            let countdown = MeetingCueTimeFormatter.countdownString(
                TimeInterval(normalizedSeconds)
            )
            symbolName = "dot.radiowaves.left.and.right"
            self.title = "\(displayTitle) in \(countdown)"
            toolTip = "\(displayTitle) starts in \(normalizedSeconds) seconds."
            accessibilityValue = toolTip
            isError = false
            isMeetingCue = true
            attentionStyle = .countdown(secondsRemaining: normalizedSeconds)
            return
        case .live(let title):
            let displayTitle = Self.displayTitle(title)
            symbolName = "dot.radiowaves.left.and.right"
            self.title = "\(displayTitle) is live"
            toolTip = "\(displayTitle) is live."
            accessibilityValue = toolTip
            isError = false
            isMeetingCue = true
            attentionStyle = .live
            return
        case .error(let message):
            symbolName = "speaker.slash.fill"
            title = ""
            toolTip = message
            accessibilityValue = "Ошибка сигнала перед встречей"
            isError = true
            isMeetingCue = true
            attentionStyle = .none
            return
        case .idle, .scheduled:
            break
        }

        switch status {
        case .idle:
            symbolName = "calendar"
            title = ""
            toolTip = "CalSync готов к синхронизации."
            accessibilityValue = "Готов к синхронизации"
            isError = false
            isMeetingCue = false
            attentionStyle = .none
        case .syncing:
            symbolName = "calendar.badge.clock"
            title = ""
            toolTip = "CalSync синхронизирует календари."
            accessibilityValue = "Идёт синхронизация"
            isError = false
            isMeetingCue = false
            attentionStyle = .none
        case .error:
            symbolName = "calendar.badge.exclamationmark"
            title = ""
            toolTip = "Ошибка синхронизации. Откройте CalSync."
            accessibilityValue = "Ошибка синхронизации"
            isError = true
            isMeetingCue = false
            attentionStyle = .none
        }
    }

    private static func displayTitle(_ title: String) -> String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmedTitle.isEmpty ? "Встреча" : trimmedTitle
        guard resolvedTitle.count > 36 else {
            return resolvedTitle
        }
        return "\(resolvedTitle.prefix(35))…"
    }
}
