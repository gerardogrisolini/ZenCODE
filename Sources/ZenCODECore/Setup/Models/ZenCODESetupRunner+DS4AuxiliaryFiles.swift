//
//  ZenCODESetupRunner+DS4AuxiliaryFiles.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    /// Setup defaults for one model: its own saved runtime, or the standard
    /// defaults for a model that was never configured.
    static func ds4TuningDefaults(from runtime: AgentDS4RuntimeManifest?) -> AgentDS4RuntimeTuning {
        guard let runtime else {
            return AgentDS4RuntimeTuning()
        }
        return AgentDS4RuntimeTuning(
            contextWindow: runtime.contextWindow,
            ssdStreaming: runtime.ssdStreaming,
            mtp: runtime.mtp,
            dspark: runtime.dspark,
            mtpDraftTokens: runtime.mtpDraftTokens,
            mtpMargin: runtime.mtpMargin,
            quality: runtime.quality,
            threads: runtime.threads,
            prefillChunk: runtime.prefillChunk,
            warmWeights: runtime.warmWeights,
            cudaArch: runtime.cudaArch,
            rocmArch: runtime.rocmArch,
            extraEngineArguments: runtime.extraEngineArguments
        )
    }

    /// Asks for the optional vision / DSpark file of one model. With no other
    /// GGUF in the folder there is nothing to choose and nothing is asked.
    static func selectDS4AuxiliaryFile(
        kind: DS4SetupAuxiliaryKind,
        model: DS4SetupModelCandidate,
        pairable: [DS4SetupModelCandidate],
        saved: String?,
        select: DS4SetupAuxiliaryFileSelector
    ) throws -> String? {
        guard !pairable.isEmpty else {
            return nil
        }
        // A saved file that is no longer in the folder is dropped.
        let current = saved.flatMap { path in
            pairable.contains { $0.relativePath == path } ? path : nil
        }
        return try select(model, kind, pairable, current)
    }
}
