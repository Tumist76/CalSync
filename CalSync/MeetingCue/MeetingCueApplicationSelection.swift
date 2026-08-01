//
//  MeetingCueApplicationSelection.swift
//  CalSync
//
//  Created by Codex on 26.07.2026.
//

import Foundation

nonisolated struct MeetingCueApplicationSelection: Equatable, Sendable {
    let bookmarkData: Data
    let bundleIdentifier: String
    let displayName: String
}

@MainActor
protocol MeetingCueApplicationPicking: AnyObject, Sendable {
    func pickApplication() async throws -> MeetingCueApplicationSelection?
}

@MainActor
protocol MeetingCueApplicationLaunching: AnyObject, Sendable {
    func launch(_ selection: MeetingCueApplicationSelection) async throws
}

nonisolated enum MeetingCueApplicationError: LocalizedError {
    case invalidApplication
    case bookmarkStale
    case bookmarkAccessDenied

    var errorDescription: String? {
        switch self {
        case .invalidApplication:
            return "Выбранный объект не является приложением macOS."
        case .bookmarkStale:
            return "Доступ к выбранному приложению устарел. Выберите его заново."
        case .bookmarkAccessDenied:
            return "CalSync не удалось открыть выбранное приложение."
        }
    }
}
