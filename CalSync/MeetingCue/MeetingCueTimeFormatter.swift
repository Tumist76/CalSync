//
//  MeetingCueTimeFormatter.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import Foundation

nonisolated enum MeetingCueTimeFormatter {
    static func countdownString(_ value: TimeInterval) -> String {
        let totalSeconds = max(0, Int(ceil(value)))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        let secondsText = seconds < 10 ? "0\(seconds)" : "\(seconds)"
        return "\(minutes):\(secondsText)"
    }

    static func string(_ value: TimeInterval) -> String {
        let tenths = max(0, Int((value * 10).rounded()))
        let minutes = tenths / 600
        let seconds = (tenths / 10) % 60
        let fraction = tenths % 10
        let secondsText = seconds < 10 ? "0\(seconds)" : "\(seconds)"
        return "\(minutes):\(secondsText).\(fraction)"
    }

    static func accessibleString(_ value: TimeInterval) -> String {
        let tenths = max(0, Int((value * 10).rounded()))
        return "\(tenths / 600) мин. \((tenths / 10) % 60),\(tenths % 10) сек."
    }
}
