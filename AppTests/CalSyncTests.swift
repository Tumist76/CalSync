//
//  CalSyncTests.swift
//  CalSyncTests
//
//  Created by Тумашев Дмитрий Сергеевич on 27.01.2026.
//

import Foundation
import Testing
@testable import CalSync

struct CalSyncTests {

    @Test func onAppStartRequestsAccessAndLoadsCalendars() async throws {
        let gateway = FakeEventKitGateway()
        gateway.calendarsToReturn = [
            CalendarInfo(id: "source-id", title: "Source", sourceTitle: "iCloud", isWritable: false),
            CalendarInfo(id: "child-id", title: "Child", sourceTitle: "iCloud", isWritable: true),
        ]
        let viewModel = await makeViewModel(eventKitGateway: gateway)

        await viewModel.onAppStart()

        #expect(await viewModel.status == .idle)
        #expect(await viewModel.calendars.count == 2)
    }

    @Test func requestCalendarAccessSetsErrorOnDeniedAccess() async throws {
        let gateway = FakeEventKitGateway()
        gateway.requestAccessError = EventKitGatewayError.accessDenied
        let viewModel = await makeViewModel(eventKitGateway: gateway)

        await viewModel.requestCalendarAccess()

        let status = await viewModel.status
        if case .error(let message) = status {
            #expect(message?.contains("Нет доступа к календарям") == true)
            #expect(message?.contains("Системные настройки") == true)
            #expect(message?.contains("tccutil") == false)
        } else {
            #expect(Bool(false))
        }
        #expect(await viewModel.errors.count == 1)
        #expect(await viewModel.calendars.isEmpty)
    }

    @Test func selectingSameSourceAndChildClearsChildAndAddsError() async throws {
        let viewModel = await makeViewModel()
        await MainActor.run {
            viewModel.calendars = [
                CalendarInfo(id: "calendar-id", title: "Main", sourceTitle: nil, isWritable: true),
            ]
            viewModel.sourceCalendarId = "calendar-id"
            viewModel.childCalendarId = "calendar-id"
        }

        #expect(await viewModel.sourceCalendarId == "calendar-id")
        #expect(await viewModel.childCalendarId == nil)
        #expect(await viewModel.errors.last == "Source и Child календари должны отличаться.")
    }

    @Test func sourceCalendarDisappearedClearsSelectionAndSetsError() async throws {
        let viewModel = await makeViewModel()
        await MainActor.run {
            viewModel.calendars = [
                CalendarInfo(id: "source-id", title: "Source", sourceTitle: "iCloud", isWritable: true),
                CalendarInfo(id: "child-id", title: "Child", sourceTitle: "iCloud", isWritable: true),
            ]
            viewModel.sourceCalendarId = "source-id"
            viewModel.childCalendarId = "child-id"
            viewModel.calendars = [
                CalendarInfo(id: "child-id", title: "Child", sourceTitle: "iCloud", isWritable: true),
            ]
        }

        #expect(await viewModel.sourceCalendarId == nil)
        #expect(await viewModel.status == .error("Source календарь недоступен."))
    }

    @Test func loadingCalendarsKeepsErrorWhenStoredSourceDisappeared() async throws {
        let gateway = FakeEventKitGateway()
        gateway.calendarsToReturn = [
            CalendarInfo(id: "child-id", title: "Child", sourceTitle: "iCloud", isWritable: true),
        ]
        let (store, userDefaults, suiteName) = makeSettingsStore()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        store.sourceCalendarId = "missing-source"
        store.childCalendarId = "child-id"
        let viewModel = await makeViewModel(
            eventKitGateway: gateway,
            settingsStore: store
        )

        await viewModel.loadCalendars()

        #expect(await viewModel.sourceCalendarId == nil)
        #expect(await viewModel.status == .error("Source календарь недоступен."))
    }

    @Test func appViewModelInitReadsSettingsFromStore() async throws {
        let (store, userDefaults, suiteName) = makeSettingsStore()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        store.sourceCalendarId = "stored-source"
        store.childCalendarId = "stored-child"
        store.daysBack = 7
        store.daysForward = 21
        store.excludeCanceledEventsByStatus = false
        store.useCanceledTitlePrefixFilter = true
        store.canceledTitlePrefixes = ["Снято", "Не состоится"]
        store.isAutoSyncEnabled = false
        store.autoSyncIntervalMinutes = 30

        let viewModel = await makeViewModel(
            eventKitGateway: FakeEventKitGateway(),
            settingsStore: store
        )

        #expect(await viewModel.sourceCalendarId == "stored-source")
        #expect(await viewModel.childCalendarId == "stored-child")
        #expect(await viewModel.daysBack == 7)
        #expect(await viewModel.daysForward == 21)
        #expect(await viewModel.excludeCanceledEventsByStatus == false)
        #expect(await viewModel.useCanceledTitlePrefixFilter)
        #expect(await viewModel.canceledTitlePrefixes == ["Снято", "Не состоится"])
        #expect(await viewModel.isAutoSyncEnabled == false)
        #expect(await viewModel.autoSyncIntervalMinutes == 30)
    }

    @Test func autoSyncSettingsUseExpectedDefaultsAndClampInterval() throws {
        let (store, userDefaults, suiteName) = makeSettingsStore()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        #expect(store.isAutoSyncEnabled)
        #expect(store.autoSyncIntervalMinutes == 15)

        store.autoSyncIntervalMinutes = 0
        #expect(store.autoSyncIntervalMinutes == 1)

        store.autoSyncIntervalMinutes = 2_000
        #expect(store.autoSyncIntervalMinutes == 1_440)
    }

    @Test func canceledEventFiltersDefaultToDisabled() throws {
        let (store, userDefaults, suiteName) = makeSettingsStore()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        #expect(!store.excludeCanceledEventsByStatus)
        #expect(!store.useCanceledTitlePrefixFilter)
        #expect(store.canceledTitlePrefixes == UserDefaultsSettingsStore.defaultCanceledTitlePrefixes)
    }

    @Test func customCanceledTitlePrefixesNormalizeAndPersist() async throws {
        let (store, userDefaults, suiteName) = makeSettingsStore()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        store.canceledTitlePrefixes = ["  Снято  ", "снято", "", "Не состоится"]
        #expect(store.canceledTitlePrefixes == ["Снято", "Не состоится"])

        let viewModel = await makeViewModel(
            eventKitGateway: FakeEventKitGateway(),
            settingsStore: store
        )
        #expect(await viewModel.canceledTitlePrefixes == ["Снято", "Не состоится"])

        let added = await viewModel.addCanceledTitlePrefix("  Перенесено  ")
        let duplicateAdded = await viewModel.addCanceledTitlePrefix("ПЕРЕНЕСЕНО")
        await viewModel.removeCanceledTitlePrefix("Не состоится")

        #expect(added)
        #expect(!duplicateAdded)
        #expect(store.canceledTitlePrefixes == ["Снято", "Перенесено"])

        let restoredViewModel = await makeViewModel(
            eventKitGateway: FakeEventKitGateway(),
            settingsStore: store
        )
        #expect(await restoredViewModel.canceledTitlePrefixes == ["Снято", "Перенесено"])
    }

    @Test func emptyCanceledTitlePrefixListDoesNotRestoreDefaults() throws {
        let (store, userDefaults, suiteName) = makeSettingsStore()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        store.canceledTitlePrefixes = []

        let restoredStore = UserDefaultsSettingsStore(userDefaults: userDefaults)
        #expect(restoredStore.canceledTitlePrefixes.isEmpty)
    }

    @Test(arguments: [true, false])
    func legacyCanceledFilterMigratesToBothIndependentFilters(_ legacyValue: Bool) throws {
        let suiteName = "CalSyncTests.LegacySettings.\(UUID().uuidString)"
        guard let userDefaults = UserDefaults(suiteName: suiteName) else {
            fatalError("Failed to create UserDefaults suite \(suiteName)")
        }
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults.set(legacyValue, forKey: "settings.excludeCanceledEvents")

        let store = UserDefaultsSettingsStore(userDefaults: userDefaults)

        #expect(store.excludeCanceledEventsByStatus == legacyValue)
        #expect(store.useCanceledTitlePrefixFilter == legacyValue)
    }

    @Test func appViewModelPersistsAndRestoresSettings() async throws {
        let (store, userDefaults, suiteName) = makeSettingsStore()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let firstViewModel = await makeViewModel(
            eventKitGateway: FakeEventKitGateway(),
            settingsStore: store
        )

        await MainActor.run {
            firstViewModel.calendars = [
                CalendarInfo(id: "source-id", title: "Source", sourceTitle: "iCloud", isWritable: true),
                CalendarInfo(id: "child-id", title: "Child", sourceTitle: "iCloud", isWritable: true),
            ]
            firstViewModel.sourceCalendarId = "source-id"
            firstViewModel.childCalendarId = "child-id"
            firstViewModel.daysBack = 3
            firstViewModel.daysForward = 45
            firstViewModel.excludeCanceledEventsByStatus = false
            firstViewModel.useCanceledTitlePrefixFilter = true
            firstViewModel.isAutoSyncEnabled = false
            firstViewModel.autoSyncIntervalMinutes = 45
        }

        let secondViewModel = await makeViewModel(
            eventKitGateway: FakeEventKitGateway(),
            settingsStore: store
        )

        #expect(await secondViewModel.sourceCalendarId == "source-id")
        #expect(await secondViewModel.childCalendarId == "child-id")
        #expect(await secondViewModel.daysBack == 3)
        #expect(await secondViewModel.daysForward == 45)
        #expect(await secondViewModel.excludeCanceledEventsByStatus == false)
        #expect(await secondViewModel.useCanceledTitlePrefixFilter)
        #expect(await secondViewModel.isAutoSyncEnabled == false)
        #expect(await secondViewModel.autoSyncIntervalMinutes == 45)
    }

    @Test func appStartRunsImmediateSyncWhenAutoSyncIsEnabled() async throws {
        let (store, userDefaults, suiteName) = makeSettingsStore()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        store.sourceCalendarId = "source-id"
        store.childCalendarId = "child-id"
        store.isAutoSyncEnabled = true
        let gateway = FakeEventKitGateway()
        gateway.calendarsToReturn = [
            CalendarInfo(id: "source-id", title: "Source", sourceTitle: "Exchange", isWritable: false),
            CalendarInfo(id: "child-id", title: "Child", sourceTitle: "iCloud", isWritable: true),
        ]
        let viewModel = await makeViewModel(
            eventKitGateway: gateway,
            settingsStore: store
        )

        await viewModel.onAppStart()

        #expect(gateway.fetchEventsCallCount == 1)
        #expect(await viewModel.lastSyncOutcome == .succeeded)
        #expect(await viewModel.lastSyncReasons == [.appLaunch])
    }

    @Test func appStartDoesNotSyncWhenAutoSyncIsDisabled() async throws {
        let (store, userDefaults, suiteName) = makeSettingsStore()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        store.sourceCalendarId = "source-id"
        store.childCalendarId = "child-id"
        store.isAutoSyncEnabled = false
        let gateway = FakeEventKitGateway()
        gateway.calendarsToReturn = [
            CalendarInfo(id: "source-id", title: "Source", sourceTitle: "Exchange", isWritable: false),
            CalendarInfo(id: "child-id", title: "Child", sourceTitle: "iCloud", isWritable: true),
        ]
        let viewModel = await makeViewModel(
            eventKitGateway: gateway,
            settingsStore: store
        )

        await viewModel.onAppStart()

        #expect(gateway.fetchEventsCallCount == 0)
        #expect(await viewModel.lastSyncOutcome == nil)
    }

    @Test func enablingAutoSyncRunsImmediately() async throws {
        let (store, userDefaults, suiteName) = makeSettingsStore()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        store.sourceCalendarId = "source-id"
        store.childCalendarId = "child-id"
        store.isAutoSyncEnabled = false
        let gateway = FakeEventKitGateway()
        let diagnosticsStore = TestSyncDiagnosticsStore()
        gateway.calendarsToReturn = [
            CalendarInfo(id: "source-id", title: "Source", sourceTitle: "Exchange", isWritable: false),
            CalendarInfo(id: "child-id", title: "Child", sourceTitle: "iCloud", isWritable: true),
        ]
        let viewModel = await makeViewModel(
            eventKitGateway: gateway,
            settingsStore: store,
            diagnosticsStore: diagnosticsStore
        )
        await viewModel.onAppStart()

        await MainActor.run {
            viewModel.isAutoSyncEnabled = true
        }
        let completedAttempt = await diagnosticsStore.nextSuccessfulAttempt()

        #expect(gateway.fetchEventsCallCount == 1)
        #expect(completedAttempt.reasons == [.autoSyncEnabled])
        #expect(await viewModel.lastSyncOutcome == .succeeded)
        #expect(await viewModel.lastSyncReasons == [.autoSyncEnabled])
    }

    @Test func failedAttemptReplacesLatestResultButKeepsLastSuccess() async throws {
        let diagnosticsSuite = "CalSyncTests.Diagnostics.\(UUID().uuidString)"
        guard let userDefaults = UserDefaults(suiteName: diagnosticsSuite) else {
            fatalError("Failed to create UserDefaults suite \(diagnosticsSuite)")
        }
        defer { userDefaults.removePersistentDomain(forName: diagnosticsSuite) }
        let diagnosticsStore = UserDefaultsSyncDiagnosticsStore(userDefaults: userDefaults)
        let viewModel = await makeViewModel(diagnosticsStore: diagnosticsStore)
        let successAt = Date(timeIntervalSince1970: 1_737_000_000)
        let failureAt = successAt.addingTimeInterval(300)

        await viewModel.applySyncUpdate(
            .completed(
                finishedAt: successAt,
                reasons: [.manual],
                totalFetched: 2,
                created: 1,
                updated: 1,
                deleted: 0
            )
        )
        await viewModel.applySyncUpdate(
            .failed(
                finishedAt: failureAt,
                reasons: [.fallbackTimer],
                message: "Timer failed"
            )
        )

        #expect(await viewModel.lastSuccessfulSyncAt == successAt)
        #expect(await viewModel.lastSyncAttemptAt == failureAt)
        #expect(await viewModel.lastSyncOutcome == .failed)
        #expect(await viewModel.lastSyncReasons == [.fallbackTimer])
        #expect(await viewModel.totalFetchedCount == 0)
        #expect(await viewModel.createdCount == 0)
        #expect(await viewModel.updatedCount == 0)
        #expect(await viewModel.deletedCount == 0)

        let restoredViewModel = await makeViewModel(diagnosticsStore: diagnosticsStore)
        #expect(await restoredViewModel.lastSuccessfulSyncAt == successAt)
        #expect(await restoredViewModel.lastSyncAttemptAt == failureAt)
        #expect(await restoredViewModel.lastSyncOutcome == .failed)
        #expect(await restoredViewModel.lastSyncReasons == [.fallbackTimer])
        #expect(await restoredViewModel.totalFetchedCount == 0)
        #expect(await restoredViewModel.createdCount == 0)
        #expect(await restoredViewModel.updatedCount == 0)
        #expect(await restoredViewModel.deletedCount == 0)
        #expect(await restoredViewModel.status == .error("Последняя попытка синхронизации завершилась ошибкой."))
    }

    @Test func successfulAttemptRestoresItsMetrics() async throws {
        let diagnosticsSuite = "CalSyncTests.SuccessMetrics.\(UUID().uuidString)"
        guard let userDefaults = UserDefaults(suiteName: diagnosticsSuite) else {
            fatalError("Failed to create UserDefaults suite \(diagnosticsSuite)")
        }
        defer { userDefaults.removePersistentDomain(forName: diagnosticsSuite) }
        let diagnosticsStore = UserDefaultsSyncDiagnosticsStore(userDefaults: userDefaults)
        let viewModel = await makeViewModel(diagnosticsStore: diagnosticsStore)
        let finishedAt = Date(timeIntervalSince1970: 1_737_000_000)

        await viewModel.applySyncUpdate(
            .completed(
                finishedAt: finishedAt,
                reasons: [.manual],
                totalFetched: 8,
                created: 3,
                updated: 2,
                deleted: 1
            )
        )

        let restoredViewModel = await makeViewModel(diagnosticsStore: diagnosticsStore)
        #expect(await restoredViewModel.lastSyncOutcome == .succeeded)
        #expect(await restoredViewModel.totalFetchedCount == 8)
        #expect(await restoredViewModel.createdCount == 3)
        #expect(await restoredViewModel.updatedCount == 2)
        #expect(await restoredViewModel.deletedCount == 1)
    }

}

@MainActor
private func makeViewModel(
    eventKitGateway: EventKitGateway? = nil,
    settingsStore: SettingsStore? = nil,
    diagnosticsStore: SyncDiagnosticsStore = TestSyncDiagnosticsStore()
) -> AppViewModel {
    let isolatedSettingsStore = settingsStore ?? makeIsolatedSettingsStore()
    return AppViewModel(
        eventKitGateway: eventKitGateway,
        settingsStore: isolatedSettingsStore,
        diagnosticsStore: diagnosticsStore,
        persistenceController: PersistenceController(inMemory: true)
    )
}

private func makeIsolatedSettingsStore() -> UserDefaultsSettingsStore {
    let suiteName = "CalSyncTests.IsolatedSettings.\(UUID().uuidString)"
    guard let userDefaults = UserDefaults(suiteName: suiteName) else {
        fatalError("Failed to create UserDefaults suite \(suiteName)")
    }
    userDefaults.removePersistentDomain(forName: suiteName)
    return UserDefaultsSettingsStore(userDefaults: userDefaults)
}

private final class TestSyncDiagnosticsStore: SyncDiagnosticsStore {
    private let attempts: AsyncStream<SyncAttemptSnapshot>
    private let attemptContinuation: AsyncStream<SyncAttemptSnapshot>.Continuation

    var lastAttempt: SyncAttemptSnapshot? {
        didSet {
            if let lastAttempt {
                attemptContinuation.yield(lastAttempt)
            }
        }
    }
    var lastSuccessfulSyncAt: Date?

    init() {
        let stream = AsyncStream<SyncAttemptSnapshot>.makeStream()
        attempts = stream.stream
        attemptContinuation = stream.continuation
    }

    deinit {
        attemptContinuation.finish()
    }

    func clear() {
        lastAttempt = nil
        lastSuccessfulSyncAt = nil
    }

    func nextSuccessfulAttempt() async -> SyncAttemptSnapshot {
        for await attempt in attempts where attempt.outcome == .succeeded {
            return attempt
        }
        preconditionFailure("The sync diagnostics stream ended before a successful attempt.")
    }
}

private func makeSettingsStore() -> (UserDefaultsSettingsStore, UserDefaults, String) {
    let suiteName = "CalSyncTests.Settings.\(UUID().uuidString)"
    guard let userDefaults = UserDefaults(suiteName: suiteName) else {
        fatalError("Failed to create UserDefaults suite \(suiteName)")
    }
    userDefaults.removePersistentDomain(forName: suiteName)
    let store = UserDefaultsSettingsStore(userDefaults: userDefaults)
    return (store, userDefaults, suiteName)
}
