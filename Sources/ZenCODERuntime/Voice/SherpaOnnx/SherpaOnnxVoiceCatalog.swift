//
//  SherpaOnnxVoiceCatalog.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Pinned downloads of the Linux transcription of Telegram voice messages. It
//  runs the sherpa-onnx command-line programs as external processes: speech
//  recognition with the Parakeet TDT 0.6B v3 model behind a Silero voice
//  activity detector. Nothing here is linked into ZenCODE; every file is
//  downloaded on request, checked against its pinned size and SHA-256, and
//  installed under the support directory.
//

import Foundation

/// One downloadable file of the voice-message transcription, pinned by URL,
/// size and SHA-256 so a corrupted or replaced upstream file is refused.
package struct SherpaOnnxAsset: Sendable, Equatable, Hashable {
    enum Kind: Sendable, Equatable, Hashable {
        /// A `.tar.bz2` archive whose single top-level entry is
        /// `directoryName`.
        case archive(directoryName: String)
        /// A single file installed under its own name.
        case file
    }

    package let title: String
    package let fileName: String
    let url: URL
    let sha256: String
    package let byteCount: Int64
    let kind: Kind

    /// Name of the installed directory or file inside the voice directory.
    var installedName: String {
        switch kind {
        case let .archive(directoryName):
            return directoryName
        case .file:
            return fileName
        }
    }
}

package enum SherpaOnnxVoiceCatalog {
    static let runtimeVersion = "v1.13.8"
    static let modelDownloadBaseURL = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"
    static let runtimeDownloadBaseURL = "https://github.com/k2-fsa/sherpa-onnx/releases/download/\(runtimeVersion)/"

    /// The suffix of every pinned archive.
    private static let archiveSuffix = ".tar.bz2"

    /// Transcribes an audio file (Telegram voice messages) with the voice
    /// activity detector and the speech recognition model, inside the
    /// runtime's `bin` directory.
    static let fileRecognizerProgramName = "sherpa-onnx-vad-with-offline-asr"

    static let runtimeX64 = archive(
        title: "sherpa-onnx \(runtimeVersion) programs (x86_64)",
        baseURL: runtimeDownloadBaseURL,
        name: "sherpa-onnx-\(runtimeVersion)-linux-x64-shared.tar.bz2",
        sha256: "c0bdb7907d3a74bba1d55d22bf4d9fa75586cf1530614ebe88a27b9118e015c4",
        byteCount: 28_156_791
    )

    static let runtimeARM64 = archive(
        title: "sherpa-onnx \(runtimeVersion) programs (arm64)",
        baseURL: runtimeDownloadBaseURL,
        name: "sherpa-onnx-\(runtimeVersion)-linux-aarch64-shared-cpu.tar.bz2",
        sha256: "4e3734f82bc1379fd91f219f5869c7e9d03b7a4f7561907d8abca4849c51a789",
        byteCount: 28_091_778
    )

    /// Parakeet TDT 0.6B v3 (int8): 25 European languages, punctuation and
    /// casing, language detected automatically.
    static let recognizer = archive(
        title: "speech recognition model (Parakeet TDT 0.6B v3)",
        baseURL: modelDownloadBaseURL,
        name: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2",
        sha256: "1495e91b59d7fc53ddca91f3431758ec99f8fa253fdb0e1e851be0f72b14b0f9",
        byteCount: 487_211_443
    )

    static let recognizerEncoderFileName = "encoder.int8.onnx"
    static let recognizerDecoderFileName = "decoder.int8.onnx"
    static let recognizerJoinerFileName = "joiner.int8.onnx"
    static let tokensFileName = "tokens.txt"

    static let voiceActivityDetector = SherpaOnnxAsset(
        title: "voice activity detector (Silero VAD)",
        fileName: "silero_vad.onnx",
        url: URL(string: modelDownloadBaseURL + "silero_vad.onnx")!,
        sha256: "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6",
        byteCount: 643_854,
        kind: .file
    )

    /// The runtime archive for the architecture ZenCODE was built for, or
    /// `nil` where no prebuilt programs exist.
    static var runtime: SherpaOnnxAsset? {
        #if arch(x86_64)
        return runtimeX64
        #elseif arch(arm64)
        return runtimeARM64
        #else
        return nil
        #endif
    }

    /// Everything the transcription of voice messages needs. `nil` means the
    /// architecture has no prebuilt programs.
    static func transcriptionAssets() -> [SherpaOnnxAsset]? {
        guard let runtime else {
            return nil
        }
        return [runtime, recognizer, voiceActivityDetector]
    }

    private static func archive(
        title: String,
        baseURL: String,
        name: String,
        sha256: String,
        byteCount: Int64
    ) -> SherpaOnnxAsset {
        SherpaOnnxAsset(
            title: title,
            fileName: name,
            url: URL(string: baseURL + name)!,
            sha256: sha256,
            byteCount: byteCount,
            kind: .archive(directoryName: String(name.dropLast(archiveSuffix.count)))
        )
    }
}
