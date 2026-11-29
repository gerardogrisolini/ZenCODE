//
//  ACPCompatibilityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/06/26.
//

import Foundation
@testable import FeatureMCPBridgeKit
@testable import ZenCODECore
import Testing
import ToolCore

extension ACPCompatibilityTests {
    @Test
    func sessionIDAcceptsACPAndSnakeCaseKeys() {
        #expect(ZenCODEACPBridge.sessionID(from: ["sessionId": "abc"]) == "abc")
        #expect(ZenCODEACPBridge.sessionID(from: ["session_id": "def"]) == "def")
        #expect(ZenCODEACPBridge.sessionID(from: ["id": "ghi"]) == "ghi")
        #expect(ZenCODEACPBridge.sessionID(from: ["sessionId": "   "]) == nil)
    }

    @Test
    func allowedToolsAcceptDescriptorObjects() {
        let allowedTools = ZenCODEACPBridge.allowedToolNames(from: [
            "tools": [
                ["name": "xcode.BuildProject"],
                ["toolName": "git.status"]
            ] as [[String: Any]]
        ])

        #expect(allowedTools == ["git.status", "xcode.BuildProject"])
    }

    @Test
    func mcpServersParseACPStdioConfiguration() throws {
        let definitions = ZenCODEACPBridge.mcpServerDefinitions(from: [
            "mcpServers": [
                [
                    "type": "stdio",
                    "name": "Fixture",
                    "command": "/usr/bin/env",
                    "args": ["fixture-server"],
                    "env": [
                        [
                            "name": "MCP_SESSION_ID",
                            "value": "session-1"
                        ]
                    ]
                ] as [String: Any]
            ]
        ])

        let definition = try #require(definitions.first)

        #expect(definitions.count == 1)
        #expect(definition.name == "Fixture")
        #expect(definition.type == "stdio")
        #expect(definition.configuration.executablePath == "/usr/bin/env")
        #expect(definition.configuration.arguments == ["fixture-server"])
        #expect(definition.configuration.environment["MCP_SESSION_ID"] == "session-1")
    }

    @Test
    func mcpServersParseACPHTTPConfiguration() throws {
        let definitions = ZenCODEACPBridge.mcpServerDefinitions(from: [
            "mcp_servers": [
                [
                    "type": "http",
                    "name": "Docs",
                    "url": "https://mcp.example.test/mcp",
                    "headers": [
                        [
                            "name": "Authorization",
                            "value": "Bearer token"
                        ]
                    ]
                ] as [String: Any]
            ]
        ])

        let definition = try #require(definitions.first)

        #expect(definitions.count == 1)
        #expect(definition.name == "Docs")
        #expect(definition.type == "http")
        #expect(definition.configuration.endpointURL?.absoluteString == "https://mcp.example.test/mcp")
        #expect(definition.configuration.httpHeaders["Authorization"] == "Bearer token")
    }


    /// The names of the features that replaced a client's MCP server enter the
    /// grant where the servers' tools do: with the same semantic for a grant of
    /// `nil` (no restriction), which stays `nil` only when nothing is added.
    @Test
    func allowedToolNamesIncludeTheToolsOfTheFeaturesReplacingMCPServers() {
        let serverTool = DirectToolDescriptor(
            name: "other.owned",
            description: "Fixture: server tool",
            inputSchema: "{}"
        )

        #expect(
            ZenCODEACPBridge.allowedToolNames(
                ["local.exec"],
                adding: [],
                replacingFeatureToolNames: ["demo.run", "demo."]
            ) == ["local.exec", "demo.run", "demo."])
        #expect(
            ZenCODEACPBridge.allowedToolNames(
                nil,
                adding: [serverTool],
                replacingFeatureToolNames: ["demo.run"]
            ) == ["other.owned", "demo.run"])
        #expect(
            ZenCODEACPBridge.allowedToolNames(
                nil,
                adding: [],
                replacingFeatureToolNames: ["demo.run"]
            ) == ["demo.run"])
        #expect(
            ZenCODEACPBridge.allowedToolNames(
                nil,
                adding: [],
                replacingFeatureToolNames: []
            ) == nil)
        #expect(
            ZenCODEACPBridge.allowedToolNames(
                ["local.exec"],
                adding: [],
                replacingFeatureToolNames: [""]
            ) == ["local.exec"])
    }
}
