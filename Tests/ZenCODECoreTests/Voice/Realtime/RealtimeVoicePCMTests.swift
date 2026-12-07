//
//  RealtimeVoicePCMTests.swift
//  ZenCODECoreTests
//
//  The PCM conversions of live voice: Float32 and PCM16 little-endian, with
//  clamping, and the accumulation of captured samples into 100 ms blocks.
//

import Foundation
import Testing
import ZenCODERuntime

@Suite("Realtime voice PCM")
struct RealtimeVoicePCMTests {
    @Test("A block is 100 ms at 24 kHz")
    func aBlockIs100MillisecondsAt24Kilohertz() {
        #expect(RealtimeVoicePCM.sampleRate == 24_000)
        #expect(RealtimeVoicePCM.blockSampleCount == 2_400)
        #expect(RealtimeVoicePCM.blockSampleCount * 1_000 / RealtimeVoicePCM.sampleRate == 100)
    }

    @Test("Float samples are encoded as signed 16-bit little-endian")
    func floatSamplesAreEncodedAsSigned16BitLittleEndian() {
        let data = RealtimeVoicePCM.pcm16(from: [0, 1, -1, 0.5])
        // 0, 32767 (0x7FFF), -32768 (0x8000), 16384 (0x4000).
        #expect(Array(data) == [0x00, 0x00, 0xFF, 0x7F, 0x00, 0x80, 0x00, 0x40])
        #expect(RealtimeVoicePCM.pcm16(from: []).isEmpty)
    }

    @Test("Out-of-range samples are clamped and NaN is silence")
    func outOfRangeSamplesAreClampedAndNaNIsSilence() {
        let data = RealtimeVoicePCM.pcm16(
            from: [2, -2, .infinity, -.infinity, .nan, 1.0001]
        )
        #expect(Array(data) == [
            0xFF, 0x7F, 0x00, 0x80, 0xFF, 0x7F, 0x00, 0x80, 0x00, 0x00, 0xFF, 0x7F
        ])
    }

    @Test("PCM16 little-endian is decoded to Float samples")
    func pcm16LittleEndianIsDecodedToFloatSamples() {
        // 0, -32768, 32767, 256 (the low byte comes first).
        let samples = RealtimeVoicePCM.floatSamples(
            from: Data([0x00, 0x00, 0x00, 0x80, 0xFF, 0x7F, 0x00, 0x01])
        )
        #expect(samples == [0, -1, 32_767 / 32_768, 0.0078125])
        #expect(RealtimeVoicePCM.floatSamples(from: Data()).isEmpty)
    }

    @Test("A final odd byte is discarded")
    func aFinalOddByteIsDiscarded() {
        #expect(RealtimeVoicePCM.floatSamples(from: Data([0x00, 0x40, 0x7F])) == [0.5])
        #expect(RealtimeVoicePCM.floatSamples(from: Data([0x7F])).isEmpty)
    }

    @Test("A slice of data is decoded from its own start")
    func aSliceOfDataIsDecodedFromItsOwnStart() {
        let data = Data([0x12, 0x34, 0x00, 0x40, 0x00, 0xC0])
        let slice = data[2...]
        #expect(slice.startIndex == 2)
        #expect(RealtimeVoicePCM.floatSamples(from: slice) == [0.5, -0.5])
    }

    @Test("Samples survive a round trip within one quantization step")
    func samplesSurviveARoundTripWithinOneQuantizationStep() {
        let samples = (0..<1_000).map { Float(sin(Double($0) * 0.05)) * 0.9 }
        let decoded = RealtimeVoicePCM.floatSamples(from: RealtimeVoicePCM.pcm16(from: samples))
        #expect(decoded.count == samples.count)
        let largestError = zip(samples, decoded).map { abs($0 - $1) }.max() ?? 0
        #expect(largestError <= 1 / 32_768)
    }

    @Test("Every 16-bit value survives decoding and encoding unchanged")
    func every16BitValueSurvivesDecodingAndEncodingUnchanged() {
        var bytes = [UInt8]()
        for value in 0...UInt16.max {
            bytes.append(UInt8(truncatingIfNeeded: value))
            bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        }
        let data = Data(bytes)
        let samples = RealtimeVoicePCM.floatSamples(from: data)
        #expect(samples.count == 65_536)
        #expect(samples.first == 0)
        #expect(RealtimeVoicePCM.pcm16(from: samples) == data)
    }

    @Test("Blocks of 2,400 samples are delivered and the remainder is held back")
    func blocksOf2400SamplesAreDeliveredAndTheRemainderIsHeldBack() {
        var accumulator = RealtimeVoicePCM.BlockAccumulator()
        #expect(accumulator.blockSampleCount == 2_400)
        let samples = (0..<9_700).map { Float($0 % 100) / 100 }

        let beforeFirstBlock = accumulator.append(Array(samples[0..<1_000]))
        #expect(beforeFirstBlock.isEmpty)
        #expect(accumulator.pendingSampleCount == 1_000)

        let first = accumulator.append(Array(samples[1_000..<3_500]))
        #expect(first.count == 1)
        #expect(first[0].count == 2_400 * 2)
        #expect(first[0] == RealtimeVoicePCM.pcm16(from: Array(samples[0..<2_400])))
        #expect(accumulator.pendingSampleCount == 1_100)

        let more = accumulator.append(Array(samples[3_500..<9_700]))
        #expect(more.count == 3)
        #expect(more[0] == RealtimeVoicePCM.pcm16(from: Array(samples[2_400..<4_800])))
        #expect(more[1] == RealtimeVoicePCM.pcm16(from: Array(samples[4_800..<7_200])))
        #expect(more[2] == RealtimeVoicePCM.pcm16(from: Array(samples[7_200..<9_600])))
        #expect(accumulator.pendingSampleCount == 100)
    }

    @Test("A single append can complete several blocks and an exact block leaves nothing")
    func aSingleAppendCanCompleteSeveralBlocksAndAnExactBlockLeavesNothing() {
        var accumulator = RealtimeVoicePCM.BlockAccumulator()
        let twoBlocks = accumulator.append([Float](repeating: 0.25, count: 4_800))
        #expect(twoBlocks.count == 2)
        #expect(accumulator.pendingSampleCount == 0)
        let oneBlock = accumulator.append([Float](repeating: 0.25, count: 2_400))
        #expect(oneBlock.count == 1)
        #expect(accumulator.pendingSampleCount == 0)
        let none = accumulator.append([])
        #expect(none.isEmpty)
    }

    @Test("Resetting drops the held-back samples")
    func resettingDropsTheHeldBackSamples() {
        var accumulator = RealtimeVoicePCM.BlockAccumulator()
        let beforeReset = accumulator.append([Float](repeating: 0.5, count: 2_000))
        #expect(beforeReset.isEmpty)
        accumulator.reset()
        #expect(accumulator.pendingSampleCount == 0)
        // Without the dropped samples, 500 more do not complete a block.
        let afterReset = accumulator.append([Float](repeating: 0.5, count: 500))
        #expect(afterReset.isEmpty)
        #expect(accumulator.pendingSampleCount == 500)
    }

    @Test("A custom block size is honored and never below one sample")
    func aCustomBlockSizeIsHonoredAndNeverBelowOneSample() {
        var small = RealtimeVoicePCM.BlockAccumulator(blockSampleCount: 3)
        let blocks = small.append([0, 0.5, 1, -1])
        #expect(blocks.count == 1)
        // 0, 16384 (0x4000) and 1 clamped to 32767 (0x7FFF).
        #expect(Array(blocks[0]) == [0x00, 0x00, 0x00, 0x40, 0xFF, 0x7F])
        #expect(small.pendingSampleCount == 1)

        let degenerate = RealtimeVoicePCM.BlockAccumulator(blockSampleCount: 0)
        #expect(degenerate.blockSampleCount == 1)
    }

    @Test("Playback chunks cut in the middle of a sample keep the next samples aligned")
    func playbackChunksCutInASampleStayAligned() {
        var decoder = RealtimeVoicePCM.PlaybackDecoder()
        // 16384 (0x4000) and -16384 (0xC000), cut after the first low byte
        // and inside the second sample.
        let first = decoder.samples(from: Data([0x00]))
        let second = decoder.samples(from: Data([0x40, 0x00]))
        let third = decoder.samples(from: Data([0xC0]))

        #expect(first.isEmpty)
        #expect(second == [0.5])
        #expect(third == [-0.5])

        // The byte held back at the end of a turn is dropped.
        let dangling = decoder.samples(from: Data([0x00, 0x40, 0x7F]))
        #expect(dangling == [0.5])
        decoder.reset()
        #expect(decoder.samples(from: Data([0x00, 0xC0])) == [-0.5])
    }
}
