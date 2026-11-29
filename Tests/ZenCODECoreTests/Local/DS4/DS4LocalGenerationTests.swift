//
//  DS4LocalGenerationTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("DS4 local generation configuration")
struct DS4LocalGenerationTests {
    private static func touch(_ name: String, in root: String) throws -> String {
        let url = URL(fileURLWithPath: root).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x47, count: 64).write(to: url)
        return url.path
    }

    @Test
    func missingLibraryThrowsLibraryUnavailableWithTheBuildCommand() throws {
        let fixture = try DS4EngineBuildFixture()
        defer { fixture.remove() }
        _ = try Self.touch("flash.gguf", in: fixture.rootDirectory)
        let manifest = try AgentDS4RuntimeManifest(rootDirectory: fixture.rootDirectory, modelRelativePath: "flash.gguf")
        let expectedHint = DS4EngineBuilder.manualCommand(for: DS4EngineBuildRequest(
            rootDirectory: fixture.rootDirectory,
            backend: .metal,
            cudaArch: nil,
            rocmArch: nil,
            supportDirectory: fixture.supportDirectory
        ))

        #expect {
            _ = try DS4EngineConfigurationMapping.configuration(for: manifest, supportDirectory: fixture.supportDirectory)
        } throws: { error in
            guard case let DS4EngineError.libraryUnavailable(reason, hint) = error else {
                return false
            }
            return hint == expectedHint && reason.contains("not built")
        }

        // A library built for another root is stale.
        let hash = try DS4EngineLibraryLocator.sourceHash(rootDirectory: fixture.rootDirectory)
        try fixture.installLibrary(backend: .metal, hash: hash, recordedRoot: "/elsewhere")
        #expect {
            _ = try DS4EngineConfigurationMapping.configuration(for: manifest, supportDirectory: fixture.supportDirectory)
        } throws: { error in
            guard case let DS4EngineError.libraryUnavailable(reason, _) = error else {
                return false
            }
            return reason.contains("other sources")
        }
    }
}

@Suite("AgentRemoteBackendFactory DS4")
struct AgentRemoteBackendFactoryDS4Tests {
    @Test
    func ds4SelectionGetsLocalGenerationAndTheManifestContextWindow() async throws {
        let harness = try DS4ClientHarness(contextSize: 16_384)
        let backend = try AgentRemoteBackendFactory.makeRemoteBackend(
            configuration: harness.runtimeConfiguration(),
            mcpRuntime: DirectMCPToolRuntime(),
            resolvedModelSelection: harness.selection(contextWindowLimit: 200_000),
            ds4Environment: harness.environment
        )
        let client = try #require(backend as? RemoteGenerationClient)

        let generation = try #require(await client.ds4Generation)
        #expect(generation.registry === harness.registry)
        #expect(generation.manifest == harness.manifest)
        // The manifest context window wins over the model settings.
        #expect(await client.configuration.configuredContextWindowLimit == 16_384)
        #expect(harness.openCount == 0)
        await client.shutdown()
    }
}
