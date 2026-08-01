//
//  MeetingCueAudioPicking.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import Foundation

@MainActor
protocol MeetingCueAudioPicking: AnyObject, Sendable {
    func pickAudio() async throws -> (
        bookmarkData: Data,
        displayName: String,
        duration: TimeInterval
    )?
}
