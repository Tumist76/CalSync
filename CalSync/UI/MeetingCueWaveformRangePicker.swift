//
//  MeetingCueWaveformRangePicker.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import SwiftUI

struct MeetingCueWaveformRangePicker: View {
    private static let placeholderSamples = [Float](repeating: 0.22, count: 80)

    private enum ActiveHandle {
        case start
        case end
    }

    let samples: [Float]
    let duration: TimeInterval
    let selectionStart: TimeInterval
    let selectionEnd: TimeInterval
    let onStartChange: (TimeInterval) -> Void
    let onEndChange: (TimeInterval) -> Void

    @State private var trackWidth: CGFloat = 1
    @State private var activeHandle: ActiveHandle?

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(
                Path(roundedRect: bounds, cornerRadius: InterfaceMetrics.innerRadius),
                with: .color(Color.primary.opacity(0.035))
            )

            let startX = xPosition(for: selectionStart, width: size.width)
            let endX = xPosition(for: selectionEnd, width: size.width)
            let selectedRect = CGRect(
                x: startX,
                y: 0,
                width: max(0, endX - startX),
                height: size.height
            )
            context.fill(
                Path(selectedRect),
                with: .color(Color.accentColor.opacity(0.1))
            )

            let renderedSamples = samples.isEmpty
                ? Self.placeholderSamples
                : samples
            let step = size.width / CGFloat(max(renderedSamples.count, 1))
            for (index, sample) in renderedSamples.enumerated() {
                let x = (CGFloat(index) + 0.5) * step
                let barHeight = max(2, CGFloat(sample) * (size.height - 18))
                let barRect = CGRect(
                    x: x - max(0.5, step * 0.24),
                    y: (size.height - barHeight) / 2,
                    width: max(1, step * 0.48),
                    height: barHeight
                )
                let isSelected = x >= startX && x <= endX
                context.fill(
                    Path(roundedRect: barRect, cornerRadius: 1),
                    with: .color(
                        isSelected
                            ? Color.accentColor
                            : Color.secondary.opacity(0.3)
                    )
                )
            }

            drawHandle(in: &context, x: startX, height: size.height)
            drawHandle(in: &context, x: endX, height: size.height)
        }
        .frame(height: 82)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            trackWidth = max(width, 1)
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    updateSelection(at: value.location.x)
                }
                .onEnded { _ in
                    activeHandle = nil
                }
        )
        .accessibilityHidden(true)
    }

    private func drawHandle(
        in context: inout GraphicsContext,
        x: CGFloat,
        height: CGFloat
    ) {
        var line = Path()
        line.move(to: CGPoint(x: x, y: 4))
        line.addLine(to: CGPoint(x: x, y: height - 4))
        context.stroke(line, with: .color(Color.accentColor), lineWidth: 2)
        let handle = CGRect(x: x - 5, y: height / 2 - 11, width: 10, height: 22)
        context.fill(
            Path(roundedRect: handle, cornerRadius: 5),
            with: .color(Color.accentColor)
        )
    }

    private func updateSelection(at locationX: CGFloat) {
        guard duration > 0 else {
            return
        }
        let clampedX = min(max(locationX, 0), trackWidth)
        let rawTime = TimeInterval(clampedX / trackWidth) * duration
        let time = (
            rawTime / MeetingCueAudioSettings.clipSelectionStep
        ).rounded() * MeetingCueAudioSettings.clipSelectionStep

        if activeHandle == nil {
            let startX = xPosition(for: selectionStart, width: trackWidth)
            let endX = xPosition(for: selectionEnd, width: trackWidth)
            activeHandle = abs(clampedX - startX) <= abs(clampedX - endX)
                ? .start
                : .end
        }

        switch activeHandle {
        case .start:
            onStartChange(time)
        case .end:
            onEndChange(time)
        case nil:
            break
        }
    }

    private func xPosition(
        for time: TimeInterval,
        width: CGFloat
    ) -> CGFloat {
        guard duration > 0 else {
            return 0
        }
        return width * CGFloat(min(max(time / duration, 0), 1))
    }
}
