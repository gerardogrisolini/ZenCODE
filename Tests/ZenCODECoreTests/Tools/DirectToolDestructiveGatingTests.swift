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
