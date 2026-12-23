//
//  MCPFixtureSupport.swift
//  ZenCODE
//

import FeatureMCPBridgeKit
import Foundation

/// A shell MCP server. It answers `initialize` and handles every other line with `cases`: branches of the
/// shell `case` on `$line`, with the id of the request in `$id`.
func mcpFixtureScript(cases: String = "") -> String {
    let branches = cases.isEmpty ? "" : cases + "\n"
    return """
    #!/bin/sh
    while IFS= read -r line; do
      id=$(printf '%s\n' "$line" | sed -n 's/.*"id"[[:space:]]*:[[:space:]]*\\([^,}]*\\).*/\\1/p')
      case "$line" in
        *notifications/initialized*)
          ;;
        *initialize*)
          printf '%s\n' '{"jsonrpc":"2.0","id":'"$id"',"result":{"protocolVersion":"2024-11-05","capabilities":{},"serverInfo":{"name":"fixture","version":"1"}}}'
          ;;
    \(branches)  esac
    done
    """
}

/// Connects `client`, runs `body` and disconnects, also when `body` throws.
func withConnection(of client: MCPClient, _ body: () async throws -> Void) async throws {
    do {
        try await client.connect()
        try await body()
    } catch {
        await client.disconnect()
        throw error
    }
    await client.disconnect()
}

/// Writes `script` as an executable at `executableURL` and returns a client
/// that launches it as its MCP server.
func mcpFixtureClient(
    at executableURL: URL,
    script: String,
    policy: LocalMCPTransportPolicy = .standard
) throws -> MCPClient {
    try script.write(to: executableURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
    return MCPClient(
        configuration: MCPServerConfiguration(executablePath: executableURL.path, arguments: [], environment: [:]),
        localTransportPolicy: policy
    )
}
