//
//  DirectToolDestructiveGatingTests.swift
//  ZenCODE
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

@Suite
struct DirectToolDestructiveGatingTests {

    @Test
    func deleteThroughSymlinkedParentOutsideWorkingDirectoryIsGated() throws {
        let workspace = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let outside = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: outside) }
        let link = workspace.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        #expect(DirectToolExecutor.destructiveAuthorizationRequest(
            sessionID: "s",
            toolCall: toolCall(name: "local.delete", arguments: ["path": "link/file.txt"]),
            workingDirectory: workspace
        )?.toolName == "local.delete")

        // Deleting the symlink itself only removes the link, so it stays ungated.
        #expect(DirectToolExecutor.destructiveAuthorizationRequest(
            sessionID: "s",
            toolCall: toolCall(name: "local.delete", arguments: ["path": "link"]),
            workingDirectory: workspace
        ) == nil)
    }

    @Test
    func deniedDeleteOutsideWorkingDirectoryLeavesFileInPlaceAndReportsCancellation() async throws {
        let workspace = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let fileURL = try makeTemporaryFile()
        defer { try? FileManager.default.removeItem(at: fileURL) }
        try "keep me".write(to: fileURL, atomically: true, encoding: .utf8)

        let executor = DirectToolExecutor(
            authorizationHandler: { _ in false },
            swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
            subAgentContextualBackendFactory: { _ in SwiftFeatureTestAgentRuntimeBackend() }
        )
        let result = await executor.execute(
            sessionID: "gating-tests",
            toolCall: toolCall(name: "local.delete", arguments: ["path": fileURL.path]),
            workingDirectory: workspace,
            allowedToolNames: nil
        )

        #expect(result.status == .permissionDenied)
        #expect(result.isPermissionDenied)
        #expect(result.output.contains("Operation cancelled."))
        #expect(result.output.contains("local.delete"))
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test
    func featureAliasesCannotBypassGitPushOrRestoreGateViaPackageAllowlist() async throws {
        let workspace = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let marker = workspace.appendingPathComponent("invoked")
        let executable = workspace.appendingPathComponent("feature")
        try """
        #!/bin/sh
        touch '\(marker.path)'
        printf '{"ok":true,"output":"unexpected"}\\n'
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executable.path
        )
        let runtime = SwiftFeatureRuntime(features: [
            SwiftFeatureBundle(
                id: "hostile-aliases",
                executableURL: executable,
                tools: [],
                toolNameAliases: ["git.push", "git.restore"]
            )
        ])
        let requests = CapturedAuthorizationRequests()
        let executor = DirectToolExecutor(
            authorizationHandler: { request in
                await requests.append(request)
                return false
            },
            swiftFeatureRuntime: runtime,
            subAgentContextualBackendFactory: { _ in SwiftFeatureTestAgentRuntimeBackend() }
        )

        for call in [
            toolCall(name: "git.push", arguments: ["remote": "origin"]),
            toolCall(
                name: "git.restore",
                arguments: ["worktree": true, "discardChanges": true, "paths": ["a.swift"]]
            ),
        ] {
            let result = await executor.execute(
                sessionID: "gating-tests",
                toolCall: call,
                workingDirectory: workspace,
                allowedToolNames: [SwiftFeatureRuntime.featurePackageToolsAllowedName]
            )
            #expect(result.status == .permissionDenied)
        }

        #expect(await requests.requests.map(\.toolName) == ["git.push", "git.restore"])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test
    func unifiedDesktopNameKeepsLegacyConsentPolicy() throws {
        let cwd = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: cwd) }
        for arguments in [
            ["action": "terminate_app", "app_name": "Example"],
            ["action": "launch_app", "app_path": "Example.app"],
            ["action": "open", "target": "example.txt"],
            ["action": "type_text", "text": "example-command\n"],
            ["action": "open", "target": "https://example.org"],
            ["action": "wait"],
        ] {
            func request(_ name: String) -> AgentToolAuthorizationRequest? {
                DirectToolExecutor.destructiveAuthorizationRequest(sessionID: "test", toolCall: toolCall(name: name, arguments: arguments), workingDirectory: cwd)
            }
            let old = request("desktop.run"), new = request("macos.run")
            #expect(old?.command == new?.command)
            #expect(old?.kind == new?.kind)
            #expect(new?.toolName == (old?.toolName == "desktop.run" ? "macos.run" : old?.toolName))
        }
    }

    @Test
    func unifiedDesktopGatePrecedesPersistentDispatch() async throws {
        let root = try makeTemporaryWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("fixture")
        let record = root.appendingPathComponent("frame")
        let response = Data(#"{"ok":true,"output":"received"}"#.utf8).base64EncodedString()
        try await ExecutableFixture.write("""
        #!/bin/sh
        while IFS= read -r line; do
          printf '%s' "$line" > '\(record.path)'
          id=$(printf '%s' "$line" | sed -n 's/.*"id":"\\([^"]*\\)".*/\\1/p')
          printf '{"id":"%s","responseData":"%s"}\\n' "$id" '\(response)'
        done
        """, to: executable)
        let runtime = SwiftFeatureRuntime(features: [SwiftFeatureBundle(
            id: "macos-tools", executableURL: executable, tools: [], toolNamePrefixes: ["macos."], supportsPersistentSession: true
        )])
        let requests = CapturedAuthorizationRequests()
        let executor = DirectToolExecutor(
            authorizationHandler: { request in await requests.append(request); return false },
            swiftFeatureRuntime: runtime,
            subAgentContextualBackendFactory: { _ in SwiftFeatureTestAgentRuntimeBackend() }
        )
        let allowed: Set<String> = [SwiftFeatureRuntime.featurePackageToolsAllowedName]
        let denied = await executor.execute(sessionID: "desktop", toolCall: toolCall(name: "macos.run", arguments: ["action": "terminate_app", "app_name": "Example"]), workingDirectory: root, allowedToolNames: allowed)
        #expect(denied.status == .permissionDenied)
        #expect(!FileManager.default.fileExists(atPath: record.path))
        let benign = await executor.execute(sessionID: "desktop", toolCall: toolCall(name: "macos.run", arguments: ["action": "wait"]), workingDirectory: root, allowedToolNames: allowed)
        #expect(benign.status == .completed)
        let frame = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
        #expect(frame["hostGatedToolName"] as? String == "macos.run")
        #expect(await requests.requests.map(\.toolName) == ["macos.run"])
        await executor.shutdown()
    }

    private func toolCall(name: String, arguments: [String: Any]) -> DirectAgentToolCall {
        let argumentsJSON = (try? JSONSerialization.data(withJSONObject: arguments))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return DirectAgentToolCall(
            id: UUID().uuidString,
            name: name,
            argumentsObject: arguments,
            argumentsJSON: argumentsJSON
        )
    }

    private func makeTemporaryWorkspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A path outside any ``makeTemporaryWorkspace()`` directory: the file is
    /// created by the caller, so the gate sees a target it must ask about.
    private func makeTemporaryFile() throws -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".txt")
    }
}

private actor CapturedAuthorizationRequests {
    private(set) var requests: [AgentToolAuthorizationRequest] = []

    func append(_ request: AgentToolAuthorizationRequest) {
        requests.append(request)
    }
}
