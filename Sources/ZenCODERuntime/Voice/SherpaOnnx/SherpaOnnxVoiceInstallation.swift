//
//  SherpaOnnxVoiceInstallation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Layout of the downloaded Linux voice-message transcription files under
//  `<support directory>/voice`. Each asset is installed atomically (staged,
//  verified, then moved into place), so the presence of an asset's directory
//  or file means it was complete when installed; whether it is still usable
//  (laid out as expected) is checked by `condition(of:)`. Voices downloaded by
//  earlier versions may still be there: the setup's Download deletes them
//  (`SherpaOnnxVoiceInstaller.removeUnusedFiles()`) and a setup that finishes
//  with voice messages disabled deletes the whole folder.
//

import Foundation

/// The files that transcribe an audio file (Telegram voice messages).
package struct SherpaOnnxTranscriptionPaths: Sendable, Equatable {
    let program: URL
    let voiceActivityModel: URL
    let encoder: URL
    let decoder: URL
    let joiner: URL
    let tokens: URL
}

package struct SherpaOnnxVoiceInstallation: Sendable {
    /// How an asset sits in the folder: not there, there but not laid out as
    /// transcription needs it, or ready.
    enum AssetCondition: Sendable, Equatable {
        case missing
        case damaged
        case usable
    }

    static let directoryName = "voice"
    /// Download and extraction scratch space, removed after every install.
    static let stagingDirectoryName = ".staging"

    package let directoryURL: URL

    init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    /// `<support directory>/voice`, honouring `ZENCODE_SUPPORT_DIRECTORY`.
    package static func standard() -> SherpaOnnxVoiceInstallation {
        SherpaOnnxVoiceInstallation(
            directoryURL: ZenFileService.supportDirectoryURL()
                .appendingPathComponent(directoryName, isDirectory: true)
        )
    }

    var stagingDirectoryURL: URL {
        directoryURL.appendingPathComponent(Self.stagingDirectoryName, isDirectory: true)
    }

    func installedURL(for asset: SherpaOnnxAsset) -> URL {
        directoryURL.appendingPathComponent(asset.installedName)
    }

    func isInstalled(_ asset: SherpaOnnxAsset) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: installedURL(for: asset).path,
            isDirectory: &isDirectory
        ) else {
            return false
        }
        switch asset.kind {
        case .archive:
            return isDirectory.boolValue
        case .file:
            return !isDirectory.boolValue
        }
    }

    /// `bin/<program>` of the runtime, which transcribes an audio file.
    private func programURL(in runtime: SherpaOnnxAsset) -> URL {
        installedURL(for: runtime)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent(SherpaOnnxVoiceCatalog.fileRecognizerProgramName)
    }

    /// Where an asset stands: `missing` when its directory or file is not
    /// there, `damaged` when it is but the runtime's program is not executable
    /// or one of the recognizer's files (encoder, decoder, joiner, tokens) is
    /// absent, `usable` otherwise. Assets other than the runtime and the
    /// recognizer need nothing beyond being installed.
    func condition(of asset: SherpaOnnxAsset) -> AssetCondition {
        guard isInstalled(asset) else {
            return .missing
        }
        let fileManager = FileManager.default
        let isLaidOutAsExpected: Bool
        if asset == SherpaOnnxVoiceCatalog.runtime {
            isLaidOutAsExpected = fileManager.isExecutableFile(atPath: programURL(in: asset).path)
        } else if asset == SherpaOnnxVoiceCatalog.recognizer {
            let directory = installedURL(for: asset)
            isLaidOutAsExpected = [
                SherpaOnnxVoiceCatalog.recognizerEncoderFileName,
                SherpaOnnxVoiceCatalog.recognizerDecoderFileName,
                SherpaOnnxVoiceCatalog.recognizerJoinerFileName,
                SherpaOnnxVoiceCatalog.tokensFileName
            ].allSatisfy {
                fileManager.fileExists(atPath: directory.appendingPathComponent($0).path)
            }
        } else {
            isLaidOutAsExpected = true
        }
        return isLaidOutAsExpected ? .usable : .damaged
    }

    /// Whether `asset` is installed and usable: the same conditions
    /// `transcriptionPaths()` requires.
    func isUsable(_ asset: SherpaOnnxAsset) -> Bool {
        condition(of: asset) == .usable
    }

    /// Whether anything at all is in the folder: transcription files, voices
    /// downloaded by earlier versions, or the staging scratch space.
    package var hasContents: Bool {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path)) ?? []
        return !entries.isEmpty
    }

    /// Names of the top-level entries that are not the staging scratch space
    /// and not the installed name of a transcription asset: Piper voices and
    /// other files of earlier versions. Empty when this architecture has no
    /// prebuilt programs, so nothing is ever treated as unused there.
    func unusedEntryNames() -> [String] {
        guard let assets = SherpaOnnxVoiceCatalog.transcriptionAssets() else {
            return []
        }
        let keptNames = Set(assets.map(\.installedName) + [Self.stagingDirectoryName])
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path)) ?? []
        return entries.filter { !keptNames.contains($0) }
    }

    /// Whether the folder holds voices or files that no transcription asset
    /// accounts for. `false` when this architecture has no prebuilt programs.
    package var hasUnusedFiles: Bool {
        !unusedEntryNames().isEmpty
    }

    /// Whether at least one of the transcription assets is installed. `false`
    /// when this architecture has no prebuilt programs, and when the folder
    /// holds only voices downloaded by earlier versions.
    package var hasInstalledTranscriptionAssets: Bool {
        SherpaOnnxVoiceCatalog.transcriptionAssets()?.contains { isInstalled($0) } ?? false
    }

    /// Transcription assets to download: the missing ones and the installed
    /// ones that are not usable, which the download replaces. `nil` when this
    /// architecture has no prebuilt programs.
    package func transcriptionAssetsToDownload() -> [SherpaOnnxAsset]? {
        SherpaOnnxVoiceCatalog.transcriptionAssets()?.filter { !isUsable($0) }
    }

    /// Paths for transcribing audio files, or the reason it cannot run yet.
    /// Only the programs, the recognizer and the voice activity detector are
    /// required.
    package func transcriptionPaths() -> Result<SherpaOnnxTranscriptionPaths, SherpaOnnxVoiceInstallError> {
        guard let runtime = SherpaOnnxVoiceCatalog.runtime else {
            return .failure(.unsupportedArchitecture)
        }
        let recognizer = SherpaOnnxVoiceCatalog.recognizer
        let voiceActivityDetector = SherpaOnnxVoiceCatalog.voiceActivityDetector
        let runtimeCondition = condition(of: runtime)
        let recognizerCondition = condition(of: recognizer)
        let voiceActivityCondition = condition(of: voiceActivityDetector)
        guard runtimeCondition != .missing,
              recognizerCondition != .missing,
              voiceActivityCondition != .missing else {
            return .failure(.notInstalled)
        }
        guard runtimeCondition == .usable else {
            return .failure(.unexpectedLayout(runtime.fileName))
        }
        guard recognizerCondition == .usable else {
            return .failure(.unexpectedLayout(recognizer.fileName))
        }
        let recognizerDirectory = installedURL(for: recognizer)
        return .success(SherpaOnnxTranscriptionPaths(
            program: programURL(in: runtime),
            voiceActivityModel: installedURL(for: voiceActivityDetector),
            encoder: recognizerDirectory.appendingPathComponent(SherpaOnnxVoiceCatalog.recognizerEncoderFileName),
            decoder: recognizerDirectory.appendingPathComponent(SherpaOnnxVoiceCatalog.recognizerDecoderFileName),
            joiner: recognizerDirectory.appendingPathComponent(SherpaOnnxVoiceCatalog.recognizerJoinerFileName),
            tokens: recognizerDirectory.appendingPathComponent(SherpaOnnxVoiceCatalog.tokensFileName)
        ))
    }
}

package enum SherpaOnnxVoiceInstallError: LocalizedError, Equatable {
    case unsupportedArchitecture
    case notInstalled
    case missingTool(String)
    case httpStatus(Int)
    case sizeMismatch(fileName: String, expected: Int64, actual: Int64)
    case checksumMismatch(fileName: String)
    case extractionFailed(fileName: String, reason: String)
    case unexpectedLayout(String)

    package var errorDescription: String? {
        switch self {
        case .unsupportedArchitecture:
            return "No prebuilt sherpa-onnx programs exist for this processor architecture."
        case .notInstalled:
            return "Voice-message transcription files are not installed. Run zen --setup, open Telegram remote control and choose Download voice-message files."
        case let .missingTool(tool):
            return "The \(tool) program is required to unpack the voice-message transcription files. Install it with your package manager and try again."
        case let .httpStatus(status):
            return "The download failed with HTTP status \(status)."
        case let .sizeMismatch(fileName, expected, actual):
            return "\(fileName) has \(actual) bytes instead of the expected \(expected); it was not installed."
        case let .checksumMismatch(fileName):
            return "\(fileName) does not match its pinned SHA-256 checksum; it was not installed."
        case let .extractionFailed(fileName, reason):
            return "\(fileName) could not be unpacked: \(reason)"
        case let .unexpectedLayout(fileName):
            return "\(fileName) does not contain the expected files. Download it again from zen --setup > Telegram remote control > Download voice-message files."
        }
    }
}
