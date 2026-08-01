//
//  SystemMeetingCueApplicationLauncher.swift
//  CalSync
//
//  Created by Codex on 26.07.2026.
//

import AppKit
import Foundation

@MainActor
final class SystemMeetingCueApplicationLauncher: MeetingCueApplicationLaunching {
    func launch(_ selection: MeetingCueApplicationSelection) async throws {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: selection.bookmarkData,
            options: [.withSecurityScope, .withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        guard !isStale else {
            throw MeetingCueApplicationError.bookmarkStale
        }
        guard url.startAccessingSecurityScopedResource() else {
            throw MeetingCueApplicationError.bookmarkAccessDenied
        }
        defer {
            url.stopAccessingSecurityScopedResource()
        }
        guard
            Bundle(url: url)?.bundleIdentifier == selection.bundleIdentifier
        else {
            throw MeetingCueApplicationError.invalidApplication
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.openApplication(
            at: url,
            configuration: configuration
        )
    }
}
