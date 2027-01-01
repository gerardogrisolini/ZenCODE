//
//  SessionToolHostTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  Who is offered the `sessions.*` tools: only the executor of a root session
//  whose runner has a host. When running them asks the user's consent: only
//  under a read-only grant. And what the host says of them in the system
//  prompt.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

@Suite
struct SessionToolHostTests {
    private static let toolNames = Set(SessionTool.allCases.map(\.rawValue))

    @Test
    func theRootExecutorOffersAndRunsTheHostsToolsWithoutAskingConsent() async throws {
        let calls = SessionCallRecorder()
        let consent = ConsentRequestRecorder(answer: false)
        let host = calls.host
        try await Self.withWorkspace { workspace in
            let executor = Self.executor(host: host, consent: consent)
            let offered = await executor.descriptors(sessionID: "session").map(\.name)
            #expect(Self.toolNames.count == 9 && Self.toolNames.isSubset(of: offered))

            let result = await Self.send(to: executor, in: workspace)
            #expect(result.status == .completed)
            #expect(result.output == "sent hi")
            #expect(consent.requests.isEmpty)

            let unhosted = Self.executor(host: nil, consent: consent)
            let unoffered = await unhosted.descriptors(sessionID: "session").map(\.name)
            #expect(Self.toolNames.isDisjoint(with: unoffered))
            #expect(await Self.send(to: unhosted, in: workspace).status == .failed)
            #expect(calls.tools == [.send])
        }
    }

    @Test
    func underAReadOnlyGrantOpeningASessionRunsOnlyWithTheUsersApproval() async throws {
        let calls = SessionCallRecorder()
        let consent = ConsentRequestRecorder(answer: false)
        let host = calls.host
        try await Self.withWorkspace { workspace in
            let open = DirectAgentToolCall(
                id: "call",
                name: SessionTool.open.rawValue,
                argumentsObject: ["project": "site", "prompt": "hi"],
                argumentsJSON: #"{"project":"site","prompt":"hi"}"#
            )
            func run(asking recorder: ConsentRequestRecorder?, grant: Set<String>) async -> DirectAgentToolResult {
                await Self.executor(host: host, consent: recorder).execute(
                    sessionID: "session",
                    toolCall: open,
                    workingDirectory: workspace,
                    allowedToolNames: grant
                )
            }
            let readOnly = Self.toolNames.union([ReadOnlyToolGrant.marker])

            // Refused when the user says no, and when there is nobody to ask.
            #expect(await run(asking: consent, grant: readOnly).status == .permissionDenied)
            #expect(consent.requests.map(\.command) == [#"sessions.open {"project":"site","prompt":"hi"}"#])
            #expect(await run(asking: nil, grant: readOnly).status == .permissionDenied)
            #expect(calls.tools.isEmpty)

            #expect(await run(asking: consent, grant: Self.toolNames).status == .completed)
            #expect(consent.requests.count == 1)
            #expect(calls.tools == [.open])
        }
    }

    @Test
    func aDelegatedExecutorNeitherOffersNorRunsThem() async throws {
        let calls = SessionCallRecorder()
        let host = calls.host
        try await Self.withWorkspace { workspace in
            let executor = Self.executor(host: host, isSubAgent: true)
            let offered = await executor.descriptors(allowedToolNames: nil, sessionID: "session").map(\.name)
            #expect(Self.toolNames.isDisjoint(with: offered))
            #expect(await Self.send(to: executor, in: workspace).status == .failed)
            #expect(calls.tools.isEmpty)
        }
    }

    @Test
    func aReadOnlyProfileKeepsTheSessionTools() {
        let host = SessionToolHost { _ in "" }
        let items = TerminalToolSelectionCatalog.items(
            featureStatuses: [],
            sessionToolDescriptors: host.descriptors
        )
        let profile = AgentProfile(
            id: "reader", name: "Reader", readOnly: true, role: .generic, tools: ["sessions", "files"]
        )
        let keys = ChatSessionController.toolSelectionKeys(from: profile.tools, items: items)
        let allowed = profile.resolvedAllowedToolNames(
            TerminalToolSelectionCatalog.allowedToolNames(for: keys, items: items)
        )

        #expect(allowed.contains(ReadOnlyToolGrant.marker))
        #expect(allowed.isSuperset(of: Self.toolNames))
    }

    @Test
    func theHostsInstructionsAreInTheSystemPromptOnlyWithTheGroupSelected() async throws {
        let instructions = "Guide the other sessions."
        try await ChatFixture.run { fixture in
            let controller = try fixture.makeController(
                sessionToolHost: SessionToolHost(surface: .terminal, instructions: instructions) { _ in "" }
            )
            func systemPrompt(selecting keys: Set<String>) async -> String {
                _ = await controller.selectTools(keys: keys)
                return await controller.currentSessionConfiguration(responseLanguageSection: nil).systemPrompt ?? ""
            }

            #expect(await systemPrompt(selecting: ["sessions"]).contains(instructions))
            #expect(await !systemPrompt(selecting: ["files"]).contains(instructions))
        }
    }

    @Test
    func aProfileWithTheGroupGetsNoToolWithoutAHost() {
        let profile = AgentProfile(id: "guide", name: "Guide", role: .generic, tools: ["sessions"])
        let items = TerminalToolSelectionCatalog.items(featureStatuses: [])

        #expect(ChatSessionController.toolSelectionKeys(from: profile.tools, items: items).isEmpty)
        #expect(profile.allowedToolNames(featureStatuses: []).isEmpty)
    }

    private static func executor(
        host: SessionToolHost?,
        consent: ConsentRequestRecorder? = nil,
        isSubAgent: Bool = false
    ) -> DirectToolExecutor {
        DirectToolExecutor(
            authorizationHandler: consent?.handler,
            swiftFeatureRuntime: SwiftFeatureRuntime(features: []),
            toolCallHistory: nil,
            sessionToolHost: host,
            toolExecutionContext: ToolExecutionContext(isSubAgent: isSubAgent),
            subAgentContextualBackendFactory: DirectSubAgentRuntime.unavailableContextualBackendFactory
        )
    }

    private static func send(to executor: DirectToolExecutor, in workspace: URL) async -> DirectAgentToolResult {
        await executor.execute(
            sessionID: "session",
            toolCall: DirectAgentToolCall(
                id: "call",
                name: SessionTool.send.rawValue,
                argumentsObject: ["session": "a1", "text": "hi"],
                argumentsJSON: #"{"session":"a1","text":"hi"}"#
            ),
            workingDirectory: workspace
        )
    }

    /// Runs `body` in a temporary workspace, away from the user's settings.
    private static func withWorkspace(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-tools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await AppStorageDirectory.withSupportDirectoryURL(root.appendingPathComponent("support")) {
            try await body(root)
        }
    }
}

/// A host that keeps the tools it is asked to run and answers with their text.
private final class SessionCallRecorder: Sendable {
    private let recorded = Mutex<[SessionTool]>([])

    var tools: [SessionTool] {
        recorded.withLock { $0 }
    }

    var host: SessionToolHost {
        SessionToolHost { call in
            self.recorded.withLock { $0.append(call.tool) }
            return "sent \(try call.arguments.text("text") ?? "")"
        }
    }
}
