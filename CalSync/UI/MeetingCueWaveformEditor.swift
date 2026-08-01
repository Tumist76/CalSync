//
//  MeetingCueWaveformEditor.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import SwiftUI

struct MeetingCueWaveformEditor: View {
    let settings: MeetingCueAudioSettings
    let samples: [Float]
    let isLoading: Bool
    let onStartChange: (TimeInterval) -> Void
    let onEndChange: (TimeInterval) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: InterfaceMetrics.controlSpacing) {
            HStack(alignment: .firstTextBaseline) {
                Label("Фрагмент", systemImage: "waveform")
                    .font(.subheadline)
                    .bold()
                Spacer()
                Text(
                    "\(MeetingCueTimeFormatter.string(settings.clipStart)) → \(MeetingCueTimeFormatter.string(settings.clipEnd))"
                )
                .monospacedDigit()
                Text(
                    "T−\(MeetingCueTimeFormatter.countdownString(countdownDuration))"
                )
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            MeetingCueWaveformRangePicker(
                samples: samples,
                duration: settings.assetDuration,
                selectionStart: settings.clipStart,
                selectionEnd: settings.clipEnd,
                onStartChange: onStartChange,
                onEndChange: onEndChange
            )
            .overlay {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .padding(8)
                        .background(.regularMaterial, in: Circle())
                        .accessibilityLabel("Загрузка формы аудиодорожки")
                }
            }

            HStack {
                MeetingCueBoundaryControl(
                    title: "Начало",
                    value: settings.clipStart,
                    range: settings.clipStartRange,
                    onChange: onStartChange
                )
                Spacer()
                MeetingCueBoundaryControl(
                    title: "Конец",
                    value: settings.clipEnd,
                    range: settings.clipEndRange,
                    onChange: onEndChange
                )
            }
        }
    }

    private var countdownDuration: TimeInterval {
        MeetingCueTiming.countdownDuration(for: settings.clipDuration)
    }
}
