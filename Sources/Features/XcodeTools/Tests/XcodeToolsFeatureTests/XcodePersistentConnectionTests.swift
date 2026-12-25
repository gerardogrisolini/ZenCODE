//
//  XcodePersistentConnectionTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  What keeps the one bridge connection of a session alive, checked with a fake
//  bridge that records each start: Xcode asks for the consent at every start.
//

import FeatureKit
import FeatureMCPBridgeKit
import Foundation
import Testing
@testable import XcodeToolsFeature

@Suite(.timeLimit(.minutes(2)))
struct XcodePersistentConnectionTests {
    /// The tool returns text that reads like a refused consent.
    @Test
    func aResultThatQuotesABridgeErrorKeepsTheConnection() async throws {
        try await FakeBridge.withSession { bridge, session in
            let quote = try await bridge.call("FixtureQuote", on: session)
            #expect(quote.contains("bridgeerror code=1"))
            try await bridge.expectStillConnected(session)
        }
    }

    @Test
    func anOrdinaryToolErrorKeepsTheConnectionAndItsOwnMessage() async throws {
        try await FakeBridge.withSession { bridge, session in
            for tool in ["FixtureCancelled", "FixtureRejected"] {
                let error = await #expect(throws: MCPClientError.self) {
                    _ = try await bridge.call(tool, on: session)
                }
                let toolError = try #require(error)
                let mapped = XcodeFeatureConfiguration().mapError(toolError)
                #expect(!(mapped is XcodeFeatureError))
                #expect(mapped.localizedDescription.contains("The build was"))
            }
            try await bridge.expectStillConnected(session)
        }
    }

    @Test
    func diagnosticsWrittenDuringAToolCallKeepTheConnection() async throws {
        try await FakeBridge.withSession { bridge, session in
            let noisy = try await bridge.call("FixtureNoisy", on: session)
            #expect(noisy == "noisy")
            try await bridge.expectStillConnected(session)
        }
    }

    @Test
    func aRefusedConsentIsStillReported() async throws {
        try await FakeBridge.withSession { bridge, session in
            let error = await #expect(throws: MCPClientError.self) {
                _ = try await bridge.call("FixtureRefused", on: session)
            }
            let refusal = try #require(error)
            #expect(XcodeFeatureConfiguration().mapError(refusal) as? XcodeFeatureError == .consentDenied)
        }
        try await FakeBridge.withSession(list: "refused") { _, session in
            let error = await #expect(throws: MCPClientError.self) {
                _ = try await session.listTools()
            }
            let refusal = try #require(error)
            #expect(XcodeFeatureConfiguration().mapError(refusal) as? XcodeFeatureError == .consentDenied)
        }
    }

    /// The first discovery is cancelled while Xcode shows its dialog. The user
    /// approves during the second one, so the bridge answers both, the abandoned
    /// request first.
    @Test
    func aCancelledDiscoveryLeavesItsConsentRequestToTheNextOne() async throws {
        try await FakeBridge.withSession(list: "late") { bridge, session in
            let first = Task { try await session.listTools() }
            #expect(try await bridge.waitForListRequests(1))
            first.cancel()
            await #expect(throws: CancellationError.self) { try await first.value }

            let tools = try await session.listTools()
            #expect(tools.map(\.name) == ["xcode.FixturePlain"])
            try await bridge.expectStillConnected(session)
        }
    }
}

/// A shell script in the place of `mcpbridge`.
private struct FakeBridge {
    private let root: URL

    /// Runs `body` with a session on a new fake bridge. `list` is how it answers
    /// `tools/list`: `refused`, or `late` for both requests once the second came.
    static func withSession(
        list: String = "late",
        _ body: (FakeBridge, XcodePersistentMCPFeatureSession) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("xcode-fake-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("bridge.sh")
        try Data(source.utf8).write(to: script)

        let bridge = FakeBridge(root: root)
        // The shell reads the script: a file just written is never executed.
        let session = XcodePersistentMCPFeatureSession(
            configuration: MCPServerConfiguration(
                executablePath: "/bin/sh",
                arguments: [script.path, root.path, list],
                environment: [:]
            ),
            toolNamePrefix: "xcode."
        )
        do {
            try await body(bridge, session)
        } catch {
            await session.shutdown()
            throw error
        }
        await session.shutdown()
    }

    /// The session answers another call, on the bridge it started first.
    func expectStillConnected(
        _ session: XcodePersistentMCPFeatureSession,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let answer = try await call("FixturePlain", on: session)
        let starts = try lineCount("starts")
        #expect(answer == "plain", sourceLocation: sourceLocation)
        #expect(starts == 1, sourceLocation: sourceLocation)
    }

    /// Polls until the bridge has read `count` requests of `tools/list`; a timeout
    /// only bounds a failure.
    func waitForListRequests(_ count: Int) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while (try? lineCount("lists")) != count {
            guard ContinuousClock.now < deadline else {
                return false
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    func call(_ tool: String, on session: XcodePersistentMCPFeatureSession) async throws -> String {
        try await session.invoke(toolName: "xcode.\(tool)", inputData: Data("{}".utf8))
    }

    private func lineCount(_ file: String) throws -> Int {
        try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8).split(separator: "\n").count
    }

    private static let source = #"""
    echo started >> "$1/starts"
    text() { printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"%s"}]}}\n' "$id" "$1"; }
    failure() { printf '{"jsonrpc":"2.0","id":%s,"error":{"code":%s,"message":"%s"}}\n' "$id" "$1" "$2"; }
    tools() { printf '{"jsonrpc":"2.0","id":%s,"result":{"tools":[{"name":"FixturePlain"}]}}\n' "$1"; }
    abandoned=
    while IFS= read -r line; do
      id=$(printf '%s\n' "$line" | sed -n 's/.*"id"[[:space:]]*:[[:space:]]*\([0-9]*\).*/\1/p')
      case "$line" in
        *notifications*) ;;
        *initialize*)
          printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":"2024-11-05","capabilities":{}}}\n' "$id" ;;
        *tools*list*)
          echo "$id" >> "$1/lists"
          if [ "$2" = refused ]; then
            failure 1 "The operation could not be completed."
          elif [ -z "$abandoned" ]; then
            abandoned=$id
          else
            tools "$abandoned"
            tools "$id"
          fi ;;
        *FixturePlain*) text plain ;;
        *FixtureQuote*) text "log: bridgeerror code=1" ;;
        *FixtureNoisy*) echo "Permission denied" >&2; sleep 0.2; text noisy ;;
        *FixtureCancelled*) failure -32603 "The build was cancelled." ;;
        *FixtureRejected*) failure -32603 "The build was rejected." ;;
        *FixtureRefused*) failure 1 "The operation could not be completed." ;;
      esac
    done
    """#
}
