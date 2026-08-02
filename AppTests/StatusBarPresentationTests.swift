//
//  StatusBarPresentationTests.swift
//  AppTests
//
//  Created by Codex on 12.07.2026.
//

import Testing
@testable import CalSync

struct StatusBarPresentationTests {
    @Test func idleUsesPlainCalendar() {
        let presentation = StatusBarPresentation(status: .idle)

        #expect(presentation.symbolName == "calendar")
        #expect(!presentation.isError)
        #expect(presentation.accessibilityValue == "Готов к синхронизации")
    }

    @Test func syncingUsesClockBadge() {
        let presentation = StatusBarPresentation(status: .syncing)

        #expect(presentation.symbolName == "calendar.badge.clock")
        #expect(!presentation.isError)
        #expect(presentation.accessibilityValue == "Идёт синхронизация")
    }

    @Test func errorUsesExclamationBadgeWithoutExposingDetails() {
        let presentation = StatusBarPresentation(status: .error("Sensitive details"))

        #expect(presentation.symbolName == "calendar.badge.exclamationmark")
        #expect(presentation.isError)
        #expect(presentation.accessibilityValue == "Ошибка синхронизации")
        #expect(!presentation.toolTip.contains("Sensitive details"))
    }
}
