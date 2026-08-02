//
//  SystemMeetingCueAudioPicker.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import AppKit
import AVFoundation
import Foundation
import UniformTypeIdentifiers

@MainActor
final class SystemMeetingCueAudioPicker: MeetingCueAudioPicking {
    private enum PickerError: LocalizedError {
        case invalidDuration

        var errorDescription: String? {
            "Не удалось определить длительность выбранного аудио."
        }
    }

    func pickAudio() async throws -> (
        bookmarkData: Data,
        displayName: String,
        duration: TimeInterval
    )? {
        let panel = NSOpenPanel()
        panel.title = "Выберите мелодию"
        panel.prompt = "Выбрать"
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        let didAccessResource = url.startAccessingSecurityScopedResource()
        defer {
            if didAccessResource {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else {
            throw PickerError.invalidDuration
        }

        return (
            bookmarkData: try SecurityScopedBookmark.makeReadOnly(for: url),
            displayName: url.deletingPathExtension().lastPathComponent,
            duration: duration
        )
    }
}
