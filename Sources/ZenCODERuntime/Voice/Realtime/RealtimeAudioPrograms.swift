//
//  RealtimeAudioPrograms.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

/// External capture and playback programs for live voice.
package struct RealtimeAudioPrograms: Sendable, Equatable {
    package struct Program: Sendable, Equatable {
        package let executable: String
        package let arguments: [String]

        package init(executable: String, arguments: [String]) {
            self.executable = executable
            self.arguments = arguments
        }
    }

    package let capture: Program
    package let playback: Program
    package let description: String

    package init(capture: Program, playback: Program, description: String) {
        self.capture = capture
        self.playback = playback
        self.description = description
    }

    package static func resolve(
        isWSL: Bool,
        hasWSLgAudio: Bool,
        searchDirectories: [String] = ["/usr/bin", "/bin", "/usr/local/bin"],
        fileManager: FileManager = .default
    ) -> Result<RealtimeAudioPrograms, RealtimeAudioProgramsError> {
        if isWSL && !hasWSLgAudio {
            return .failure(.missingWSLgAudio)
        }

        func executable(_ name: String) -> String? {
            for directory in searchDirectories {
                let path = URL(fileURLWithPath: directory, isDirectory: true)
                    .appendingPathComponent(name).path
                var isDirectory: ObjCBool = false
                if fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
                   !isDirectory.boolValue,
                   fileManager.isExecutableFile(atPath: path) {
                    return path
                }
            }
            return nil
        }

        if let parec = executable("parec"), let pacat = executable("pacat") {
            return .success(RealtimeAudioPrograms(
                capture: Program(executable: parec, arguments: [
                    "--raw", "--format=s16le", "--rate=24000", "--channels=1",
                    "--latency-msec=40", "--client-name=ZenCODE"
                ]),
                playback: Program(executable: pacat, arguments: [
                    "--playback", "--raw", "--format=s16le", "--rate=24000",
                    "--channels=1", "--client-name=ZenCODE"
                ]),
                description: "PulseAudio"
            ))
        }

        if !isWSL, let arecord = executable("arecord"), let aplay = executable("aplay") {
            let arguments = ["-q", "-t", "raw", "-f", "S16_LE", "-r", "24000", "-c", "1"]
            return .success(RealtimeAudioPrograms(
                capture: Program(executable: arecord, arguments: arguments),
                playback: Program(executable: aplay, arguments: arguments + ["-"]),
                description: "ALSA"
            ))
        }

        return .failure(isWSL ? .missingPulseAudio : .missingAudioPrograms)
    }

    #if os(Linux)
    package static func resolveForCurrentSystem() -> Result<RealtimeAudioPrograms, RealtimeAudioProgramsError> {
        let pulseServer = ProcessInfo.processInfo.environment["PULSE_SERVER"] ?? ""
        let hasWSLgAudio = !pulseServer.isEmpty
            || FileManager.default.fileExists(atPath: "/mnt/wslg/PulseServer")
        return resolve(isWSL: ZenDoctor.isWindowsSubsystemForLinux(), hasWSLgAudio: hasWSLgAudio)
    }
    #endif
}

package enum RealtimeAudioProgramsError: Error, Sendable, Equatable {
    case missingWSLgAudio
    case missingPulseAudio
    case missingAudioPrograms

    package var message: String {
        switch self {
        case .missingWSLgAudio:
            return "ZenCODE: live voice needs the WSLg audio server (Windows 11). This model still answers typed prompts.\n"
        case .missingPulseAudio:
            return "ZenCODE: live voice needs parec and pacat: run sudo apt install pulseaudio-utils.\n"
        case .missingAudioPrograms:
            return "ZenCODE: live voice needs parec and pacat (pulseaudio-utils) or arecord and aplay (alsa-utils). Install one with your package manager.\n"
        }
    }
}
