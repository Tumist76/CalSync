//
//  SystemMeetingCueApplicationPicker.swift
//  CalSync
//
//  Created by Codex on 26.07.2026.
//

import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class SystemMeetingCueApplicationPicker: MeetingCueApplicationPicking {
    func pickApplication() async throws -> MeetingCueApplicationSelection? {
        let panel = NSOpenPanel()
        panel.title = "Выберите приложение"
        panel.prompt = "Выбрать"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        let didAccessResource = url.startAccessingSecurityScopedResource()
        defer {
            if didAccessResource {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard
            let bundle = Bundle(url: url),
            let bundleIdentifier = bundle.bundleIdentifier,
            !bundleIdentifier.isEmpty
        else {
            throw MeetingCueApplicationError.invalidApplication
        }

        return MeetingCueApplicationSelection(
            bookmarkData: try SecurityScopedBookmark.makeReadOnly(for: url),
            bundleIdentifier: bundleIdentifier,
            displayName: Self.displayName(for: bundle, at: url)
        )
    }

    private static func displayName(for bundle: Bundle, at url: URL) -> String {
        let displayName = bundle.object(
            forInfoDictionaryKey: "CFBundleDisplayName"
        ) as? String
        let bundleName = bundle.object(
            forInfoDictionaryKey: "CFBundleName"
        ) as? String
        return [displayName, bundleName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
            ?? url.deletingPathExtension().lastPathComponent
    }
}
