import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// ALSA capture for one hold. The live VAD program only prints closed segments:
/// killing it at key-up would lose the last words. Instead, stop the recorder
/// first and pass the completed PCM wave to the installed file recognizer.
/// The wave is an unlinked file on Linux shared memory; even a crash leaves
/// no pathname or recording behind.
final class SherpaHeldRecording: Sendable {
    let recorder: VoiceModeProcess
    private let handle: FileHandle
    private let wave: URL

    init(recorder: URL) throws {
        var template = Array("/dev/shm/zen-voice-XXXXXX".utf8CString)
        let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard template.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) == 0 else {
            throw POSIXError(.EIO)
        }
        wave = URL(fileURLWithPath: "/proc/\(ProcessInfo.processInfo.processIdentifier)/fd/\(fd)")
        try handle.write(contentsOf: Data(repeating: 0, count: 44))
        self.recorder = try VoiceModeProcess(executable: recorder,
            arguments: ["-q", "-t", "raw", "-f", "S16_LE", "-r", "16000", "-c", "1"], standardOutput: handle)
    }

    static func pcmHeader(bytes: UInt32) -> Data {
        var data = Data()
        func tag(_ text: String) { data.append(contentsOf: text.utf8) }
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        tag("RIFF"); number(bytes + 36); tag("WAVEfmt "); number(UInt32(16))
        number(UInt16(1)); number(UInt16(1)); number(UInt32(16_000)); number(UInt32(32_000))
        number(UInt16(2)); number(UInt16(16)); tag("data"); number(bytes)
        return data
    }

    func finish(paths: SherpaOnnxTranscriptionPaths) async throws -> String {
        // The child opens the anonymous file through this process's fd.
        defer { withExtendedLifetime(handle) {} }
        await recorder.terminateAndWait()
        try Task.checkCancellation()
        let length = try handle.seekToEnd()
        guard length > 44 else { return "" }
        guard let bytes = UInt32(exactly: length - 44), bytes <= UInt32.max - 36 else { throw POSIXError(.EFBIG) }
        // arecord cannot know the length when it writes a header to stdout.
        // Add the true RIFF lengths now so the decoder sees the entire hold.
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Self.pcmHeader(bytes: bytes))
        let result = try await SherpaOnnxProgramRunner.run(paths.program,
            arguments: SherpaOnnxFileTranscriber.recognizerArguments(for: paths, wave: wave))
        guard result.status == 0 else { throw SherpaOnnxTranscriptionError.recognitionFailed(result.failureReason) }
        return SherpaOnnxFileTranscriber.transcript(fromOutput: String(decoding: result.standardOutput, as: UTF8.self))
    }
}
