//
//  MeetingCueAudioConfigurationView.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import SwiftUI

struct MeetingCueAudioConfigurationView: View {
    @EnvironmentObject private var viewModel: MeetingCueExperimentViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: InterfaceMetrics.sectionSpacing) {
            HStack(spacing: InterfaceMetrics.controlSpacing) {
                let displayName =
                    viewModel.audioSettings?.displayName ?? "Аудио не выбрано"
                Label(displayName, systemImage: "music.note")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(displayName)
                    .accessibilityValue(displayName)
                Spacer()
                Button(
                    viewModel.audioSettings == nil
                        ? "Выбрать…"
                        : "Изменить…"
                ) {
                    Task {
                        await viewModel.chooseAudio()
                    }
                }
                .disabled(viewModel.isChoosingAudio)
            }

            Divider()

            if let audioSettings = viewModel.audioSettings {
                HStack(spacing: InterfaceMetrics.controlSpacing) {
                    Label("Громкость", systemImage: "speaker.wave.2")
                        .frame(width: 112, alignment: .leading)
                    Slider(value: volumeBinding, in: 0...1, step: 0.05)
                        .accessibilityValue(
                            "\(Int(audioSettings.volume * 100)) процентов"
                        )
                    Text("\(Int(audioSettings.volume * 100))%")
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }

                Divider()

                MeetingCueWaveformEditor(
                    settings: audioSettings,
                    samples: viewModel.waveformSamples,
                    isLoading: viewModel.isLoadingWaveform,
                    onStartChange: viewModel.setClipStart,
                    onEndChange: viewModel.setClipEnd
                )

                HStack(spacing: InterfaceMetrics.controlSpacing) {
                    if viewModel.isPreviewing {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Test Team Meeting is playing")
                    }
                    Text(
                        "Длительность \(MeetingCueTimeFormatter.string(audioSettings.clipDuration))"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    Text(
                        "Максимум \(MeetingCueTimeFormatter.string(MeetingCueAudioSettings.maximumClipDuration))"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    Spacer()
                    Button(
                        viewModel.isPreviewing
                            ? "Остановить"
                            : MeetingCueExperimentViewModel.previewMeetingTitle,
                        systemImage: viewModel.isPreviewing
                            ? "stop.fill"
                            : "play.fill",
                        action: viewModel.togglePreview
                    )
                    .disabled(viewModel.isRuntimeCueActive)
                    .help(
                        viewModel.isRuntimeCueActive
                            ? "Test Team Meeting is unavailable during an active meeting cue"
                            : "Проиграть выбранный фрагмент и проверить status bar"
                    )
                }
            } else {
                Text("Выберите аудиофайл для сигнала перед встречей.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: InterfaceMetrics.controlSpacing) {
                Label("После сигнала", systemImage: "app")
                    .frame(width: 112, alignment: .leading)
                Text(
                    viewModel.applicationSelection?.displayName
                        ?? "Не открывать приложение"
                )
                .lineLimit(1)
                .truncationMode(.middle)
                .help(
                    viewModel.applicationSelection?.displayName
                        ?? "После сигнала приложение не откроется"
                )
                Spacer()
                if viewModel.applicationSelection != nil {
                    Button(
                        "Сбросить",
                        action: viewModel.clearApplicationSelection
                    )
                }
                Button(
                    viewModel.applicationSelection == nil
                        ? "Выбрать…"
                        : "Изменить…"
                ) {
                    Task {
                        await viewModel.chooseApplication()
                    }
                }
                .disabled(viewModel.isChoosingApplication)
            }

            if let errorMessage = viewModel.visibleErrorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }

    private var volumeBinding: Binding<Float> {
        Binding(
            get: {
                viewModel.audioSettings?.volume
                    ?? MeetingCueAudioSettings.defaultVolume
            },
            set: viewModel.setVolume
        )
    }
}
