//
//  MeetingCueWaveformLoader.swift
//  CalSync
//
//  Created by Codex on 24.07.2026.
//

import AVFoundation
import CoreMedia
import Foundation

actor MeetingCueWaveformLoader: MeetingCueWaveformLoading {
    func loadSamples(
        for source: MeetingCueAudioSource,
        sampleCount: Int
    ) async throws -> [Float] {
        guard sampleCount > 0 else {
            return []
        }

        let resource = try MeetingCueAudioResource(source: source)
        defer { resource.stopAccessing() }

        let asset = AVURLAsset(url: resource.url)
        let duration = try await asset.load(.duration).seconds
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard duration.isFinite, duration > 0, let track = tracks.first else {
            throw MeetingCueAudioError.missingAudioTrack
        }

        do {
            return try decodedSamples(
                asset: asset,
                track: track,
                duration: duration,
                sampleCount: sampleCount
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return try packetEnvelopeSamples(
                asset: asset,
                track: track,
                duration: duration,
                sampleCount: sampleCount
            )
        }
    }

    private func decodedSamples(
        asset: AVAsset,
        track: AVAssetTrack,
        duration: TimeInterval,
        sampleCount: Int
    ) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(
            audioTracks: [track],
            audioSettings: nil
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw MeetingCueAudioError.waveformReadFailed
        }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? MeetingCueAudioError.waveformReadFailed
        }

        var samples = [Float](repeating: 0, count: sampleCount)
        while let sampleBuffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard
                let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer),
                CMSampleBufferGetNumSamples(sampleBuffer) > 0,
                let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
                let formatPointer = CMAudioFormatDescriptionGetStreamBasicDescription(
                    formatDescription
                )
            else {
                continue
            }

            let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
            let presentationTime = CMSampleBufferGetPresentationTimeStamp(
                sampleBuffer
            ).seconds
            let bufferDuration = resolvedDuration(of: sampleBuffer)
            try enumerateFrameAmplitudes(
                from: blockBuffer,
                byteCount: CMBlockBufferGetDataLength(blockBuffer),
                frameCount: frameCount,
                format: formatPointer.pointee
            ) { frameIndex, amplitude in
                let progress = Double(frameIndex) / Double(frameCount)
                let frameTime = presentationTime + bufferDuration * progress
                let bin = binIndex(
                    time: frameTime,
                    duration: duration,
                    sampleCount: sampleCount
                )
                samples[bin] = max(samples[bin], amplitude)
            }
        }

        guard reader.status != .failed else {
            throw reader.error ?? MeetingCueAudioError.waveformReadFailed
        }
        return normalized(samples)
    }

    private func packetEnvelopeSamples(
        asset: AVAsset,
        track: AVAssetTrack,
        duration: TimeInterval,
        sampleCount: Int
    ) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw MeetingCueAudioError.waveformReadFailed
        }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? MeetingCueAudioError.waveformReadFailed
        }

        var samples = [Float](repeating: 0, count: sampleCount)
        while let sampleBuffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                continue
            }
            let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            let bin = binIndex(
                time: presentationTime,
                duration: duration,
                sampleCount: sampleCount
            )
            samples[bin] = max(
                samples[bin],
                Float(CMBlockBufferGetDataLength(blockBuffer))
            )
        }

        guard reader.status != .failed else {
            throw reader.error ?? MeetingCueAudioError.waveformReadFailed
        }
        return normalized(samples)
    }

    private func enumerateFrameAmplitudes(
        from blockBuffer: CMBlockBuffer,
        byteCount: Int,
        frameCount: Int,
        format: AudioStreamBasicDescription,
        _ body: (Int, Float) -> Void
    ) throws {
        let channelCount = max(1, Int(format.mChannelsPerFrame))
        let isNonInterleaved = (
            format.mFormatFlags & kAudioFormatFlagIsNonInterleaved
        ) != 0
        let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0

        if isFloat, format.mBitsPerChannel == 32 {
            let values: [Float] = try decodedValues(
                from: blockBuffer,
                byteCount: byteCount,
                initialValue: 0
            )
            enumeratePeakAmplitudes(
                values: values,
                frameCount: frameCount,
                channelCount: channelCount,
                isNonInterleaved: isNonInterleaved,
                normalize: { abs($0) },
                body
            )
            return
        }

        if !isFloat, format.mBitsPerChannel == 16 {
            let values: [Int16] = try decodedValues(
                from: blockBuffer,
                byteCount: byteCount,
                initialValue: 0
            )
            enumeratePeakAmplitudes(
                values: values,
                frameCount: frameCount,
                channelCount: channelCount,
                isNonInterleaved: isNonInterleaved,
                normalize: { abs(Float($0) / Float(Int16.max)) },
                body
            )
            return
        }

        throw MeetingCueAudioError.waveformReadFailed
    }

    private func decodedValues<Value>(
        from blockBuffer: CMBlockBuffer,
        byteCount: Int,
        initialValue: Value
    ) throws -> [Value] {
        let valueStride = MemoryLayout<Value>.stride
        guard
            byteCount > 0,
            byteCount.isMultiple(of: valueStride)
        else {
            throw MeetingCueAudioError.waveformReadFailed
        }

        var values = [Value](
            repeating: initialValue,
            count: byteCount / valueStride
        )
        let status = try values.withUnsafeMutableBytes { bytes in
            guard
                byteCount <= bytes.count,
                let destination = bytes.baseAddress
            else {
                throw MeetingCueAudioError.waveformReadFailed
            }
            return CMBlockBufferCopyDataBytes(
                blockBuffer,
                atOffset: 0,
                dataLength: byteCount,
                destination: destination
            )
        }
        guard status == kCMBlockBufferNoErr else {
            throw MeetingCueAudioError.waveformReadFailed
        }
        return values
    }

    private func enumeratePeakAmplitudes<Value>(
        values: [Value],
        frameCount: Int,
        channelCount: Int,
        isNonInterleaved: Bool,
        normalize: (Value) -> Float,
        _ body: (Int, Float) -> Void
    ) {
        for frameIndex in 0..<frameCount {
            var peak = Float.zero
            for channelIndex in 0..<channelCount {
                let valueIndex = isNonInterleaved
                    ? channelIndex * frameCount + frameIndex
                    : frameIndex * channelCount + channelIndex
                guard valueIndex < values.count else {
                    continue
                }
                peak = max(peak, normalize(values[valueIndex]))
            }
            body(frameIndex, peak)
        }
    }

    private func resolvedDuration(of sampleBuffer: CMSampleBuffer) -> TimeInterval {
        let duration = CMSampleBufferGetDuration(sampleBuffer).seconds
        return duration.isFinite && duration > 0 ? duration : 0
    }

    private func binIndex(
        time: TimeInterval,
        duration: TimeInterval,
        sampleCount: Int
    ) -> Int {
        min(
            sampleCount - 1,
            max(0, Int(time / duration * Double(sampleCount)))
        )
    }

    private func normalized(_ samples: [Float]) -> [Float] {
        let peak = samples.max() ?? 0
        guard peak > 0 else {
            return samples
        }
        return samples.map { sqrt($0 / peak) }
    }
}
