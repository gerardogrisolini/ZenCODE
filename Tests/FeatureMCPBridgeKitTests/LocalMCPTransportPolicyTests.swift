//
//  LocalMCPTransportPolicyTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

@testable import FeatureMCPBridgeKit
import Foundation
import Testing

#if os(macOS)
import Darwin
#endif

@Suite
struct LocalMCPTransportPolicyTests {
    #if os(macOS)
    @Test(arguments: [false, true])
    func localHandshakeIdentifiesZenCODE(optimistic: Bool) async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-client-info-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let executableURL = rootURL.appendingPathComponent("mcp-fixture")
        let initializeURL = rootURL.appendingPathComponent("initialize.json")
        // Its own script: the notification is matched with a wildcard, because the client escapes the
        // slash of `notifications/initialized` and the line must not reach the `initialize` branch.
        let client = try mcpFixtureClient(at: executableURL, script: """
        #!/bin/sh
        while IFS= read -r line; do
          id=$(printf '%s\n' "$line" | sed -n 's/.*"id"[[:space:]]*:[[:space:]]*\\([^,}]*\\).*/\\1/p')
          case "$line" in
            *notifications*initialized*)
              ;;
            *initialize*)
              printf '%s\n' "$line" > "\(initializeURL.path)"
              printf '%s\n' '{"jsonrpc":"2.0","id":'"$id"',"result":{"protocolVersion":"2024-11-05","capabilities":{},"serverInfo":{"name":"fixture","version":"1"}}}'
              ;;
            *tools*list*)
              printf '%s\n' '{"jsonrpc":"2.0","id":'"$id"',"result":{"tools":[]}}'
              ;;
          esac
        done
        """, policy: LocalMCPTransportPolicy(handshake: optimistic ? .optimisticInitialized : .standard))
        try await withConnection(of: client) {
            _ = try await client.listTools()

            let request = try #require(
                JSONSerialization.jsonObject(with: Data(contentsOf: initializeURL)) as? [String: Any]
            )
            let params = try #require(request["params"] as? [String: Any])
            let clientInfo = try #require(params["clientInfo"] as? [String: Any])
            #expect(clientInfo["name"] as? String == "ZenCODE")
            #expect(clientInfo["version"] as? String == "1.0")
        }
    }

    @Test
    func standardPolicyLeavesServerErrorsGeneric() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-server-error-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let executableURL = rootURL.appendingPathComponent("mcp-fixture")
        let client = try mcpFixtureClient(at: executableURL, script: mcpFixtureScript(cases: """
            *tools*list*)
              printf '%s\n' '{"jsonrpc":"2.0","id":'"$id"',"error":{"code":-32000,"message":"Internal error"}}'
              ;;
        """))
        try await withConnection(of: client) {
            do {
                _ = try await client.listTools()
                Issue.record("Expected the MCP server error to fail tools/list.")
            } catch let error as MCPClientError {
                guard case let .serverError(code, message) = error else {
                    Issue.record("The standard MCP policy unexpectedly classified a server error.")
                    return
                }
                #expect(code == -32000)
                #expect(message == "Internal error")
            }
        }
    }

    @Test
    func staleReaderGenerationCannotMutateTheCurrentConnection() async {
        let client = MCPClient(
            configuration: MCPServerConfiguration(
                executablePath: "/usr/bin/false",
                arguments: [],
                environment: [:]
            ),
            localTransportPolicy: LocalMCPTransportPolicy(
                errorClassifier: { event in
                    switch event.kind {
                    case .diagnostic:
                        .authorizationRequired(service: "fixture", message: event.message)
                    default:
                        nil
                    }
                }
            )
        )
        let currentConnectionID = UUID()
        let staleConnectionID = UUID()
        await client.setActiveConnectionIDForTesting(currentConnectionID)
        await client.setDiagnosticMonitorConnectionIDForTesting(currentConnectionID)

        await client.handleStdoutChunk(
            Data("stale stdout".utf8),
            connectionID: staleConnectionID
        )
        await client.handleStderrChunk(
            Data("stale stderr".utf8),
            connectionID: staleConnectionID
        )
        await client.handleDiagnosticLine("stale diagnostic", connectionID: staleConnectionID)

        #expect(await client.buffer.isEmpty)
        #expect(await client.stderrBuffer.isEmpty)
        #expect(await client.terminalBridgeError == nil)
        #expect(await client.shouldStopReaderAfterProcessTermination(
            connectionID: staleConnectionID
        ))
        #expect(!(await client.shouldStopReaderAfterProcessTermination(
            connectionID: currentConnectionID
        )))
    }

    @Test
    func bridgeExitAfterFinalResponseReleasesLocalReaders() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-reader-exit-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let executableURL = rootURL.appendingPathComponent("mcp-fixture")
        let descendantPIDURL = rootURL.appendingPathComponent("descendant.pid")
        defer {
            terminateFixtureProcess(recordedAt: descendantPIDURL)
        }
        let client = try mcpFixtureClient(at: executableURL, script: mcpFixtureScript(cases: """
            *tools*list*)
              printf '%s\n' '{"jsonrpc":"2.0","id":'"$id"',"result":{"tools":[]}}'
              /usr/bin/yes &
              printf '%s\n' "$!" > "\(descendantPIDURL.path)"
              exit 0
              ;;
        """))
        try await withConnection(of: client) {
            _ = try await client.listTools()
            await expectLocalBridgeReleased(client)
        }
    }

    @Test
    func classifiedBridgeErrorReleasesLocalReaders() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-reader-policy-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let executableURL = rootURL.appendingPathComponent("mcp-fixture")
        let descendantPIDURL = rootURL.appendingPathComponent("descendant.pid")
        defer {
            terminateFixtureProcess(recordedAt: descendantPIDURL)
        }
        let policy = LocalMCPTransportPolicy(
            errorClassifier: { event in
                switch event.kind {
                case .serverError where event.message == "fixture policy failure":
                    .authorizationRequired(service: "fixture", message: event.message)
                default:
                    nil
                }
            }
        )
        let client = try mcpFixtureClient(at: executableURL, script: mcpFixtureScript(cases: """
            *tools*list*)
              printf '%s\n' '{"jsonrpc":"2.0","id":'"$id"',"error":{"code":-32000,"message":"fixture policy failure"}}'
              /bin/sleep 30 &
              printf '%s\n' "$!" > "\(descendantPIDURL.path)"
              exit 0
              ;;
        """), policy: policy)
        try await withConnection(of: client) {
            do {
                _ = try await client.listTools()
                Issue.record("Expected the classified MCP error to fail tools/list.")
            } catch let error as MCPClientError {
                guard case let .authorizationRequired(service, message) = error else {
                    Issue.record("Unexpected classified MCP error: \(error.localizedDescription)")
                    return
                }
                #expect(service == "fixture")
                #expect(message == "fixture policy failure")
            }
            await expectLocalBridgeReleased(client)
        }
    }
    #endif
}

#if os(macOS)
private extension MCPClient {
    func setActiveConnectionIDForTesting(_ connectionID: UUID) {
        activeConnectionID = connectionID
    }

    func setDiagnosticMonitorConnectionIDForTesting(_ connectionID: UUID) {
        diagnosticMonitorConnectionID = connectionID
    }
}

/// The bridge exited and the client let go of its process, handles and readers.
private func expectLocalBridgeReleased(_ client: MCPClient) async {
    #expect(await waitForLocalBridgeTermination(client))
    #expect(await client.process == nil)
    #expect(await client.inputHandle == nil)
    #expect(await client.outputHandle == nil)
    #expect(await client.errorHandle == nil)
    #expect(await client.readLoopTask == nil)
    #expect(await client.errorLoopTask == nil)
}

private func waitForLocalBridgeTermination(_ client: MCPClient) async -> Bool {
    for _ in 0..<3_000 {
        if await client.process == nil {
            return true
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
}

private func terminateFixtureProcess(recordedAt pidURL: URL) {
    guard let rawPID = try? String(contentsOf: pidURL, encoding: .utf8),
          let pid = Int32(rawPID.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        return
    }
    _ = Darwin.kill(pid, SIGTERM)
}
#endif
