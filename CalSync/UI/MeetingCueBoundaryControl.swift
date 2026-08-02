//
//  MeetingCueBoundaryControl.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import SwiftUI

struct MeetingCueBoundaryControl: View {
    let title: String
    let value: TimeInterval
    let range: ClosedRange<TimeInterval>
    let onChange: (TimeInterval) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .foregroundStyle(.secondary)
            Button {
                onChange(value - MeetingCueAudioSettings.clipSelectionStep)
            } label: {
                Image(systemName: "minus")
            }
            .buttonStyle(.borderless)
            .disabled(value <= range.lowerBound)
            .accessibilityLabel("Уменьшить \(title.lowercased()) фрагмента")

            Text(MeetingCueTimeFormatter.string(value))
                .monospacedDigit()
                .frame(minWidth: 52)
                .accessibilityLabel("\(title) фрагмента")
                .accessibilityValue(MeetingCueTimeFormatter.accessibleString(value))

            Button {
                onChange(value + MeetingCueAudioSettings.clipSelectionStep)
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .disabled(value >= range.upperBound)
            .accessibilityLabel("Увеличить \(title.lowercased()) фрагмента")
        }
    }
}
