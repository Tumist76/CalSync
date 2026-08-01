//
//  SettingsStore.swift
//  CalSync
//
//  Created by Codex on 09.02.2026.
//

import Foundation

nonisolated protocol SettingsStore: AnyObject, Sendable {
    var sourceCalendarId: String? { get set }
    var childCalendarId: String? { get set }
    var daysBack: Int { get set }
    var daysForward: Int { get set }
    var excludeCanceledEventsByStatus: Bool { get set }
    var useCanceledTitlePrefixFilter: Bool { get set }
    var canceledTitlePrefixes: [String] { get set }
    var isAutoSyncEnabled: Bool { get set }
    var autoSyncIntervalMinutes: Int { get set }
    var isMeetingCueEnabled: Bool { get set }
    var meetingCueAudioSettings: MeetingCueAudioSettings? { get set }
    var meetingCueApplicationSelection: MeetingCueApplicationSelection? { get set }
}

nonisolated final class UserDefaultsSettingsStore: SettingsStore, @unchecked Sendable {
    static let defaultDaysBack = 30
    static let defaultDaysForward = 90
    static let defaultExcludeCanceledEventsByStatus = false
    static let defaultUseCanceledTitlePrefixFilter = false
    static let defaultCanceledTitlePrefixes = CanceledTitlePrefixRules.defaultPrefixes
    static let defaultIsAutoSyncEnabled = true
    static let defaultAutoSyncIntervalMinutes = 15
    static let defaultIsMeetingCueEnabled = true
    static let autoSyncIntervalMinutesRange = 1...1_440

    private enum Key {
        static let sourceCalendarId = "settings.sourceCalendarId"
        static let childCalendarId = "settings.childCalendarId"
        static let daysBack = "settings.daysBack"
        static let daysForward = "settings.daysForward"
        static let excludeCanceledEvents = "settings.excludeCanceledEvents"
        static let useCanceledTitlePrefixFilter = "settings.useCanceledTitlePrefixFilter"
        static let canceledTitlePrefixes = "settings.canceledTitlePrefixes"
        static let isAutoSyncEnabled = "settings.autoSyncEnabled"
        static let autoSyncIntervalMinutes = "settings.autoSyncIntervalMinutes"
        static let meetingCueAudioBookmark = "settings.meetingCue.audioBookmark"
        static let meetingCueAudioDisplayName = "settings.meetingCue.audioDisplayName"
        static let meetingCueAudioAssetDuration = "settings.meetingCue.audioAssetDuration"
        static let meetingCueAudioClipStart = "settings.meetingCue.audioClipStart"
        static let meetingCueAudioClipEnd = "settings.meetingCue.audioClipEnd"
        static let meetingCueAudioVolume = "settings.meetingCue.audioVolume"
        static let meetingCueApplicationBookmark =
            "settings.meetingCue.applicationBookmark"
        static let meetingCueApplicationBundleIdentifier =
            "settings.meetingCue.applicationBundleIdentifier"
        static let meetingCueApplicationDisplayName =
            "settings.meetingCue.applicationDisplayName"
        static let isMeetingCueEnabled = "settings.meetingCue.enabled"
    }

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        if userDefaults.object(forKey: Key.useCanceledTitlePrefixFilter) == nil {
            let prefixFilterValue = userDefaults.object(forKey: Key.excludeCanceledEvents) == nil
                ? Self.defaultUseCanceledTitlePrefixFilter
                : userDefaults.bool(forKey: Key.excludeCanceledEvents)
            userDefaults.set(prefixFilterValue, forKey: Key.useCanceledTitlePrefixFilter)
        }
    }

    var sourceCalendarId: String? {
        get { userDefaults.string(forKey: Key.sourceCalendarId) }
        set { setOptionalString(newValue, forKey: Key.sourceCalendarId) }
    }

    var childCalendarId: String? {
        get { userDefaults.string(forKey: Key.childCalendarId) }
        set { setOptionalString(newValue, forKey: Key.childCalendarId) }
    }

    var daysBack: Int {
        get {
            if userDefaults.object(forKey: Key.daysBack) == nil {
                return Self.defaultDaysBack
            }
            return userDefaults.integer(forKey: Key.daysBack)
        }
        set { userDefaults.set(newValue, forKey: Key.daysBack) }
    }

    var daysForward: Int {
        get {
            if userDefaults.object(forKey: Key.daysForward) == nil {
                return Self.defaultDaysForward
            }
            return userDefaults.integer(forKey: Key.daysForward)
        }
        set { userDefaults.set(newValue, forKey: Key.daysForward) }
    }

    var excludeCanceledEventsByStatus: Bool {
        get {
            if userDefaults.object(forKey: Key.excludeCanceledEvents) == nil {
                return Self.defaultExcludeCanceledEventsByStatus
            }
            return userDefaults.bool(forKey: Key.excludeCanceledEvents)
        }
        set { userDefaults.set(newValue, forKey: Key.excludeCanceledEvents) }
    }

    var useCanceledTitlePrefixFilter: Bool {
        get { userDefaults.bool(forKey: Key.useCanceledTitlePrefixFilter) }
        set { userDefaults.set(newValue, forKey: Key.useCanceledTitlePrefixFilter) }
    }

    var canceledTitlePrefixes: [String] {
        get {
            guard let storedPrefixes = userDefaults.stringArray(forKey: Key.canceledTitlePrefixes) else {
                return Self.defaultCanceledTitlePrefixes
            }
            return CanceledTitlePrefixRules.normalized(storedPrefixes)
        }
        set {
            userDefaults.set(
                CanceledTitlePrefixRules.normalized(newValue),
                forKey: Key.canceledTitlePrefixes
            )
        }
    }

    var isAutoSyncEnabled: Bool {
        get {
            if userDefaults.object(forKey: Key.isAutoSyncEnabled) == nil {
                return Self.defaultIsAutoSyncEnabled
            }
            return userDefaults.bool(forKey: Key.isAutoSyncEnabled)
        }
        set { userDefaults.set(newValue, forKey: Key.isAutoSyncEnabled) }
    }

    var autoSyncIntervalMinutes: Int {
        get {
            guard userDefaults.object(forKey: Key.autoSyncIntervalMinutes) != nil else {
                return Self.defaultAutoSyncIntervalMinutes
            }
            return Self.clampAutoSyncIntervalMinutes(
                userDefaults.integer(forKey: Key.autoSyncIntervalMinutes)
            )
        }
        set {
            userDefaults.set(
                Self.clampAutoSyncIntervalMinutes(newValue),
                forKey: Key.autoSyncIntervalMinutes
            )
        }
    }

    var meetingCueAudioSettings: MeetingCueAudioSettings? {
        get {
            guard
                let bookmarkData = userDefaults.data(
                    forKey: Key.meetingCueAudioBookmark
                ),
                let displayName = nonEmptyString(
                    forKey: Key.meetingCueAudioDisplayName
                ),
                userDefaults.object(forKey: Key.meetingCueAudioAssetDuration) != nil,
                userDefaults.object(forKey: Key.meetingCueAudioClipStart) != nil,
                userDefaults.object(forKey: Key.meetingCueAudioClipEnd) != nil
            else {
                return nil
            }

            return MeetingCueAudioSettings(
                source: .securityScopedBookmark(bookmarkData),
                displayName: displayName,
                assetDuration: userDefaults.double(forKey: Key.meetingCueAudioAssetDuration),
                clipStart: userDefaults.double(forKey: Key.meetingCueAudioClipStart),
                clipEnd: userDefaults.double(forKey: Key.meetingCueAudioClipEnd),
                volume: storedMeetingCueVolume
            )
        }
        set {
            guard let newValue else {
                userDefaults.removeObject(forKey: Key.meetingCueAudioBookmark)
                userDefaults.removeObject(forKey: Key.meetingCueAudioDisplayName)
                userDefaults.removeObject(forKey: Key.meetingCueAudioAssetDuration)
                userDefaults.removeObject(forKey: Key.meetingCueAudioClipStart)
                userDefaults.removeObject(forKey: Key.meetingCueAudioClipEnd)
                userDefaults.removeObject(forKey: Key.meetingCueAudioVolume)
                return
            }
            switch newValue.source {
            case .securityScopedBookmark(let bookmarkData):
                userDefaults.set(
                    bookmarkData,
                    forKey: Key.meetingCueAudioBookmark
                )
            }
            userDefaults.set(newValue.displayName, forKey: Key.meetingCueAudioDisplayName)
            userDefaults.set(newValue.assetDuration, forKey: Key.meetingCueAudioAssetDuration)
            userDefaults.set(newValue.clipStart, forKey: Key.meetingCueAudioClipStart)
            userDefaults.set(newValue.clipEnd, forKey: Key.meetingCueAudioClipEnd)
            userDefaults.set(newValue.volume, forKey: Key.meetingCueAudioVolume)
        }
    }

    var isMeetingCueEnabled: Bool {
        get {
            guard userDefaults.object(forKey: Key.isMeetingCueEnabled) != nil else {
                return Self.defaultIsMeetingCueEnabled
            }
            return userDefaults.bool(forKey: Key.isMeetingCueEnabled)
        }
        set { userDefaults.set(newValue, forKey: Key.isMeetingCueEnabled) }
    }

    var meetingCueApplicationSelection: MeetingCueApplicationSelection? {
        get {
            guard
                let bookmarkData = userDefaults.data(
                    forKey: Key.meetingCueApplicationBookmark
                ),
                let bundleIdentifier = nonEmptyString(
                    forKey: Key.meetingCueApplicationBundleIdentifier
                ),
                let displayName = nonEmptyString(
                    forKey: Key.meetingCueApplicationDisplayName
                )
            else {
                return nil
            }
            return MeetingCueApplicationSelection(
                bookmarkData: bookmarkData,
                bundleIdentifier: bundleIdentifier,
                displayName: displayName
            )
        }
        set {
            guard let newValue else {
                userDefaults.removeObject(forKey: Key.meetingCueApplicationBookmark)
                userDefaults.removeObject(
                    forKey: Key.meetingCueApplicationBundleIdentifier
                )
                userDefaults.removeObject(
                    forKey: Key.meetingCueApplicationDisplayName
                )
                return
            }
            userDefaults.set(
                newValue.bookmarkData,
                forKey: Key.meetingCueApplicationBookmark
            )
            userDefaults.set(
                newValue.bundleIdentifier,
                forKey: Key.meetingCueApplicationBundleIdentifier
            )
            userDefaults.set(
                newValue.displayName,
                forKey: Key.meetingCueApplicationDisplayName
            )
        }
    }

    static func clampAutoSyncIntervalMinutes(_ value: Int) -> Int {
        min(
            max(value, autoSyncIntervalMinutesRange.lowerBound),
            autoSyncIntervalMinutesRange.upperBound
        )
    }

    private func setOptionalString(_ value: String?, forKey key: String) {
        guard let value else {
            userDefaults.removeObject(forKey: key)
            return
        }
        userDefaults.set(value, forKey: key)
    }

    private func nonEmptyString(forKey key: String) -> String? {
        guard
            let value = userDefaults.string(forKey: key)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty
        else {
            return nil
        }
        return value
    }

    private var storedMeetingCueVolume: Float {
        guard userDefaults.object(forKey: Key.meetingCueAudioVolume) != nil else {
            return MeetingCueAudioSettings.defaultVolume
        }
        return userDefaults.float(forKey: Key.meetingCueAudioVolume)
    }
}
