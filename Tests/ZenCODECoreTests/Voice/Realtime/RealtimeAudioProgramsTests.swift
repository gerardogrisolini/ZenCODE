//
//  RealtimeAudioProgramsTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ZenCODERuntime

@Suite("Realtime audio programs")
struct RealtimeAudioProgramsTests {
    private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    @discardableResult
    private func stub(_ name: String, in directory: URL, executable: Bool = true) throws -> String {
        let file = directory.appendingPathComponent(name)
        try Data("#!/bin/sh\n".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: file.path
        )
        return file.path
    }

    @Test("PulseAudio takes precedence and uses the exact PCM arguments")
    func pulseAudioPreferred() throws {
        try withTemporaryDirectory { directory in
            let parec = try stub("parec", in: directory)
            let pacat = try stub("pacat", in: directory)
            try stub("arecord", in: directory)
            try stub("aplay", in: directory)

            let programs = try RealtimeAudioPrograms.resolve(
                isWSL: false, hasWSLgAudio: false, searchDirectories: [directory.path]
            ).get()
            #expect(programs.description == "PulseAudio")
            #expect(programs.capture.executable == parec)
            #expect(programs.capture.arguments == [
                "--raw", "--format=s16le", "--rate=24000", "--channels=1",
                "--latency-msec=40", "--client-name=ZenCODE"
            ])
            #expect(programs.playback.executable == pacat)
            #expect(programs.playback.arguments == [
                "--playback", "--raw", "--format=s16le", "--rate=24000",
                "--channels=1", "--client-name=ZenCODE"
            ])
        }
    }

    @Test("Native Linux falls back to ALSA when PulseAudio is incomplete")
    func alsaFallback() throws {
        try withTemporaryDirectory { directory in
            try stub("parec", in: directory)
            let arecord = try stub("arecord", in: directory)
            let aplay = try stub("aplay", in: directory)

            let programs = try RealtimeAudioPrograms.resolve(
                isWSL: false, hasWSLgAudio: false, searchDirectories: [directory.path]
            ).get()
            #expect(programs.description == "ALSA")
            #expect(programs.capture.executable == arecord)
            #expect(programs.capture.arguments == ["-q", "-t", "raw", "-f", "S16_LE", "-r", "24000", "-c", "1"])
            #expect(programs.playback.executable == aplay)
            #expect(programs.playback.arguments == ["-q", "-t", "raw", "-f", "S16_LE", "-r", "24000", "-c", "1", "-"])
        }
    }

    @Test("WSL requires WSLg before selecting programs and never falls back to ALSA")
    func wslRequirements() throws {
        try withTemporaryDirectory { directory in
            try stub("arecord", in: directory)
            try stub("aplay", in: directory)
            let missingPulse = RealtimeAudioPrograms.resolve(
                isWSL: true, hasWSLgAudio: true, searchDirectories: [directory.path]
            )
            #expect(missingPulse == .failure(.missingPulseAudio))

            try stub("parec", in: directory)
            try stub("pacat", in: directory)
            let missingWSLg = RealtimeAudioPrograms.resolve(
                isWSL: true, hasWSLgAudio: false, searchDirectories: [directory.path]
            )
            #expect(missingWSLg == .failure(.missingWSLgAudio))
            let programs = try RealtimeAudioPrograms.resolve(
                isWSL: true, hasWSLgAudio: true, searchDirectories: [directory.path]
            ).get()
            #expect(programs.description == "PulseAudio")
        }
    }

    @Test("Each missing configuration has its exact diagnostic")
    func errorMessages() throws {
        try withTemporaryDirectory { directory in
            let linux = RealtimeAudioPrograms.resolve(
                isWSL: false, hasWSLgAudio: false, searchDirectories: [directory.path]
            )
            #expect(linux == .failure(.missingAudioPrograms))
            #expect(RealtimeAudioProgramsError.missingWSLgAudio.message == "ZenCODE: live voice needs the WSLg audio server (Windows 11). This model still answers typed prompts.\n")
            #expect(RealtimeAudioProgramsError.missingPulseAudio.message == "ZenCODE: live voice needs parec and pacat: run sudo apt install pulseaudio-utils.\n")
            #expect(RealtimeAudioProgramsError.missingAudioPrograms.message == "ZenCODE: live voice needs parec and pacat (pulseaudio-utils) or arecord and aplay (alsa-utils). Install one with your package manager.\n")
        }
    }

    @Test("Each program uses the first executable in directory order")
    func directoryOrderAndNonExecutableFiles() throws {
        try withTemporaryDirectory { directory in
            let first = directory.appendingPathComponent("first", isDirectory: true)
            let second = directory.appendingPathComponent("second", isDirectory: true)
            try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
            try stub("parec", in: first, executable: false)
            let firstPacat = try stub("pacat", in: first)
            let secondParec = try stub("parec", in: second)
            let secondPacat = try stub("pacat", in: second)

            let programs = try RealtimeAudioPrograms.resolve(
                isWSL: false, hasWSLgAudio: false, searchDirectories: [first.path, second.path]
            ).get()
            #expect(programs.capture.executable == secondParec)
            #expect(programs.playback.executable == firstPacat)

            let reversed = try RealtimeAudioPrograms.resolve(
                isWSL: false, hasWSLgAudio: false, searchDirectories: [second.path, first.path]
            ).get()
            #expect(reversed.playback.executable == secondPacat)

            try FileManager.default.removeItem(atPath: secondParec)
            #expect(RealtimeAudioPrograms.resolve(
                isWSL: false, hasWSLgAudio: false, searchDirectories: [first.path, second.path]
            ) == .failure(.missingAudioPrograms))
        }
    }
}
