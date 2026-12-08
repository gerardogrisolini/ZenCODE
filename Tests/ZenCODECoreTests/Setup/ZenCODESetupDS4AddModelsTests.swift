//
//  ZenCODESetupDS4AddModelsTests.swift
//  ZenCODE
//
//  The GGUFs the DS4 setup offers as models: vision encoders and DSpark
//  support models are never listed among the files to add.
//

import Foundation
@testable import ZenCODECore
import Testing

@Suite
struct ZenCODESetupDS4AddModelsTests {

    /// File names of `download_model.sh` of ds4, plus the DSpark file of the
    /// reported folder.
    private static let auxiliaryFiles = [
        "DeepSeek-V4-Flash-DSpark-support-0731.gguf",
        "DeepSeek-V4-Flash-Vision-Exp-DSpark-support.gguf",
        "DeepSeek-V4.1-Flash-DSpark.gguf",
        "DeepSeek-V4-Flash-Vision-Encoder.gguf",
        "DeepSeek-V4.1-Flash-Vision.gguf",
        "GLM-5.3-Flash-Vision-Encoder.gguf",
        "mmproj-Qwen3.8-Flash-Next-Q8_0.gguf"
    ]

    private static let modelFiles = [
        "DeepSeek-V4-Flash-IQ2XXS-w2Q2K-AProjQ8-SExpQ8-OutQ8-chat-v2-imatrix-0731.gguf",
        "DeepSeek-V4-Flash-Vision-Exp-IQ2XXS-w2Q2K-AProjQ8-SExpQ8-OutQ8.gguf",
        "DeepSeek-V4.1-Flash-1017-IQ2_XXS-Q2_K-imatrix.gguf",
        "DeepSeek-V4.1-Flash-Q4.gguf",
        "GLM-5.3-Flash-Q4_K.gguf",
        "Qwen3.8-Flash-Next-Q4.gguf",
        "Qwen4-35B-A3B-Q4_K-Routed-BF16.gguf"
    ]

    @Test
    func recognizesVisionEncodersAndDSparkSupportModelsByName() {
        for fileName in Self.auxiliaryFiles {
            #expect(ZenCODESetupRunner.ds4IsAuxiliaryGGUF(fileName: fileName), "\(fileName)")
            #expect(ZenCODESetupRunner.ds4IsAuxiliaryGGUF(fileName: "gguf/" + fileName), "gguf/\(fileName)")
        }
        for fileName in Self.modelFiles {
            #expect(!ZenCODESetupRunner.ds4IsAuxiliaryGGUF(fileName: fileName), "\(fileName)")
        }
    }

    @Test
    func addModelsListOmitsVisionEncodersAndDSparkSupportModels() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenCODESetupDS4AddModelsTests-\(UUID().uuidString)", isDirectory: true)
        let gguf = root.appendingPathComponent("gguf", isDirectory: true)
        try FileManager.default.createDirectory(at: gguf, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for fileName in Self.auxiliaryFiles + Self.modelFiles {
            try Data("GGUF".utf8).write(to: gguf.appendingPathComponent(fileName))
        }

        let offered = OfferedFiles()
        let prompts = DS4SetupPrompts(
            promptFolder: { _ in root.path },
            selectFiles: { candidates, _ in
                offered.paths = candidates.map(\.relativePath)
                return []
            }
        )

        let input = try await ZenCODESetupRunner.stageDS4Provider(
            existingProvider: nil,
            existingModels: [],
            prompts: prompts
        )

        #expect(input == nil)
        #expect(Set(offered.paths) == Set(Self.modelFiles.map { "gguf/" + $0 }))
    }
}

private final class OfferedFiles {
    var paths: [String] = []
}
