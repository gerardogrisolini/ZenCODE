//
//  LocalExecSandboxTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/01/27.
//
//  Where the commands of `local.exec` can write, with every request approved, as
//  full access does. What the sandbox itself allows is in
//  `FeatureProcessSandboxTests`.
//

#if os(macOS) || os(Linux)
import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite(.startsASandbox)
struct LocalExecSandboxTests {
    @Test(arguments: [false, true])
    func aCommandWritesOnlyInTheWorkspace(inBackground: Bool) async throws {
        try await Fixture.run { fixture in
            try await fixture.exec(
                "echo a > file; echo a > ../outside/file; echo a > done",
                inBackground: inBackground
            )
            #expect(await eventuallyHolds { fixture.names(in: "one").contains("done") })
            #expect(fixture.names(in: "one") == ["done", "file"])
            #expect(fixture.names(in: "outside").isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func theDirectoryACommandAsksForIsNotWritable(inBackground: Bool) async throws {
        try await Fixture.run { fixture in
            try await fixture.exec(
                "echo a > file; pwd > ../one/done",
                inBackground: inBackground,
                startingIn: fixture.directory("outside").path
            )
            #expect(await eventuallyHolds { !fixture.names(in: "one").isEmpty })
            #expect(fixture.names(in: "outside").isEmpty)
        }
    }

    /// The roots that a client added to a session are of that session only, also
    /// in the tasks that inherit them, where the delegated agents work.
    @Test
    func eachSessionWritesOnlyInItsOwnWorkspace() async throws {
        try await Fixture.run { fixture in
            let roots = SessionWorkspaceRoots(
                sessionID: "one", additionalDirectories: [fixture.directory("added")]
            )
            try await SessionWorkspaceRoots.$current.withValue(roots) {
                for session in ["one", "two", "one"] {
                    try await fixture.exec(
                        "for root in one two added; do echo a > ../$root/\(session); done", session: session
                    )
                }
            }
            #expect(fixture.names(in: "one") == ["one"])
            #expect(fixture.names(in: "two") == ["two"])
            #expect(fixture.names(in: "added") == ["one"])
        }
    }

    /// A link in the place of the workspace is not followed until the session
    /// closes.
    @Test
    func aSessionKeepsItsSandbox() async throws {
        try await Fixture.run { fixture in
            try await fixture.exec("true")
            let sandbox = await fixture.sandbox(ofSession: "one")

            let workspace = fixture.directory("one")
            try FileManager.default.removeItem(at: workspace)
            try FileManager.default.createSymbolicLink(
                at: workspace, withDestinationURL: fixture.directory("outside")
            )
            #expect(await fixture.sandbox(ofSession: "one") == sandbox)

            await fixture.executor.removeToolProviders(sessionID: "one")
            #expect(await fixture.sandbox(ofSession: "one") != sandbox)
        }
    }
}

/// An executor, and directories in the support directory: nothing there is
/// writable but a workspace, while the tests have no other directory outside of
/// the temporary ones, which every command may write.
private struct Fixture {
    let executor = DirectToolExecutor(
        authorizationHandler: { _ in true },
        toolCallHistory: nil,
        sandboxHelperExecutable: SandboxTestSupport.helperExecutable,
        subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
    )
    private let support: URL

    static func run(_ body: (Fixture) async throws -> Void) async throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-exec-sandbox-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let fixture = Fixture(support: support)
        for name in ["one", "two", "added", "outside"] {
            try FileManager.default.createDirectory(
                at: fixture.directory(name), withIntermediateDirectories: true
            )
        }
        try await AppStorageDirectory.withSupportDirectoryURL(support) {
            try await body(fixture)
        }
        await fixture.executor.shutdown()
    }

    func directory(_ name: String) -> URL {
        support.appendingPathComponent(name, isDirectory: true)
    }

    func names(in directory: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: self.directory(directory).path)) ?? []).sorted()
    }

    /// Runs `command` as `local.exec` of `session`, whose workspace has its name.
    /// Not through `execute`: a background command run there makes the evidence
    /// of every later file change of this process uncertain.
    func exec(
        _ command: String,
        inBackground: Bool = false,
        startingIn directory: String = ".",
        session: String = "one"
    ) async throws {
        _ = try await executor.localExecOutput(
            sessionID: session,
            toolCall: DirectAgentToolCall(
                id: "call",
                name: "local.exec",
                argumentsObject: [
                    "command": command, "background": inBackground, "workingDirectory": directory
                ],
                argumentsJSON: "{}"
            ),
            workingDirectory: self.directory(session)
        )
    }

    /// The one a command of `session` would run in.
    func sandbox(ofSession session: String) async -> FeatureProcessSandbox {
        var sandboxes = await executor.execSandboxes
        return sandboxes.sandbox(sessionID: session, workingDirectory: directory(session))
    }
}
#endif
