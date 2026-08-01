//
//  MeetingCueAudioResource.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import Foundation

nonisolated struct MeetingCueAudioResource: Sendable {
    let url: URL

    init(source: MeetingCueAudioSource) throws {
        switch source {
        case .securityScopedBookmark(let bookmarkData):
            var isStale = false
            let resolvedURL = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            guard !isStale else {
                throw MeetingCueAudioError.bookmarkStale
            }
            guard resolvedURL.startAccessingSecurityScopedResource() else {
                throw MeetingCueAudioError.bookmarkAccessDenied
            }
            url = resolvedURL
        }
    }

    func stopAccessing() {
        url.stopAccessingSecurityScopedResource()
    }
}
