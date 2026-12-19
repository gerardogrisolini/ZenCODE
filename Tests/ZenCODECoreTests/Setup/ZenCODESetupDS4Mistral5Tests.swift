//
//  ZenCODESetupDS4Mistral5Tests.swift
//  ZenCODE
//
//  Mistral 5 (NemoChonk) in the DS4 catalog and setup: the seven download
//  targets of ds4, the API id inferred from the file name, the thinking levels
//  and the vision question that a Mistral model never gets (its GGUF holds the
//  encoder).
//

import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

@Suite
struct ZenCODESetupDS4Mistral5Tests {

    /// One `download_model.sh` target of ds4 and what ZenCODE knows about it.
    struct Target: Sendable, CustomTestStringConvertible {
        let catalogID: String
        let fileName: String
        let apiModelID: String
        let displayName: String

        var testDescription: String { catalogID }
    }

    static let targets: [Target] = [
        Target(
            catalogID: "mistral5-nano-best",
            fileName: "NemoChonk-Nano-95B-A7B-Preview-Q8_0-MXFP4.gguf",
            apiModelID: "mistral-5-nano",
            displayName: "Mistral 5 Nano MXFP4"
        ),
        Target(
            catalogID: "mistral5-nano-balanced",
            fileName: "NemoChonk-Nano-95B-A7B-Preview-Q8_0-MXFP4-Q2_K.gguf",
            apiModelID: "mistral-5-nano",
            displayName: "Mistral 5 Nano MXFP4/Q2"
        ),
        Target(
            catalogID: "mistral5-nano-compact",
            fileName: "NemoChonk-Nano-95B-A7B-Preview-Q8_0-Q2_K.gguf",
            apiModelID: "mistral-5-nano",
            displayName: "Mistral 5 Nano Q2"
        ),
        Target(
            catalogID: "mistral5-nano-smallest",
            fileName: "NemoChonk-Nano-95B-A7B-Preview-Q8_0-IQ2_XXS-Q2_K.gguf",
            apiModelID: "mistral-5-nano",
            displayName: "Mistral 5 Nano IQ2 XXS/Q2"
        ),
        Target(
            catalogID: "mistral5-flash-best",
            fileName: "NemoChonk-Flash-422B-A24B-Preview-Q8_0-MXFP4.gguf",
            apiModelID: "mistral-5-flash",
            displayName: "Mistral 5 Flash MXFP4"
        ),
        Target(
            catalogID: "mistral5-flash-balanced",
            fileName: "NemoChonk-Flash-422B-A24B-Preview-Q8_0-Q2_K.gguf",
            apiModelID: "mistral-5-flash",
            displayName: "Mistral 5 Flash Q2"
        ),
        Target(
            catalogID: "mistral5-flash-smallest",
            fileName: "NemoChonk-Flash-422B-A24B-Preview-Q8_0-IQ2_XXS-Q2_K.gguf",
            apiModelID: "mistral-5-flash",
            displayName: "Mistral 5 Flash IQ2 XXS/Q2"
        )
    ]

    // MARK: Catalog

    @Test
    func servedAPIModelIDsIncludeMistral5() {
        #expect(DS4ModelCatalog.servedAPIModelIDs.contains("mistral-5-nano"))
        #expect(DS4ModelCatalog.servedAPIModelIDs.contains("mistral-5-flash"))
    }

    @Test(arguments: targets)
    func catalogHasOneEntryPerDownloadTarget(_ target: Target) throws {
        let entries = DS4ModelCatalog.default.entries
        let entry = try #require(entries.first { $0.id == target.catalogID })

        #expect(entries.filter { $0.id == target.catalogID }.count == 1)
        #expect(entry.displayName == target.displayName)
        #expect(entry.artifacts == [DS4ModelArtifact(relativePath: "gguf/" + target.fileName)])
        #expect(entry.apiModelID == target.apiModelID)
        #expect(DS4ModelCatalog.canonicalAPIModelID(forCatalogID: target.catalogID) == target.apiModelID)
        #expect(DS4ModelCatalog.default.entry(forArtifactPath: "gguf/" + target.fileName)?.id == target.catalogID)
    }

    @Test(arguments: targets)
    func apiModelIDIsInferredFromTheFileName(_ target: Target) {
        #expect(DS4ModelCatalog.inferredAPIModelID(fromFileName: target.fileName) == target.apiModelID)
        #expect(DS4ModelCatalog.inferredAPIModelID(fromFileName: target.fileName.uppercased()) == target.apiModelID)
        #expect(DS4ModelCatalog.servedAPIModelIDs.contains(target.apiModelID))
    }

    @Test
    func apiModelIDIsInferredFromMistral5Names() {
        #expect(DS4ModelCatalog.inferredAPIModelID(fromFileName: "Mistral-5-Nano-custom.gguf") == "mistral-5-nano")
        #expect(DS4ModelCatalog.inferredAPIModelID(fromFileName: "mistral-5-flash-q2.gguf") == "mistral-5-flash")
        // The other families keep their ids.
        #expect(DS4ModelCatalog.inferredAPIModelID(fromFileName: "GLM-5.3-Flash-Q4_K.gguf") == "glm-5.3-flash")
        #expect(DS4ModelCatalog.inferredAPIModelID(fromFileName: "DeepSeek-V4.1-Flash-Q4.gguf") == "deepseek-v4.1-flash")
        #expect(DS4ModelCatalog.inferredAPIModelID(fromFileName: "Unknown-Model.gguf") == nil)
    }

    // MARK: Family helpers

    @Test
    func mistralModelsUseMTPAndNeverDSpark() {
        for apiModelID in ["mistral-5-nano", "mistral-5-flash"] {
            #expect(ZenCODESetupRunner.ds4IsMistral(apiModelID: apiModelID), "\(apiModelID)")
            #expect(!ZenCODESetupRunner.ds4UsesDSpark(apiModelID: apiModelID), "\(apiModelID)")
        }
        for apiModelID in ["deepseek-v4-flash", "deepseek-v4.1-flash", "glm-5.2", "qwen3.8-flash-next"] {
            #expect(!ZenCODESetupRunner.ds4IsMistral(apiModelID: apiModelID), "\(apiModelID)")
        }
    }

    @Test
    func mistralThinkingHasNoMediumLevel() {
        // ds4_mistral5_settings writes "high" for MEDIUM and HIGH alike.
        for apiModelID in ["mistral-5-nano", "mistral-5-flash"] {
            #expect(
                ZenCODESetupRunner.ds4ThinkingOptions(forAPIModelID: apiModelID) == [.off, .low, .high, .max],
                "\(apiModelID)"
            )
        }
    }

    @Test
    func otherFamiliesKeepTheirThinkingLevels() {
        #expect(
            ZenCODESetupRunner.ds4ThinkingOptions(forAPIModelID: "deepseek-v4.1-flash")
                == [.off, .minimal, .low, .medium, .high, .xhigh, .max]
        )
        for apiModelID in ["deepseek-v4-flash", "deepseek-v4-pro", "glm-5.2", "glm-5.3-flash", "qwen3.8-flash-next", "qwen4-35b-a3b"] {
            #expect(
                ZenCODESetupRunner.ds4ThinkingOptions(forAPIModelID: apiModelID) == [.off, .low, .medium, .high, .max],
                "\(apiModelID)"
            )
        }
    }

    // MARK: Setup flow

    private static let nano = targets[0]
    private static let flash = targets[4]
    private static let deepSeekFile = "DeepSeek-V4.1-Flash-Q4.gguf"
    private static let visionFile = "GLM-5.3-Flash-Vision-Encoder.gguf"

    /// What the questions of the setup were asked.
    private final class Recorder {
        var auxiliaryQuestions: [(model: String, kind: DS4SetupAuxiliaryKind)] = []
    }

    @Test
    func mistralModelsAreNotAskedForTheVisionProjector() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZenCODESetupDS4Mistral5Tests-\(UUID().uuidString)", isDirectory: true)
        let root = base.appendingPathComponent("ds4", isDirectory: true)
        let support = base.appendingPathComponent("support", isDirectory: true)
        let gguf = root.appendingPathComponent("gguf", isDirectory: true)
        try FileManager.default.createDirectory(at: gguf, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        for fileName in [Self.nano.fileName, Self.flash.fileName, Self.deepSeekFile, Self.visionFile] {
            try Data("GGUF".utf8).write(to: gguf.appendingPathComponent(fileName))
        }

        let recorder = Recorder()
        let prompts = DS4SetupPrompts(
            promptFolder: { _ in root.path },
            selectFiles: { candidates, _ in Set(candidates.map(\.relativePath)) },
            selectBackend: { _, backend in backend },
            selectAPIModelID: { candidate in
                Issue.record("The API id of \(candidate.fileName) must come from the catalog")
                return "mistral-5-nano"
            },
            selectAuxiliaryFile: { model, kind, pairable, current in
                recorder.auxiliaryQuestions.append((model.fileName, kind))
                // The vision encoder is on offer for every model that is asked.
                #expect(pairable.contains { $0.fileName == Self.visionFile })
                return kind == .vision ? "gguf/" + Self.visionFile : current
            },
            promptTuning: { _, _ in AgentDS4RuntimeTuning(mtp: true) }
        )

        let input = try #require(
            try await ZenCODESetupRunner.stageDS4Provider(
                existingProvider: nil,
                existingModels: [],
                prompts: prompts,
                engine: DS4SetupEngineOptions(
                    supportDirectory: support,
                    confirmBuild: { _ in false },
                    output: { _ in }
                )
            )
        )

        // The three models, in the order of the folder.
        #expect(input.models.map(\.id) == [
            "ds4:ds41f-q4",
            "ds4:mistral5-flash-best",
            "ds4:mistral5-nano-best"
        ])

        for target in [Self.nano, Self.flash] {
            let model = try #require(input.models.first { $0.id == "ds4:" + target.catalogID })
            let runtime = try #require(model.ds4Runtime)
            #expect(model.modelID == target.apiModelID)
            #expect(model.thinkingOptions == [.off, .low, .high, .max])
            #expect(model.defaultThinkingSelection == .high)
            // The encoder is the one inside the GGUF: no projector is saved.
            #expect(runtime.visionRelativePath == nil)
            // MTP is the model's own; DSpark and its support file do not apply.
            #expect(runtime.mtp)
            #expect(!runtime.dspark)
            #expect(runtime.mtpRelativePath == nil)
            #expect(!recorder.auxiliaryQuestions.contains { $0.model == target.fileName })
        }

        // A DeepSeek model of the same folder is still asked for both files.
        let deepSeek = try #require(input.models.first { $0.modelID == "deepseek-v4.1-flash" })
        #expect(deepSeek.ds4Runtime?.visionRelativePath == "gguf/" + Self.visionFile)
        let deepSeekKinds = recorder.auxiliaryQuestions
            .filter { $0.model == Self.deepSeekFile }
            .map(\.kind)
        #expect(deepSeekKinds == [.vision, .dspark])
        #expect(recorder.auxiliaryQuestions.count == 2)
    }
}
