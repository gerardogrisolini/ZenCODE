//
//  DS4SamplingDefaultsTests.swift
//  ZenCODE
//
//  Sampling defaults of a DS4 round: Qwen4-35B keeps top-k 20 like
//  ds4-agent (full-vocabulary draws otherwise cancel the MTP speedup), the
//  other models keep top-k off, and an explicit override always wins.
//

import Testing
@testable import ZenCODERuntime

@Suite("DS4 sampling defaults")
struct DS4SamplingDefaultsTests {
    private static let qwen4_35B = RemoteGenerationClient.ds4Qwen4_35BModelID

    @Test
    func qwen4_35BDefaultsToTopK20AndKeepsTheOtherDefaults() {
        let sampling = RemoteGenerationClient.ds4Sampling(
            overrides: AgentGenerationParameterOverrides(),
            syntax: .qwen,
            modelID: Self.qwen4_35B
        )
        #expect(sampling == DS4SamplingParameters(temperature: 0.6, topK: 20, topP: 0.95, minP: 0))
    }

    @Test
    func otherModelsKeepTopKOff() {
        let qwen38 = RemoteGenerationClient.ds4Sampling(
            overrides: AgentGenerationParameterOverrides(),
            syntax: .qwen,
            modelID: 5
        )
        let glm = RemoteGenerationClient.ds4Sampling(
            overrides: AgentGenerationParameterOverrides(),
            syntax: .glm,
            modelID: 3
        )
        #expect(qwen38 == DS4SamplingParameters(temperature: 0.6, topK: 0, topP: 0.95, minP: 0))
        #expect(glm == DS4SamplingParameters(temperature: 1.0, topK: 0, topP: 0.95, minP: 0))
    }

    @Test
    func anExplicitTopKOverrideWinsOnQwen4_35B() {
        let off = RemoteGenerationClient.ds4Sampling(
            overrides: AgentGenerationParameterOverrides(topK: 0),
            syntax: .qwen,
            modelID: Self.qwen4_35B
        )
        let custom = RemoteGenerationClient.ds4Sampling(
            overrides: AgentGenerationParameterOverrides(temperature: 1.0, topK: 40),
            syntax: .qwen,
            modelID: Self.qwen4_35B
        )
        #expect(off.topK == 0)
        #expect(custom.topK == 40)
        #expect(custom.temperature == 1.0)
    }
}
