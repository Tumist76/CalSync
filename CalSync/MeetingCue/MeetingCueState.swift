//
//  MeetingCueState.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import Foundation

nonisolated struct MeetingCueConfiguration: Equatable, Sendable {
    let isEnabled: Bool
    let childCalendarId: String?
    let audioSettings: MeetingCueAudioSettings?
    let applicationSelection: MeetingCueApplicationSelection?

    var canSchedule: Bool {
        isEnabled
            && childCalendarId?.isEmpty == false
            && audioSettings != nil
    }

    func requiresScheduleRestart(comparedTo current: MeetingCueConfiguration) -> Bool {
        isEnabled != current.isEnabled
            || childCalendarId != current.childCalendarId
            || !hasSamePlaybackSegment(as: current)
    }

    func hasSamePlaybackSegment(as current: MeetingCueConfiguration) -> Bool {
        switch (audioSettings, current.audioSettings) {
        case (nil, nil):
            return true
        case (let newSettings?, let currentSettings?):
            return newSettings.hasSamePlaybackSegment(as: currentSettings)
        case (.none, .some), (.some, .none):
            return false
        }
    }
}

nonisolated enum MeetingCueState: Equatable, Sendable {
    case idle
    case scheduled(title: String, startDate: Date)
    case countingDown(title: String, secondsRemaining: Int)
    case live(title: String)
    case error(message: String)

    static func statusBarState(
        runtimeState: MeetingCueState,
        previewState: MeetingCueState
    ) -> MeetingCueState {
        switch runtimeState {
        case .countingDown, .live, .error:
            return runtimeState
        case .idle, .scheduled:
            switch previewState {
            case .idle:
                return runtimeState
            case .scheduled, .countingDown, .live, .error:
                return previewState
            }
        }
    }

    var blocksPreview: Bool {
        switch self {
        case .countingDown, .live:
            return true
        case .idle, .scheduled, .error:
            return false
        }
    }
}

nonisolated enum MeetingCueEventKey: Hashable, Sendable {
    case eventIdentifier(String)
    case occurrence(calendarItemIdentifier: String, occurrenceDate: Date)
    case calendarItem(calendarItemIdentifier: String, startDate: Date)
    case fallback(title: String, startDate: Date)

    init(event: EventInfo) {
        if
            (event.isRecurring || event.occurrenceDate != nil),
            let calendarItemIdentifier = event.calendarItemId
        {
            self = .occurrence(
                calendarItemIdentifier: calendarItemIdentifier,
                occurrenceDate: event.occurrenceDate ?? event.startDate
            )
        } else if let eventIdentifier = event.eventId, !eventIdentifier.isEmpty {
            self = .eventIdentifier(eventIdentifier)
        } else if let calendarItemIdentifier = event.calendarItemId {
            self = .calendarItem(
                calendarItemIdentifier: calendarItemIdentifier,
                startDate: event.startDate
            )
        } else {
            self = .fallback(title: event.title, startDate: event.startDate)
        }
    }
}
