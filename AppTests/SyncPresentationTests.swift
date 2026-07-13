//
//  SyncPresentationTests.swift
//  AppTests
//
//  Created by Codex on 12.07.2026.
//

import Testing
@testable import CalSync

struct SyncPresentationTests {
    @Test func successfulIdleStateShowsCompletedSync() {
        let presentation = SyncStatePresentation(status: .idle, lastOutcome: .succeeded)

        #expect(presentation.title == "Синхронизировано")
        #expect(presentation.systemImage == "checkmark.circle.fill")
        #expect(presentation.tone == .success)
    }

    @Test func errorStateDoesNotExposeErrorMessage() {
        let presentation = SyncStatePresentation(
            status: .error("Sensitive calendar details"),
            lastOutcome: .failed
        )

        #expect(presentation.title == "Ошибка")
        #expect(!presentation.title.contains("Sensitive"))
        #expect(presentation.tone == .error)
    }

    @Test func reasonsUseConciseUserFacingLabels() {
        let reasons: Set<SyncReason> = [.eventStoreChanged, .fallbackTimer]

        #expect(SyncRunText.reasonsText(reasons) == "Изменение календаря, Проверка по таймеру")
    }
}
