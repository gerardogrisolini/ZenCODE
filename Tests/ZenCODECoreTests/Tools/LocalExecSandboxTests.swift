//
//  LocalExecSandboxTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/01/27.
//
//  Which commands of `local.exec` run in the sandbox, which ones wait for the
//  user, and where a sandboxed one can write. What the sandbox itself allows is in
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
    // MARK: - Sandbox or consent

    /// Writes in the workspace, and outside of it where only an unconfined command
    /// can.
    private static let command = "echo a > file; echo a > ../outside/file; echo a > done"

    @Test(arguments: [false, true])
    func aCommandNobodyApprovedRunsInTheSandboxAndNobodyIsAsked(inBackground: Bool) async throws {
        let host = AnsweringConsentHost(.allowAlways)
        try await Fixture.run(askingOn: host) { fixture in
            try await fixture.exec(Self.command, inBackground: inBackground)
            #expect(await fixture.ranConfined())
            #expect(host.requests.isEmpty)
        }
    }

    /// The "Always" is given to the command that leaves the sandbox, and covers it
    /// without that argument too.
    @Test(arguments: [false, true])
    func anAlwaysRunsTheCommandOutsideTheSandboxWithoutAsking(inBackground: Bool) async throws {
        let approving = AnsweringConsentHost(.allowAlways)
        let refusing = AnsweringConsentHost(.denyOnce)
        try await Fixture.run(askingOn: approving) { fixture in
            try await fixture.exec(Self.command, unsandboxed: true)
            #expect(approving.requests.count == 1)

            let later = fixture.asking(on: refusing)
            for directory in ["one", "outside"] { try fixture.empty(directory) }
            try await later.exec(Self.command, inBackground: inBackground)
            #expect(await later.ranUnconfined())
            #expect(refusing.requests.isEmpty)
            await later.executor.shutdown()
        }
    }

    @Test(arguments: [ChatConsentDecision.denyOnce, .allowOnce])
    func aCommandThatLeavesTheSandboxWaitsForTheUser(decision: ChatConsentDecision) async throws {
        let host = AnsweringConsentHost(decision)
        try await Fixture.run(askingOn: host) { fixture in
            if decision == .allowOnce {
                try await fixture.exec(Self.command, unsandboxed: true)
                #expect(await fixture.ranUnconfined())
            } else {
                await #expect(throws: DirectToolExecutor.DirectToolExecutorError.self) {
                    try await fixture.exec(Self.command, unsandboxed: true)
                }
                #expect(fixture.ranNothing)
            }
            #expect(host.requests.count == 1)
            #expect(host.requests.first?.command == Self.command)
            #expect(host.requests.first?.title.hasSuffix(" outside the sandbox") == true)
        }
    }

    /// Full access, or a host that asks the user in its own way.
    @Test(arguments: [false, true])
    func aHandlerThatIgnoresTheCheckDecides(approves: Bool) async throws {
        try await Fixture.run(authorizationHandler: { _ in approves }) { fixture in
            if approves {
                try await fixture.exec(Self.command)
                #expect(await fixture.ranUnconfined())
            } else {
                await #expect(throws: DirectToolExecutor.DirectToolExecutorError.self) {
                    try await fixture.exec(Self.command)
                }
                #expect(fixture.ranNothing)
            }
        }
    }

    @Test(arguments: [ChatConsentDecision.denyOnce, .allowOnce])
    func withTheSandboxOffEveryCommandWaitsForTheUser(decision: ChatConsentDecision) async throws {
        let host = AnsweringConsentHost(decision)
        try await Fixture.run(askingOn: host) { fixture in
            try AgentSettingsManifestStore.save(AgentSettingsManifest(models: [], commandSandboxEnabled: false))
            if decision == .allowOnce {
                try await fixture.exec(Self.command)
                #expect(await fixture.ranUnconfined())
            } else {
                await #expect(throws: DirectToolExecutor.DirectToolExecutorError.self) {
                    try await fixture.exec(Self.command)
                }
                #expect(fixture.ranNothing)
            }
            #expect(host.requests.count == 1)
            #expect(host.requests.first?.title.contains("sandbox") == false)
        }
    }

    // MARK: - Where a sandboxed command writes

    @Test(arguments: [false, true])
    func aCommandWritesOnlyInTheWorkspace(inBackground: Bool) async throws {
        try await Fixture.run { fixture in
            try await fixture.exec(Self.command, inBackground: inBackground)
            #expect(await fixture.ranConfined())
            #expect(fixture.names(in: "one") == ["done", "file"])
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
    let executor: DirectToolExecutor
    private let support: URL

    private init(support: URL, authorizationHandler: AgentToolAuthorizationHandler?) {
        self.support = support
        executor = DirectToolExecutor(
            authorizationHandler: authorizationHandler,
            toolCallHistory: nil,
            sandboxHelperExecutable: SandboxTestSupport.helperExecutable,
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
    }

    /// Without a handler nobody approves a command, so each one is sandboxed
    /// unless its call asks to leave the sandbox.
    static func run(
        authorizationHandler: AgentToolAuthorizationHandler? = nil,
        _ body: (Fixture) async throws -> Void
    ) async throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-exec-sandbox-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let fixture = Fixture(support: support, authorizationHandler: authorizationHandler)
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

    /// With the consent of the channels of ZenCODE, which `host` asks for.
    static func run(
        askingOn host: AnsweringConsentHost,
        _ body: (Fixture) async throws -> Void
    ) async throws {
        try await run(authorizationHandler: handler(askingOn: host), body)
    }

    /// The same directories after a restart, with another host.
    func asking(on host: AnsweringConsentHost) -> Fixture {
        Fixture(support: support, authorizationHandler: Self.handler(askingOn: host))
    }

    private static func handler(askingOn host: AnsweringConsentHost) -> AgentToolAuthorizationHandler {
        let authorizer = ChatToolConsentAuthorizer(host: host)
        return { await authorizer.authorize($0) }
    }

    /// What `LocalExecSandboxTests.command` left behind.
    func ranConfined() async -> Bool {
        await eventuallyHolds { names(in: "one").contains("done") } && names(in: "outside").isEmpty
    }

    func ranUnconfined() async -> Bool {
        await eventuallyHolds { names(in: "one").contains("done") } && names(in: "outside") == ["file"]
    }

    var ranNothing: Bool {
        names(in: "one").isEmpty && names(in: "outside").isEmpty
    }

    func empty(_ directory: String) throws {
        for name in names(in: directory) {
            try FileManager.default.removeItem(at: self.directory(directory).appendingPathComponent(name))
        }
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
        unsandboxed: Bool = false,
        startingIn directory: String = ".",
        session: String = "one"
    ) async throws {
        _ = try await executor.localExecOutput(
            sessionID: session,
            toolCall: DirectAgentToolCall(
                id: "call",
                name: "local.exec",
                argumentsObject: [
                    "command": command, "background": inBackground, "unsandboxed": unsandboxed,
                    "workingDirectory": directory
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
