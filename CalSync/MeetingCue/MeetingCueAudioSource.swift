//
//  MeetingCueAudioSource.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import Foundation

nonisolated enum MeetingCueAudioSource: Equatable, Sendable {
    case securityScopedBookmark(Data)
}
