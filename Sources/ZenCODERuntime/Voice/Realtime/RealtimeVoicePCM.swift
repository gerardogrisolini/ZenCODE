//
//  RealtimeVoicePCM.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

/// The audio format of live voice: mono 24 kHz signed 16-bit PCM,
/// little-endian, converted from and to the Float32 samples of the audio
/// device.
package enum RealtimeVoicePCM {
    package static let sampleRate = 24_000
    /// Samples in one captured block: 100 ms at 24 kHz.
    package static let blockSampleCount = 2_400

    /// Encodes Float32 samples (nominally -1...1) as PCM16 little-endian.
    /// Out-of-range samples are clamped to the 16-bit range, so 1 becomes
    /// 32767; NaN becomes silence. PCM16 decoded by `floatSamples(from:)` and
    /// encoded again gives the same bytes.
    package static func pcm16(from samples: [Float]) -> Data {
        var bytes = [UInt8](repeating: 0, count: samples.count * 2)
        for (index, sample) in samples.enumerated() {
            let value = UInt16(bitPattern: int16(from: sample))
            bytes[index * 2] = UInt8(truncatingIfNeeded: value)
            bytes[index * 2 + 1] = UInt8(truncatingIfNeeded: value >> 8)
        }
        return Data(bytes)
    }

    /// Decodes PCM16 little-endian into Float32 samples in -1...1. A final
    /// odd byte is not a whole sample and is dropped.
    package static func floatSamples(from pcm16: Data) -> [Float] {
        let count = pcm16.count / 2
        guard count > 0 else {
            return []
        }
        return pcm16.withUnsafeBytes { bytes in
            (0..<count).map { index in
                let value = UInt16(bytes[index * 2]) | UInt16(bytes[index * 2 + 1]) << 8
                return Float(Int16(bitPattern: value)) / 32_768
            }
        }
    }

    /// Decodes the playback chunks of a turn, which the provider may cut in
    /// the middle of a sample: an odd last byte is decoded with the next
    /// chunk, so the samples after it stay aligned.
    package struct PlaybackDecoder: Sendable, Equatable {
        private var aligner = VoiceAudioStreamProcess.EvenByteAligner()

        package init() {}

        /// The whole samples of `pcm16`, after the byte held back.
        package mutating func samples(from pcm16: Data) -> [Float] {
            guard let aligned = aligner.push(pcm16) else {
                return []
            }
            return RealtimeVoicePCM.floatSamples(from: aligned)
        }

        /// Drops the byte held back, at the end of a turn or when the queued
        /// playback is dropped.
        package mutating func reset() {
            aligner = VoiceAudioStreamProcess.EvenByteAligner()
        }
    }

    private static func int16(from sample: Float) -> Int16 {
        guard !sample.isNaN else {
            return 0
        }
        let scaled = (sample * 32_768).rounded()
        return Int16(min(max(scaled, -32_768), 32_767))
    }

    /// Collects captured samples into whole blocks, holding back the
    /// remainder until the next samples complete another block.
    package struct BlockAccumulator: Sendable, Equatable {
        package let blockSampleCount: Int
        private var pending: [Float] = []

        package init(blockSampleCount: Int = RealtimeVoicePCM.blockSampleCount) {
            self.blockSampleCount = max(1, blockSampleCount)
        }

        /// Samples held back, fewer than a whole block.
        package var pendingSampleCount: Int {
            pending.count
        }

        /// Adds `samples` and returns every block they complete, encoded as
        /// PCM16 little-endian, in order.
        package mutating func append(_ samples: [Float]) -> [Data] {
            pending.append(contentsOf: samples)
            let blockCount = pending.count / blockSampleCount
            guard blockCount > 0 else {
                return []
            }
            let blocks = (0..<blockCount).map { index in
                RealtimeVoicePCM.pcm16(
                    from: Array(pending[index * blockSampleCount..<(index + 1) * blockSampleCount])
                )
            }
            pending.removeFirst(blockCount * blockSampleCount)
            return blocks
        }

        /// Drops the samples held back.
        package mutating func reset() {
            pending.removeAll(keepingCapacity: true)
        }
    }
}
