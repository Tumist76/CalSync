//
//  MeetingCueWaveformLoading.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import Foundation

nonisolated protocol MeetingCueWaveformLoading: Sendable {
    func loadSamples(
        for source: MeetingCueAudioSource,
        sampleCount: Int
    ) async throws -> [Float]
}
