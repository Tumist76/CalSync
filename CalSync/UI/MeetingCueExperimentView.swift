//
//  MeetingCueExperimentView.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import SwiftUI

struct MeetingCueExperimentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var viewModel: MeetingCueExperimentViewModel
    @State private var isExpanded = false

    var body: some View {
        SettingsCard {
            HStack(spacing: InterfaceMetrics.controlSpacing) {
                Button(action: toggleExpansion) {
                    HStack(spacing: InterfaceMetrics.controlSpacing) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                        Label(
                            "Сигнал перед встречей",
                            systemImage: "bell.and.waves.left.and.right"
                        )
                        .font(.headline)
                        Spacer()
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityValue(isExpanded ? "Развёрнуто" : "Свёрнуто")

                Toggle("Включить сигнал перед встречей", isOn: $viewModel.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .help(
                        viewModel.isEnabled
                            ? "Автоматический сигнал включён"
                            : "Автоматический сигнал выключен"
                    )
            }

            if isExpanded {
                MeetingCueAudioConfigurationView()
                    .transition(.opacity)
            }
        }
        .onChange(of: isExpanded) { _, isExpanded in
            if !isExpanded {
                viewModel.stopPreview()
            }
        }
        .onDisappear {
            viewModel.stopPreview()
        }
    }

    private func toggleExpansion() {
        if reduceMotion {
            isExpanded.toggle()
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                isExpanded.toggle()
            }
        }
    }
}
