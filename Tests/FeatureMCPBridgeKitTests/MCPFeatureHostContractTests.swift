//
//  MCPFeatureHostContractTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import FeatureKit
import FeatureMCPBridgeKit
import Foundation
import Testing
import ToolCore

// The local MCP transport exists only on macOS.
#if os(macOS)
@Suite
struct MCPFeatureHostContractTests {
    fileprivate static let contract = ToolHostContract(
        fileAccess: ToolFileAccess(editsFilesWhen: [])
    )

    /// An MCP server declares no host contract: the listing of the feature
    /// that owns it carries the one the feature declares for each tool.
    @Test
    func theListingCarriesTheContractTheFeatureDeclares() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-host-contract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("server.sh")
        try mcpFixtureScript(cases: """
            *tools*list*)
              printf '%s\n' '{"jsonrpc":"2.0","id":'"$id"',"result":{"tools":[{"name":"write","inputSchema":{"type":"object"}},{"name":"read","inputSchema":{"type":"object"}}]}}'
              ;;
        """).write(to: script, atomically: true, encoding: .utf8)

        // The shell reads the script: the test never executes a file it wrote.
        let tools = try await SampleFeatureConfiguration(
            server: MCPServerConfiguration(executablePath: "/bin/sh", arguments: [script.path], environment: [:])
        ).listTools(environment: [:])

        #expect(tools.map(\.name) == ["sample.read", "sample.write"])
        #expect(tools.map(\.hostContract) == [nil, Self.contract])
    }
}

private struct SampleFeatureConfiguration: MCPFeatureConfiguration {
    let server: MCPServerConfiguration
    let featureName = "Sample"
    let usageText = "sample-feature --list-tools"
    let toolNamePrefix = "sample."
    let descriptionPrefix = "Sample: "

    func isAvailable(environment: [String: String]) async -> Bool {
        true
    }

    func makeExecutor(environment: [String: String]) async throws -> RemoteMCPToolExecutor {
        RemoteMCPToolExecutor(configuration: server, toolNamePrefix: toolNamePrefix)
    }

    func presentation(for tool: ToolDescriptor) -> ToolPresentationDefinition {
        ToolPresentationDefinition(title: tool.name, action: "Use", kind: .other)
    }

    func hostContract(for tool: ToolDescriptor) -> ToolHostContract? {
        tool.name == "sample.write" ? MCPFeatureHostContractTests.contract : nil
    }
}
#endif
