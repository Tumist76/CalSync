//
//  SyncEngineTests.swift
//  AppTests
//
//  Created by Codex on 09.02.2026.
//

import Foundation
import CoreData
import Testing
@testable import CalSync

@Suite(.serialized)
struct SyncEngineTests {

    @Test func requestSyncDebouncesRapidBurstIntoSingleRun() async throws {
        let probe = SyncRunProbe()
        let clock = TestSyncEngineClock()
        let (engine, _, _, _, _, userDefaults, suiteName) = makeSyncEngine(
            debounce: .milliseconds(100),
            clock: clock,
            syncWorkOverride: { _ in
                _ = await probe.beginRun()
                await probe.finishRun()
                return SyncEngine.SyncResult(totalFetched: 0, created: 0, updated: 0, deleted: 0)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        for _ in 0..<10 {
            await engine.requestSync(reason: .eventStoreChanged)
        }

        #expect(await clock.waitForOnlySleeper(for: .milliseconds(100)))
        await clock.advance(by: .milliseconds(100))
        #expect(await probe.waitForRuns(1))

        #expect(await probe.runs == 1)
        #expect(await probe.maxConcurrentRuns == 1)
    }

    @Test func syncNowKeepsSingleFlightWhenCalledInParallel() async throws {
        let probe = SyncRunProbe()
        let firstRunGate = AsyncGate()
        let (engine, _, _, _, _, userDefaults, suiteName) = makeSyncEngine(
            debounce: .milliseconds(100),
            syncWorkOverride: { _ in
                let run = await probe.beginRun()
                if run == 1 {
                    await firstRunGate.wait()
                }
                await probe.finishRun()
                return SyncEngine.SyncResult(totalFetched: 0, created: 0, updated: 0, deleted: 0)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let first = Task { await engine.syncNow() }
        #expect(await probe.waitForRuns(1))
        let second = Task { await engine.syncNow() }
        await drainScheduledTasks()

        #expect(await probe.runs == 1)
        #expect(await probe.maxConcurrentRuns == 1)
        await firstRunGate.open()

        _ = await first.value
        _ = await second.value

        #expect(await probe.maxConcurrentRuns == 1)
        #expect(await probe.runs == 2)
    }

    @Test func eventStoreChangesDuringSuppressionCoalesceIntoFollowUpSync() async throws {
        let probe = SyncRunProbe()
        let firstRunGate = AsyncGate()
        let clock = TestSyncEngineClock()
        let (engine, gateway, _, _, _, userDefaults, suiteName) = makeSyncEngine(
            debounce: .milliseconds(20),
            clock: clock,
            eventStoreChangeSuppressionInterval: 0.3,
            syncWorkOverride: { _ in
                let run = await probe.beginRun()
                if run == 1 {
                    await firstRunGate.wait()
                }
                await probe.finishRun()
                return SyncEngine.SyncResult(totalFetched: 0, created: 0, updated: 0, deleted: 0)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        await engine.startObservingEventStoreChanges()

        gateway.triggerStoreChange()
        #expect(await clock.waitForSleeper(for: .milliseconds(20)))
        await clock.advance(by: .milliseconds(20))
        #expect(await probe.waitForRuns(1))

        gateway.triggerStoreChange() // while syncing
        await drainScheduledTasks()
        await firstRunGate.open()
        #expect(await clock.waitForSleeperCount(1))

        gateway.triggerStoreChange() // right after sync, inside suppression window
        gateway.triggerStoreChange() // another notification must join the same follow-up
        await drainScheduledTasks()

        #expect(await probe.runs == 1)

        await clock.advance(by: .seconds(1))
        #expect(await probe.waitForRuns(2))

        #expect(await probe.runs == 2)
        #expect(await probe.maxConcurrentRuns == 1)
    }

    @Test func disablingAutoSyncCancelsPendingEventButManualStillRuns() async throws {
        let probe = SyncRunProbe()
        let clock = TestSyncEngineClock()
        let (engine, gateway, _, _, _, userDefaults, suiteName) = makeSyncEngine(
            debounce: .milliseconds(100),
            clock: clock,
            syncWorkOverride: { _ in
                _ = await probe.beginRun()
                await probe.finishRun()
                return SyncEngine.SyncResult(totalFetched: 0, created: 0, updated: 0, deleted: 0)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        await engine.configureAutoSync(isEnabled: true, fallbackInterval: .seconds(5))
        gateway.triggerStoreChange()
        #expect(await clock.waitForSleeperCount(2))
        await engine.configureAutoSync(isEnabled: false, fallbackInterval: .seconds(5))
        #expect(await clock.waitForSleeperCount(0))
        await clock.advance(by: .seconds(10))
        await drainScheduledTasks()

        #expect(await probe.runs == 0)

        await engine.syncNow()

        #expect(await probe.runs == 1)
    }

    @Test func enabledAutoSyncRunsForEventStoreChange() async throws {
        let reasonProbe = SyncReasonProbe()
        let clock = TestSyncEngineClock()
        let (engine, gateway, _, _, _, userDefaults, suiteName) = makeSyncEngine(
            debounce: .milliseconds(20),
            clock: clock,
            syncWorkOverride: { reasons in
                await reasonProbe.record(reasons)
                return SyncEngine.SyncResult(totalFetched: 0, created: 0, updated: 0, deleted: 0)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        await engine.configureAutoSync(isEnabled: true, fallbackInterval: .seconds(5))
        gateway.triggerStoreChange()
        #expect(await clock.waitForSleeper(for: .milliseconds(20)))
        await clock.advance(by: .milliseconds(20))
        #expect(await reasonProbe.waitForRecords(1))
        await engine.configureAutoSync(isEnabled: false, fallbackInterval: .seconds(5))

        #expect(await reasonProbe.recordedReasons == [[.eventStoreChanged]])
    }

    @Test func reEnablingAutoSyncResubscribesToEventStoreChanges() async {
        let (engine, gateway, _, _, _, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        await engine.configureAutoSync(isEnabled: true, fallbackInterval: .seconds(5))
        #expect(gateway.observeStoreChangesCallCount == 1)

        await engine.configureAutoSync(isEnabled: false, fallbackInterval: .seconds(5))
        await engine.configureAutoSync(isEnabled: true, fallbackInterval: .seconds(5))
        #expect(gateway.observeStoreChangesCallCount == 2)

        await engine.configureAutoSync(isEnabled: false, fallbackInterval: .seconds(5))
    }

    @Test func configuredFallbackIntervalRunsWithoutEventDebounce() async throws {
        let reasonProbe = SyncReasonProbe()
        let clock = TestSyncEngineClock()
        let (engine, _, _, _, _, userDefaults, suiteName) = makeSyncEngine(
            debounce: .seconds(1),
            clock: clock,
            syncWorkOverride: { reasons in
                await reasonProbe.record(reasons)
                return SyncEngine.SyncResult(totalFetched: 0, created: 0, updated: 0, deleted: 0)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        await engine.configureAutoSync(
            isEnabled: true,
            fallbackInterval: .milliseconds(40)
        )
        #expect(await clock.waitForOnlySleeper(for: .milliseconds(40)))
        await clock.advance(by: .milliseconds(40))
        #expect(await reasonProbe.waitForRecords(1))
        await engine.configureAutoSync(
            isEnabled: false,
            fallbackInterval: .milliseconds(40)
        )

        let reasons = await reasonProbe.recordedReasons
        #expect(!reasons.isEmpty)
        #expect(reasons.allSatisfy { $0 == [.fallbackTimer] })
    }

    @Test func changingFallbackIntervalRestartsTimer() async throws {
        let reasonProbe = SyncReasonProbe()
        let clock = TestSyncEngineClock()
        let (engine, _, _, _, _, userDefaults, suiteName) = makeSyncEngine(
            clock: clock,
            syncWorkOverride: { reasons in
                await reasonProbe.record(reasons)
                return SyncEngine.SyncResult(totalFetched: 0, created: 0, updated: 0, deleted: 0)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        await engine.configureAutoSync(
            isEnabled: true,
            fallbackInterval: .milliseconds(500)
        )
        #expect(await clock.waitForOnlySleeper(for: .milliseconds(500)))
        await engine.configureAutoSync(
            isEnabled: true,
            fallbackInterval: .milliseconds(40)
        )
        #expect(await clock.waitForOnlySleeper(for: .milliseconds(40)))
        await clock.advance(by: .milliseconds(40))
        #expect(await reasonProbe.waitForRecords(1))
        await engine.configureAutoSync(
            isEnabled: false,
            fallbackInterval: .milliseconds(40)
        )

        let reasons = await reasonProbe.recordedReasons
        #expect(!reasons.isEmpty)
        #expect(reasons.allSatisfy { $0 == [.fallbackTimer] })
    }

    @Test func computeWindowUsesStartAndEndOfDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let now = Date(timeIntervalSince1970: 1_706_959_800) // 2024-02-03 11:30:00 UTC
        let window = SyncEngine.computeWindow(
            now: now,
            daysBack: 2,
            daysForward: 3,
            calendar: calendar
        )

        let expectedFrom = Date(timeIntervalSince1970: 1_706_745_600) // 2024-02-01 00:00:00 UTC
        let expectedTo = Date(timeIntervalSince1970: 1_707_263_999)   // 2024-02-06 23:59:59 UTC

        #expect(window.from == expectedFrom)
        #expect(window.to == expectedTo)
    }

    @Test func makeMirrorPayloadDropsAlarms() throws {
        let sourceStart = Date(timeIntervalSince1970: 1_706_959_800)
        let source = EventInfo(
            eventId: "source-id",
            calendarItemId: "item-id",
            occurrenceDate: nil,
            title: "Source",
            notes: "Notes",
            location: "Location",
            structuredLocation: nil,
            startDate: sourceStart,
            endDate: sourceStart.addingTimeInterval(3600),
            isAllDay: false,
            timeZone: TimeZone(secondsFromGMT: 0),
            availability: .busy,
            status: .confirmed,
            alarms: [AlarmInfo(absoluteDate: nil, relativeOffset: -900, structuredLocation: nil, proximity: .none)],
            url: URL(string: "https://example.com")
        )

        let mirror = SyncEngine.makeMirrorPayload(from: source)

        #expect(mirror.alarms.isEmpty)
    }

    @Test func canceledEventFiltersCanBeConfiguredIndependently() throws {
        let canceledByStatus = makeSourceEvent(
            eventId: "status-canceled",
            calendarItemId: "status-item",
            startAt: 1_737_000_000,
            title: "Weekly planning",
            status: .canceled
        )
        let canceledInRussian = makeSourceEvent(
            eventId: "russian-canceled",
            calendarItemId: "russian-item",
            startAt: 1_737_010_000,
            title: "  ОТМЕНЕНО: встреча",
            status: .confirmed
        )
        let cancelledInBritishEnglish = makeSourceEvent(
            eventId: "british-cancelled",
            calendarItemId: "british-item",
            startAt: 1_737_020_000,
            title: "cancelled weekly",
            status: .none
        )
        let canceledInAmericanEnglish = makeSourceEvent(
            eventId: "american-canceled",
            calendarItemId: "american-item",
            startAt: 1_737_030_000,
            title: "Canceled: weekly",
            status: .confirmed
        )
        let wordInTheMiddle = makeSourceEvent(
            eventId: "not-prefix",
            calendarItemId: "not-prefix-item",
            startAt: 1_737_040_000,
            title: "Weekly meeting was cancelled",
            status: .confirmed
        )

        #expect(SyncEngine.shouldExcludeFromSync(
            canceledByStatus,
            excludeCanceledEventsByStatus: true,
            useCanceledTitlePrefixFilter: false
        ))
        #expect(!SyncEngine.shouldExcludeFromSync(
            canceledInRussian,
            excludeCanceledEventsByStatus: true,
            useCanceledTitlePrefixFilter: false
        ))
        #expect(SyncEngine.shouldExcludeFromSync(
            canceledInRussian,
            excludeCanceledEventsByStatus: false,
            useCanceledTitlePrefixFilter: true
        ))
        #expect(SyncEngine.shouldExcludeFromSync(
            cancelledInBritishEnglish,
            excludeCanceledEventsByStatus: false,
            useCanceledTitlePrefixFilter: true
        ))
        #expect(SyncEngine.shouldExcludeFromSync(
            canceledInAmericanEnglish,
            excludeCanceledEventsByStatus: false,
            useCanceledTitlePrefixFilter: true
        ))
        #expect(!SyncEngine.shouldExcludeFromSync(
            wordInTheMiddle,
            excludeCanceledEventsByStatus: false,
            useCanceledTitlePrefixFilter: true
        ))
        #expect(!SyncEngine.shouldExcludeFromSync(
            canceledByStatus,
            excludeCanceledEventsByStatus: false,
            useCanceledTitlePrefixFilter: false
        ))
    }

    @Test func customCanceledTitlePrefixesReplaceDefaults() throws {
        let customPrefixEvent = makeSourceEvent(
            eventId: "custom-prefix",
            calendarItemId: "custom-prefix-item",
            startAt: 1_737_000_000,
            title: "  СНЯТО: еженедельная встреча",
            status: .confirmed
        )

        #expect(SyncEngine.shouldExcludeFromSync(
            customPrefixEvent,
            excludeCanceledEventsByStatus: false,
            useCanceledTitlePrefixFilter: true,
            canceledTitlePrefixes: ["Снято"]
        ))
        #expect(!SyncEngine.shouldExcludeFromSync(
            customPrefixEvent,
            excludeCanceledEventsByStatus: false,
            useCanceledTitlePrefixFilter: true,
            canceledTitlePrefixes: ["Cancelled"]
        ))
        #expect(!SyncEngine.shouldExcludeFromSync(
            customPrefixEvent,
            excludeCanceledEventsByStatus: false,
            useCanceledTitlePrefixFilter: true,
            canceledTitlePrefixes: []
        ))
    }

    @Test func syncNowFailsWhenCalendarsAreNotSelected() async throws {
        let updateProbe = SyncUpdateProbe()
        let (engine, gateway, _, _, _, userDefaults, suiteName) = makeSyncEngine(
            onUpdate: { update in
                await updateProbe.record(update)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        await engine.syncNow()

        let updates = await updateProbe.updates
        #expect(updates.contains { update in
            if case let .syncing(_, reasons) = update {
                return reasons == [.manual]
            }
            return false
        })
        #expect(updates.contains { update in
            if case let .failed(_, reasons, message) = update {
                return reasons == [.manual]
                    && message == "Выберите Source и Child календари."
            }
            return false
        })
        #expect(gateway.fetchEventsCallCount == 0)
    }

    @Test func syncNowFailsWhenAccessIsRevokedAndSkipsFetchEvents() async throws {
        let updateProbe = SyncUpdateProbe()
        let (engine, gateway, _, _, settings, userDefaults, suiteName) = makeSyncEngine(
            onUpdate: { update in
                await updateProbe.record(update)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        gateway.fetchCalendarsError = EventKitGatewayError.accessDenied

        await engine.syncNow()

        let updates = await updateProbe.updates
        #expect(updates.contains { update in
            if case let .syncing(_, reasons) = update {
                return reasons == [.manual]
            }
            return false
        })
        let hasAccessError = updates.contains {
            if case let .failed(_, reasons, message) = $0 {
                return reasons == [.manual] && message.contains("Нет доступа к календарям")
            }
            return false
        }
        #expect(hasAccessError)
        #expect(gateway.fetchEventsCallCount == 0)
    }

    @Test func syncNowFailsWhenSelectedSourceCalendarDisappeared() async throws {
        let updateProbe = SyncUpdateProbe()
        let (engine, gateway, _, _, settings, userDefaults, suiteName) = makeSyncEngine(
            onUpdate: { update in
                await updateProbe.record(update)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        gateway.calendarsToReturn = [
            CalendarInfo(id: "child-calendar", title: "Child", sourceTitle: "iCloud", isWritable: true)
        ]

        await engine.syncNow()

        let updates = await updateProbe.updates
        #expect(updates.contains { update in
            if case let .syncing(_, reasons) = update {
                return reasons == [.manual]
            }
            return false
        })
        #expect(updates.contains { update in
            if case let .failed(_, reasons, message) = update {
                return reasons == [.manual]
                    && message == "Source календарь недоступен."
            }
            return false
        })
        #expect(gateway.fetchEventsCallCount == 0)
    }

    @Test func createNewMirrorWhenLinkMissing() async throws {
        let updateProbe = SyncUpdateProbe()
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine(
            onUpdate: { update in
                await updateProbe.record(update)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        gateway.fetchEventsToReturn = [
            makeSourceEvent(eventId: "source-1", calendarItemId: "item-1", startAt: 1_737_000_000)
        ]

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 1)
        #expect(gateway.updateEventCallCount == 0)
        let createCallSnapshot = await MainActor.run {
            let firstCall = gateway.createEventCalls.first
            return (
                calendarId: firstCall?.calendarId,
                eventId: firstCall?.payload.eventId,
                calendarItemId: firstCall?.payload.calendarItemId,
                occurrenceDate: firstCall?.payload.occurrenceDate
            )
        }
        #expect(createCallSnapshot.calendarId == "child-calendar")
        #expect(createCallSnapshot.eventId == nil)
        #expect(createCallSnapshot.calendarItemId == nil)
        #expect(createCallSnapshot.occurrenceDate == nil)

        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.count == 1)
        #expect(links.first?.childEventId == "child-event-1")

        let completionStats = await updateProbe.completionStats
        let hasExpectedCompletion = completionStats.contains { stats in
            stats.totalFetched == 1 && stats.created == 1 && stats.updated == 0 && stats.deleted == 0
        }
        #expect(hasExpectedCompletion)
    }

    @Test func canceledSourceDoesNotCreateMirrorWhenFilterEnabled() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        settings.excludeCanceledEventsByStatus = true
        gateway.fetchEventsToReturn = [
            makeSourceEvent(
                eventId: "source-canceled",
                calendarItemId: "item-canceled",
                startAt: 1_737_000_000,
                title: "Ordinary title",
                status: .canceled
            )
        ]

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 0)
        #expect(gateway.updateEventCallCount == 0)
        #expect(gateway.deleteEventCallCount == 0)
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.isEmpty)
    }

    @Test func statusCanceledSourceIsMirroredWhenStatusFilterDisabled() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        settings.excludeCanceledEventsByStatus = false
        gateway.fetchEventsToReturn = [
            makeSourceEvent(
                eventId: "source-canceled",
                calendarItemId: "item-canceled",
                startAt: 1_737_000_000,
                title: "Weekly planning",
                status: .canceled
            )
        ]

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 1)
        #expect(gateway.deleteEventCallCount == 0)
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.count == 1)
    }

    @Test func titlePrefixSourceDoesNotCreateMirrorWhenPrefixFilterEnabled() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        settings.useCanceledTitlePrefixFilter = true
        gateway.fetchEventsToReturn = [
            makeSourceEvent(
                eventId: "source-prefix-canceled",
                calendarItemId: "item-prefix-canceled",
                startAt: 1_737_000_000,
                title: "Cancelled: weekly",
                status: .confirmed
            )
        ]

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 0)
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.isEmpty)
    }

    @Test func titlePrefixSourceIsMirroredWhenPrefixFilterDisabled() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        settings.useCanceledTitlePrefixFilter = false
        gateway.fetchEventsToReturn = [
            makeSourceEvent(
                eventId: "source-prefix-canceled",
                calendarItemId: "item-prefix-canceled",
                startAt: 1_737_000_000,
                title: "Cancelled: weekly",
                status: .confirmed
            )
        ]

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 1)
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.count == 1)
    }

    @Test func syncUsesConfiguredCanceledTitlePrefixes() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        settings.useCanceledTitlePrefixFilter = true
        settings.canceledTitlePrefixes = ["Снято"]
        gateway.fetchEventsToReturn = [
            makeSourceEvent(
                eventId: "custom-prefix-canceled",
                calendarItemId: "custom-prefix-canceled-item",
                startAt: 1_737_000_000,
                title: "Снято: weekly",
                status: .confirmed
            ),
            makeSourceEvent(
                eventId: "old-default-prefix",
                calendarItemId: "old-default-prefix-item",
                startAt: 1_737_010_000,
                title: "Cancelled: weekly",
                status: .confirmed
            ),
        ]

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 1)
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.count == 1)
        #expect(links.first?.sourceEventId == "old-default-prefix")
    }

    @Test func existingMirrorIsDeletedWhenSourceBecomesCanceled() async throws {
        let updateProbe = SyncUpdateProbe()
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine(
            onUpdate: { update in
                await updateProbe.record(update)
            }
        )
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        settings.excludeCanceledEventsByStatus = true
        let canceledSource = makeSourceEvent(
            eventId: "source-canceled",
            calendarItemId: "item-canceled",
            startAt: 1_737_000_000,
            title: "Weekly planning",
            status: .canceled
        )
        gateway.fetchEventsToReturn = [canceledSource]
        gateway.eventsById["child-existing"] = makeSourceEvent(
            eventId: "child-existing",
            calendarItemId: nil,
            startAt: 1_737_000_000
        )

        try await MainActor.run {
            _ = try linkRepo.create(
                SyncedEventLinkPayload(
                    id: UUID(),
                    sourceCalendarId: "source-calendar",
                    childCalendarId: "child-calendar",
                    sourceEventId: "source-canceled",
                    sourceCalendarItemId: "item-canceled",
                    sourceOccurrenceDate: nil,
                    sourceStartLastSeen: canceledSource.startDate,
                    sourceEndLastSeen: canceledSource.endDate,
                    childEventId: "child-existing",
                    lastSyncedAt: canceledSource.startDate,
                    lastSeenInSourceAt: canceledSource.startDate,
                    lastSyncHash: "old-hash"
                )
            )
        }

        await engine.syncNow()

        #expect(gateway.deleteEventCallCount == 1)
        #expect(gateway.deletedEventIds == ["child-existing"])
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.isEmpty)
        let completionStats = await updateProbe.completionStats
        #expect(completionStats.contains { $0.totalFetched == 1 && $0.deleted == 1 })
    }

    @Test func customTitlePrefixDeletesExistingMirror() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        settings.useCanceledTitlePrefixFilter = true
        settings.canceledTitlePrefixes = ["Снято"]
        let prefixedSource = makeSourceEvent(
            eventId: "source-prefixed",
            calendarItemId: "item-prefixed",
            startAt: 1_737_000_000,
            title: "Снято: weekly",
            status: .confirmed
        )
        gateway.fetchEventsToReturn = [prefixedSource]
        gateway.eventsById["child-existing"] = makeSourceEvent(
            eventId: "child-existing",
            calendarItemId: nil,
            startAt: 1_737_000_000
        )

        try await MainActor.run {
            _ = try linkRepo.create(
                SyncedEventLinkPayload(
                    id: UUID(),
                    sourceCalendarId: "source-calendar",
                    childCalendarId: "child-calendar",
                    sourceEventId: "source-prefixed",
                    sourceCalendarItemId: "item-prefixed",
                    sourceOccurrenceDate: nil,
                    sourceStartLastSeen: prefixedSource.startDate,
                    sourceEndLastSeen: prefixedSource.endDate,
                    childEventId: "child-existing",
                    lastSyncedAt: prefixedSource.startDate,
                    lastSeenInSourceAt: prefixedSource.startDate,
                    lastSyncHash: "old-hash"
                )
            )
        }

        await engine.syncNow()

        #expect(gateway.deleteEventCallCount == 1)
        #expect(gateway.deletedEventIds == ["child-existing"])
        #expect(gateway.createEventCallCount == 0)
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.isEmpty)
    }

    @Test func existingMirrorOutsideWindowIsDeletedWhenSourceBecomesCanceled() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        settings.excludeCanceledEventsByStatus = true
        gateway.fetchEventsToReturn = []
        let canceledSource = makeSourceEvent(
            eventId: "source-outside",
            calendarItemId: "item-outside",
            startAt: 1_900_000_000,
            title: "Weekly planning",
            status: .canceled
        )
        gateway.eventsById["source-outside"] = canceledSource
        gateway.eventsById["child-existing"] = makeSourceEvent(
            eventId: "child-existing",
            calendarItemId: nil,
            startAt: 1_737_000_000
        )

        try await MainActor.run {
            _ = try linkRepo.create(
                SyncedEventLinkPayload(
                    id: UUID(),
                    sourceCalendarId: "source-calendar",
                    childCalendarId: "child-calendar",
                    sourceEventId: "source-outside",
                    sourceCalendarItemId: "item-outside",
                    sourceOccurrenceDate: nil,
                    sourceStartLastSeen: Date(timeIntervalSince1970: 1_737_000_000),
                    sourceEndLastSeen: Date(timeIntervalSince1970: 1_737_003_600),
                    childEventId: "child-existing",
                    lastSyncedAt: Date(timeIntervalSince1970: 1_737_000_000),
                    lastSeenInSourceAt: Date(timeIntervalSince1970: 1_737_000_000),
                    lastSyncHash: "old-hash"
                )
            )
        }

        await engine.syncNow()

        #expect(gateway.deleteEventCallCount == 1)
        #expect(gateway.deletedEventIds == ["child-existing"])
        #expect(gateway.createEventCallCount == 0)
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.isEmpty)
    }

    @Test func customTitlePrefixDeletesExistingMirrorOutsideWindow() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        settings.useCanceledTitlePrefixFilter = true
        settings.canceledTitlePrefixes = ["Снято"]
        gateway.fetchEventsToReturn = []
        let prefixedSource = makeSourceEvent(
            eventId: "source-prefixed-outside",
            calendarItemId: "item-prefixed-outside",
            startAt: 1_900_000_000,
            title: "Снято: weekly",
            status: .confirmed
        )
        gateway.eventsById["source-prefixed-outside"] = prefixedSource
        gateway.eventsById["child-existing"] = makeSourceEvent(
            eventId: "child-existing",
            calendarItemId: nil,
            startAt: 1_737_000_000
        )

        try await MainActor.run {
            _ = try linkRepo.create(
                SyncedEventLinkPayload(
                    id: UUID(),
                    sourceCalendarId: "source-calendar",
                    childCalendarId: "child-calendar",
                    sourceEventId: "source-prefixed-outside",
                    sourceCalendarItemId: "item-prefixed-outside",
                    sourceOccurrenceDate: nil,
                    sourceStartLastSeen: Date(timeIntervalSince1970: 1_737_000_000),
                    sourceEndLastSeen: Date(timeIntervalSince1970: 1_737_003_600),
                    childEventId: "child-existing",
                    lastSyncedAt: Date(timeIntervalSince1970: 1_737_000_000),
                    lastSeenInSourceAt: Date(timeIntervalSince1970: 1_737_000_000),
                    lastSyncHash: "old-hash"
                )
            )
        }

        await engine.syncNow()

        #expect(gateway.deleteEventCallCount == 1)
        #expect(gateway.deletedEventIds == ["child-existing"])
        #expect(gateway.createEventCallCount == 0)
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.isEmpty)
    }

    @Test func updateExistingMirrorWhenHashChanged() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"

        let sourceEvent = makeSourceEvent(eventId: "source-1", calendarItemId: "item-1", startAt: 1_737_000_000)
        gateway.fetchEventsToReturn = [sourceEvent]
        gateway.eventsById["child-existing"] = makeSourceEvent(
            eventId: "child-existing",
            calendarItemId: nil,
            startAt: 1_737_000_000
        )

        try await MainActor.run {
            _ = try linkRepo.create(
                SyncedEventLinkPayload(
                    id: UUID(),
                    sourceCalendarId: "source-calendar",
                    childCalendarId: "child-calendar",
                    sourceEventId: "source-1",
                    sourceCalendarItemId: "item-1",
                    sourceOccurrenceDate: nil,
                    sourceStartLastSeen: sourceEvent.startDate,
                    sourceEndLastSeen: sourceEvent.endDate,
                    childEventId: "child-existing",
                    lastSyncedAt: sourceEvent.startDate,
                    lastSeenInSourceAt: sourceEvent.startDate,
                    lastSyncHash: "stale-hash"
                )
            )
        }

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 0)
        #expect(gateway.updateEventCallCount == 1)
        let firstUpdatedEventId = await MainActor.run {
            gateway.updateEventCalls.first?.eventId
        }
        #expect(firstUpdatedEventId == "child-existing")

        let expectedHash = SyncEngine.hashKeyFields(for: SyncEngine.makeMirrorPayload(from: sourceEvent))
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.first?.lastSyncHash == expectedHash)
    }

    @Test func recreateMirrorWhenChildWasDeletedManually() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"

        let sourceEvent = makeSourceEvent(eventId: "source-1", calendarItemId: "item-1", startAt: 1_737_000_000)
        gateway.fetchEventsToReturn = [sourceEvent]

        try await MainActor.run {
            _ = try linkRepo.create(
                SyncedEventLinkPayload(
                    id: UUID(),
                    sourceCalendarId: "source-calendar",
                    childCalendarId: "child-calendar",
                    sourceEventId: "source-1",
                    sourceCalendarItemId: "item-1",
                    sourceOccurrenceDate: nil,
                    sourceStartLastSeen: sourceEvent.startDate,
                    sourceEndLastSeen: sourceEvent.endDate,
                    childEventId: "child-missing",
                    lastSyncedAt: sourceEvent.startDate,
                    lastSeenInSourceAt: sourceEvent.startDate,
                    lastSyncHash: SyncEngine.hashKeyFields(for: SyncEngine.makeMirrorPayload(from: sourceEvent))
                )
            )
        }

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 1)
        #expect(gateway.updateEventCallCount == 0)
        #expect(gateway.deleteEventCallCount == 0)

        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.first?.childEventId == "child-event-1")
    }

    @Test func sourceRemovedDeletesChildAndLink() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        gateway.fetchEventsToReturn = []
        gateway.eventsById["child-to-delete"] = makeSourceEvent(
            eventId: "child-to-delete",
            calendarItemId: nil,
            startAt: 1_737_000_000
        )

        try await MainActor.run {
            _ = try linkRepo.create(
                SyncedEventLinkPayload(
                    id: UUID(),
                    sourceCalendarId: "source-calendar",
                    childCalendarId: "child-calendar",
                    sourceEventId: "source-deleted",
                    sourceCalendarItemId: "item-deleted",
                    sourceOccurrenceDate: nil,
                    sourceStartLastSeen: Date(timeIntervalSince1970: 1_737_000_000),
                    sourceEndLastSeen: Date(timeIntervalSince1970: 1_737_003_600),
                    childEventId: "child-to-delete",
                    lastSyncedAt: Date(timeIntervalSince1970: 1_737_000_000),
                    lastSeenInSourceAt: Date(timeIntervalSince1970: 1_737_000_000),
                    lastSyncHash: "hash"
                )
            )
        }

        await engine.syncNow()

        #expect(gateway.deleteEventCallCount == 1)
        #expect(gateway.deletedEventIds.contains("child-to-delete"))
        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.isEmpty)
    }

    @Test func sourceMovedOutsideWindowUpdatesAndDoesNotDeleteChild() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        gateway.fetchEventsToReturn = []
        gateway.eventsById["child-existing"] = makeSourceEvent(
            eventId: "child-existing",
            calendarItemId: nil,
            startAt: 1_737_000_000
        )
        gateway.eventsById["source-moved"] = makeSourceEvent(
            eventId: "source-moved",
            calendarItemId: "item-moved",
            startAt: 1_800_000_000
        )

        try await MainActor.run {
            _ = try linkRepo.create(
                SyncedEventLinkPayload(
                    id: UUID(),
                    sourceCalendarId: "source-calendar",
                    childCalendarId: "child-calendar",
                    sourceEventId: "source-moved",
                    sourceCalendarItemId: "item-moved",
                    sourceOccurrenceDate: nil,
                    sourceStartLastSeen: Date(timeIntervalSince1970: 1_737_000_000),
                    sourceEndLastSeen: Date(timeIntervalSince1970: 1_737_003_600),
                    childEventId: "child-existing",
                    lastSyncedAt: Date(timeIntervalSince1970: 1_737_000_000),
                    lastSeenInSourceAt: Date(timeIntervalSince1970: 1_737_000_000),
                    lastSyncHash: "stale-hash"
                )
            )
        }

        await engine.syncNow()

        #expect(gateway.updateEventCallCount == 1)
        #expect(gateway.deleteEventCallCount == 0)

        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.count == 1)
        #expect(links.first?.childEventId == "child-existing")
    }

    @Test func recurringOccurrencesCreateSeparateSingleChildEvents() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        gateway.configureRecurringScenario()

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 3)
        #expect(gateway.updateEventCallCount == 0)
        #expect(gateway.deleteEventCallCount == 0)

        let occurrenceDatesInLinks = try await MainActor.run {
            try linkRepo.fetchAll().compactMap(\.sourceOccurrenceDate)
        }
        #expect(occurrenceDatesInLinks.count == 3)
        #expect(Set(occurrenceDatesInLinks).count == 3)

        let createdPayloads = await MainActor.run {
            gateway.createEventCalls.map(\.payload)
        }
        #expect(createdPayloads.count == 3)
        #expect(createdPayloads.allSatisfy { $0.occurrenceDate == nil })
        #expect(createdPayloads.allSatisfy { $0.calendarItemId == nil })
    }

    @Test func recurringWithoutOccurrenceDateStillCreatesSeparateChildEvents() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        gateway.configureRecurringScenario(includeOccurrenceDate: false)

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 3)
        #expect(gateway.updateEventCallCount == 0)

        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.count == 3)
        #expect(Set(links.compactMap(\.sourceStartLastSeen)).count == 3)
        #expect(Set(links.compactMap(\.sourceEventId)).count == 1)
    }

    @Test func recurringOccurrenceDateCreatesSeparateChildEventsWhenRecurringFlagIsFalse() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"
        gateway.configureRecurringScenario(includeOccurrenceDate: true, isRecurringFlag: false)

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 3)
        #expect(gateway.updateEventCallCount == 0)

        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.count == 3)
        #expect(Set(links.compactMap(\.sourceOccurrenceDate)).count == 3)
    }

    @Test func recurringLinksInWindowAreNotReprocessedBySourceIdPass() async throws {
        let (engine, gateway, linkRepo, _, settings, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        settings.sourceCalendarId = "source-calendar"
        settings.childCalendarId = "child-calendar"

        gateway.configureRecurringScenario()
        gateway.eventsById["series-event-id"] = makeSourceEvent(
            eventId: "series-event-id",
            calendarItemId: "series-calendar-item-id",
            isRecurring: true,
            startAt: 1_900_000_000
        )

        await engine.syncNow()

        #expect(gateway.createEventCallCount == 3)
        #expect(gateway.updateEventCallCount == 0)

        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.count == 3)
        #expect(Set(links.compactMap(\.sourceOccurrenceDate)).count == 3)
    }

    @Test func resetSyncDeletesManagedChildEventsAndClearsLinks() async throws {
        let (engine, gateway, linkRepo, _, _, userDefaults, suiteName) = makeSyncEngine()
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        try await MainActor.run {
            _ = try linkRepo.create(
                SyncedEventLinkPayload(
                    id: UUID(),
                    sourceCalendarId: "source-calendar",
                    childCalendarId: "child-calendar",
                    sourceEventId: "source-1",
                    sourceCalendarItemId: "item-1",
                    sourceOccurrenceDate: nil,
                    sourceStartLastSeen: Date(timeIntervalSince1970: 1_737_000_000),
                    sourceEndLastSeen: Date(timeIntervalSince1970: 1_737_003_600),
                    childEventId: "child-a",
                    lastSyncedAt: Date(timeIntervalSince1970: 1_737_000_000),
                    lastSeenInSourceAt: Date(timeIntervalSince1970: 1_737_000_000),
                    lastSyncHash: "hash-a"
                )
            )
            _ = try linkRepo.create(
                SyncedEventLinkPayload(
                    id: UUID(),
                    sourceCalendarId: "source-calendar",
                    childCalendarId: "child-calendar",
                    sourceEventId: "source-2",
                    sourceCalendarItemId: "item-2",
                    sourceOccurrenceDate: nil,
                    sourceStartLastSeen: Date(timeIntervalSince1970: 1_737_010_000),
                    sourceEndLastSeen: Date(timeIntervalSince1970: 1_737_013_600),
                    childEventId: "child-b",
                    lastSyncedAt: Date(timeIntervalSince1970: 1_737_010_000),
                    lastSeenInSourceAt: Date(timeIntervalSince1970: 1_737_010_000),
                    lastSyncHash: "hash-b"
                )
            )
        }

        await engine.resetSync()

        #expect(gateway.deleteEventCallCount == 2)
        #expect(Set(gateway.deletedEventIds) == Set(["child-a", "child-b"]))

        let links = try await MainActor.run { try linkRepo.fetchAll() }
        #expect(links.isEmpty)
    }
}

private actor SyncRunProbe {
    private(set) var runs = 0
    private(set) var currentConcurrentRuns = 0
    private(set) var maxConcurrentRuns = 0

    func beginRun() -> Int {
        runs += 1
        currentConcurrentRuns += 1
        maxConcurrentRuns = max(maxConcurrentRuns, currentConcurrentRuns)
        return runs
    }

    func finishRun() {
        currentConcurrentRuns = max(0, currentConcurrentRuns - 1)
    }

    func waitForRuns(_ expectedCount: Int) async -> Bool {
        for _ in 0..<1_000 {
            if runs >= expectedCount {
                return true
            }
            await Task.yield()
        }
        return false
    }
}

private actor SyncUpdateProbe {
    private(set) var updates: [SyncEngineUpdate] = []

    struct CompletionStats {
        let totalFetched: Int
        let created: Int
        let updated: Int
        let deleted: Int
    }

    func record(_ update: SyncEngineUpdate) {
        updates.append(update)
    }

    var completionStats: [CompletionStats] {
        updates.compactMap { update in
            if case let .completed(_, _, totalFetched, created, updated, deleted) = update {
                return CompletionStats(totalFetched: totalFetched, created: created, updated: updated, deleted: deleted)
            }
            return nil
        }
    }
}

private actor SyncReasonProbe {
    private(set) var recordedReasons: [Set<SyncReason>] = []

    func record(_ reasons: Set<SyncReason>) {
        recordedReasons.append(reasons)
    }

    func waitForRecords(_ expectedCount: Int) async -> Bool {
        for _ in 0..<1_000 {
            if recordedReasons.count >= expectedCount {
                return true
            }
            await Task.yield()
        }
        return false
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let waitingContinuations = continuations
        continuations.removeAll()
        waitingContinuations.forEach { $0.resume() }
    }
}

private actor TestSyncEngineClock: SyncEngineClock {
    private struct Sleeper {
        let duration: Duration
        let deadline: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private var currentTime = Duration.zero
    private var sleepers: [UUID: Sleeper] = [:]

    func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                sleepers[id] = Sleeper(
                    duration: duration,
                    deadline: currentTime + duration,
                    continuation: continuation
                )
            }
        } onCancel: {
            Task {
                await self.cancelSleep(id: id)
            }
        }
    }

    func advance(by duration: Duration) {
        currentTime += duration
        let readyIDs = sleepers.compactMap { id, sleeper in
            sleeper.deadline <= currentTime ? id : nil
        }
        let readyContinuations = readyIDs.compactMap { sleepers.removeValue(forKey: $0)?.continuation }
        readyContinuations.forEach { $0.resume() }
    }

    func waitForSleeper(for duration: Duration) async -> Bool {
        await waitUntil { sleepers.values.contains(where: { $0.duration == duration }) }
    }

    func waitForOnlySleeper(for duration: Duration) async -> Bool {
        await waitUntil {
            sleepers.count == 1 && sleepers.values.first?.duration == duration
        }
    }

    func waitForSleeperCount(_ expectedCount: Int) async -> Bool {
        await waitUntil { sleepers.count == expectedCount }
    }

    private func cancelSleep(id: UUID) {
        sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if condition() {
                return true
            }
            await Task.yield()
        }
        return false
    }
}

private func makeSyncEngine(
    debounce: Duration = .seconds(2),
    clock: any SyncEngineClock = ContinuousSyncEngineClock(),
    eventStoreChangeSuppressionInterval: TimeInterval = 2,
    onUpdate: SyncEngine.UpdateHandler? = nil,
    syncWorkOverride: SyncEngine.SyncWork? = nil
) -> (SyncEngine, FakeEventKitGateway, LinkRepository, ErrorRepository, UserDefaultsSettingsStore, UserDefaults, String) {
    let persistence = PersistenceController(inMemory: true)
    let context = persistence.container.viewContext
    let linkRepo = LinkRepository(context: context)
    let errorRepo = ErrorRepository(context: context)
    let gateway = FakeEventKitGateway()
    gateway.calendarsToReturn = [
        CalendarInfo(id: "source-calendar", title: "Source", sourceTitle: "iCloud", isWritable: true),
        CalendarInfo(id: "child-calendar", title: "Child", sourceTitle: "iCloud", isWritable: true),
    ]

    let suiteName = "CalSyncTests.SyncEngine.\(UUID().uuidString)"
    guard let userDefaults = UserDefaults(suiteName: suiteName) else {
        fatalError("Failed to create UserDefaults suite \(suiteName)")
    }
    userDefaults.removePersistentDomain(forName: suiteName)
    let settings = UserDefaultsSettingsStore(userDefaults: userDefaults)

    let engine = SyncEngine(
        gateway: gateway,
        linkRepo: linkRepo,
        errorRepo: errorRepo,
        settings: settings,
        clock: clock,
        debounceDuration: debounce,
        eventStoreChangeSuppressionInterval: eventStoreChangeSuppressionInterval,
        onUpdate: onUpdate,
        syncWorkOverride: syncWorkOverride
    )

    return (engine, gateway, linkRepo, errorRepo, settings, userDefaults, suiteName)
}

private func drainScheduledTasks() async {
    for _ in 0..<20 {
        await Task.yield()
    }
}

private func makeSourceEvent(
    eventId: String?,
    calendarItemId: String?,
    isRecurring: Bool = false,
    startAt timestamp: TimeInterval,
    title: String? = nil,
    status: EventStatus = .confirmed
) -> EventInfo {
    let startDate = Date(timeIntervalSince1970: timestamp)
    return EventInfo(
        eventId: eventId,
        calendarItemId: calendarItemId,
        occurrenceDate: nil,
        isRecurring: isRecurring,
        title: title ?? "Title \(eventId ?? "none")",
        notes: "Notes",
        location: "Location",
        structuredLocation: nil,
        startDate: startDate,
        endDate: startDate.addingTimeInterval(3600),
        isAllDay: false,
        timeZone: TimeZone(secondsFromGMT: 0),
        availability: .busy,
        status: status,
        alarms: [],
        url: URL(string: "https://example.com/\(eventId ?? "none")")
    )
}
