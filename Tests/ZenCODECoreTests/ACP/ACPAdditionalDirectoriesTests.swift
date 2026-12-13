//
//  ACPAdditionalDirectoriesTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  The standard ACP `sessionCapabilities.additionalDirectories`: the workspace
//  roots a client adds to a session with `additionalDirectories` of
//  `session/new`, `session/load`, and `session/resume`. The session's workspace
//  is `[cwd] + additionalDirectories`: it names them to the model, it is the
//  boundary `local.delete` asks consent outside of, and it belongs to the live
//  incarnation only.
//

import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

/// What the wire of one bridge received, to read the `initialize` answer.
private final class AdditionalDirectoriesWireRecorder: Sendable {
    private let messages = Mutex<[Data]>([])

    var sink: ACPWriter.Sink {
        { [self] data in
            messages.withLock { $0.append(data) }
        }
    }

    func response(id: Int) -> [String: Any]? {
        messages.withLock { raw in
            raw.compactMap { data in
                (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            }
        }
        .first { ($0["id"] as? NSNumber)?.intValue == id }
    }
}

/// A backend whose model records the workspace roots bound to the task of the
/// turn it is asked to run, which are the ones the tool layer reads.
private actor RootsCapturingACPBackend: AgentRuntimeBackend {
    private var turnRoots: [SessionWorkspaceRoots?] = []

    func createSession(
        id _: String,
        cwd _: String,
        systemPrompt _: String?,
        history _: [AgentRuntimeMessage],
        cacheKey _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func createSessionIfNeeded(
        id _: String,
        cwd _: String,
        systemPrompt _: String?,
        history _: [AgentRuntimeMessage],
        cacheKey _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func updateSessionOptions(
        id _: String,
        systemPrompt _: String?,
        allowedToolNames _: Set<String>?,
        thinkingSelection _: AgentThinkingSelection?,
        preserveThinking _: Bool
    ) {}

    func closeSession(id _: String) {}

    func shutdown() async {}

    func preloadModel(
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> String {
        "test-model"
    }

    func activeToolDescriptors() async -> [DirectToolDescriptor] {
        []
    }

    func sendPrompt(
        sessionID _: String,
        prompt _: String,
        attachments _: [AgentRuntimeAttachment],
        onEvent _: @escaping @Sendable (DirectAgentEvent) async -> Void
    ) async throws -> DirectAgentResponse {
        turnRoots.append(SessionWorkspaceRoots.current)
        return DirectAgentResponse(text: "ok", stopReason: "end_turn", modelID: "test-model")
    }

    func capturedTurnRoots() -> [SessionWorkspaceRoots?] {
        turnRoots
    }
}

/// The `additionalDirectories` of a request, from the JSON a client writes.
private func additionalDirectoriesValue(_ json: String) -> Any {
    guard let value = try? JSONSerialization.jsonObject(
        with: Data(json.utf8),
        options: [.fragmentsAllowed]
    ) else {
        Issue.record("The test JSON is invalid: \(json)")
        return NSNull()
    }
    return value
}

/// The `params` of a `session/new`, `session/load`, or `session/resume`. A new
/// value on every call, so a handler takes it as the client's request.
/// `additionalDirectories` is what the client sends, as it is: `nil` sends none.
private func additionalDirectoriesRequest(
    workspace: URL,
    sessionID: String? = nil,
    additionalDirectories: Any? = nil,
    withHistory: Bool = false
) -> [String: Any] {
    var params: [String: Any] = [
        "cwd": workspace.path,
        "mcpServers": [] as [Any]
    ]
    if let sessionID {
        params["sessionId"] = sessionID
    }
    if let additionalDirectories {
        params["additionalDirectories"] = additionalDirectories
    }
    if withHistory {
        params["history"] = [
            ["role": "user", "content": "Hello"],
            ["role": "assistant", "content": "Hi"]
        ] as [[String: Any]]
    }
    return params
}

private let additionalDirectoriesSectionHeading = "Additional workspace roots"

private extension ZenCODEACPBridge {
    func configurationForTesting(sessionID: String) -> AgentCoreSessionConfiguration? {
        sessions[sessionID]?.configuration
    }

    func additionalDirectoriesForTesting(sessionID: String) -> [URL]? {
        sessions[sessionID]?.additionalDirectories
    }

    func slotIDForTesting(sessionID: String) -> ChatSlotID? {
        sessions[sessionID]?.slotID
    }

    /// Routes the live session to `agent`, as a mention does, and returns what
    /// the session holds afterwards.
    func mentionForTesting(
        _ agent: AgentProfile,
        sessionID: String
    ) -> (configuration: AgentCoreSessionConfiguration, additionalDirectories: [URL])? {
        guard let epoch = sessions[sessionID]?.epoch,
              let session = applyACPAgentMention(agent, sessionID: sessionID, epoch: epoch) else {
            return nil
        }
        return (session.configuration, session.additionalDirectories)
    }

    /// The configuration a reconfiguration of the MCP servers writes: the prompt
    /// sections composed again for the grant the session has.
    func recomposedConfigurationForTesting(
        sessionID: String
    ) -> AgentCoreSessionConfiguration? {
        guard let session = sessions[sessionID] else {
            return nil
        }
        return reconfiguredLiveSessionConfiguration(
            of: session,
            allowedToolNames: session.configuration.allowedToolNames,
            history: session.configuration.history
        )
    }
}

extension ACPCompatibilityTests {
    /// Runs `body` with a support directory and a workspace of its own, never
    /// the real `~/.zencode`, next to the directories a client adds as roots.
    private func withAdditionalDirectoriesWorkspace(
        _ body: (URL, [URL]) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-additional-directories-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let extras = (0..<2).map { index in
            root.appendingPathComponent("zen-extra-root-\(index)-\(UUID().uuidString)", isDirectory: true)
        }
        for directory in [workspace] + extras {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        try await AppStorageDirectory.withSupportDirectoryURL(root) {
            try await body(workspace, extras)
        }
    }

    /// The path of `directory` as the session records its roots: standardized,
    /// with symlinks resolved, as `cwd` is.
    private func recordedPath(_ directory: URL) -> String {
        directory.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func makeAdditionalDirectoriesBridge(
        backend: (any AgentRuntimeBackend)? = nil
    ) throws -> ZenCODEACPBridge {
        let backend = backend ?? CapturingACPBackend()
        return try makeBridge(
            models: [
                AgentSettingsModelManifest(
                    id: "test-model",
                    kind: .remoteAPI,
                    modelID: "local/test-model"
                )
            ],
            backendFactory: { _, _ in backend },
            writer: ACPWriter(sink: { _ in })
        )
    }

    /// Opens a session with `session/new` and returns its configuration.
    private func openAdditionalDirectoriesSession(
        _ bridge: ZenCODEACPBridge,
        workspace: URL,
        additionalDirectories: [URL]? = nil
    ) async throws -> AgentCoreSessionConfiguration {
        let known = Set(await bridge.sessionConfigurationsForTesting().map(\.sessionID))
        try await bridge.newSession(
            id: nil,
            params: additionalDirectoriesRequest(
                workspace: workspace,
                additionalDirectories: additionalDirectories.map { $0.map(\.path) }
            )
        )
        let created = await bridge.sessionConfigurationsForTesting().filter {
            !known.contains($0.sessionID)
        }
        #expect(created.count == 1)
        return try #require(created.first)
    }

    /// The error a handler answers with, `nil` when it succeeds.
    private func additionalDirectoriesError(_ body: () async throws -> Void) async -> ACPError? {
        do {
            try await body()
            return nil
        } catch let error as ACPError {
            return error
        } catch {
            Issue.record("Unexpected error: \(error)")
            return nil
        }
    }

    // MARK: Capability

    @Test
    func initializeDeclaresTheAdditionalDirectoriesCapability() async throws {
        let recorder = AdditionalDirectoriesWireRecorder()
        let bridge = try makeBridge(
            models: [
                AgentSettingsModelManifest(id: "test-model", kind: .remoteAPI, modelID: "local/test-model")
            ],
            writer: ACPWriter(sink: recorder.sink)
        )

        await bridge.handleLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)

        let result = try #require(recorder.response(id: 1)?["result"] as? [String: Any])
        let agentCapabilities = try #require(result["agentCapabilities"] as? [String: Any])
        let sessionCapabilities = try #require(agentCapabilities["sessionCapabilities"] as? [String: Any])
        // The standard capability: an empty object, next to the others.
        let capability = try #require(sessionCapabilities["additionalDirectories"] as? [String: Any])
        #expect(capability.isEmpty)
        for existing in ["close", "delete", "list", "resume", "systemPrompt"] {
            #expect(sessionCapabilities[existing] != nil)
        }
        #expect(agentCapabilities["_meta"] == nil)
    }

    // MARK: Parsing

    @Test
    func theRootsAreReadFromTheStandardShapeOnly() throws {
        func roots(_ json: String?) throws -> [String] {
            var params: [String: Any] = [:]
            if let json {
                params["additionalDirectories"] = additionalDirectoriesValue(json)
            }
            return try ZenCODEACPBridge.additionalDirectories(from: params).map(\.path)
        }

        // Nothing asked: absent, `null`, and empty are the same, and `_meta` is
        // not read.
        #expect(try roots(nil).isEmpty)
        #expect(try roots("null").isEmpty)
        #expect(try roots("[]").isEmpty)
        let underMeta: [String: Any] = [
            "_meta": ["additionalDirectories": ["/tmp/x"]] as [String: Any]
        ]
        #expect(try ZenCODEACPBridge.additionalDirectories(from: underMeta).isEmpty)

        // Absolute paths, in the client's order, standardized, without
        // duplicates; the folders need not exist.
        let missing = "/tmp/zen-missing-\(UUID().uuidString)"
        #expect(try roots(#"["\#(missing)-b", "\#(missing)-a"]"#) == ["\(missing)-b", "\(missing)-a"])
        #expect(try roots(#"["\#(missing)/", "\#(missing)", "\#(missing)/sub/.."]"#) == [missing])
        #expect(try roots(#"["\#(missing)/a/../b"]"#) == ["\(missing)/b"])

        // Any other shape is `invalidParams`, whatever else the list holds.
        let malformed = [
            #""/tmp/x""#, #"{}"#, #"42"#, #"true"#,
            #"[1]"#, #"[null]"#, #"[true]"#, #"[["/tmp/x"]]"#, #"[{"path":"/tmp/x"}]"#,
            #"["relative/path"]"#, #"["./x"]"#, #"["../x"]"#, #"[""]"#, #"[" "]"#,
            #"["~/x"]"#, #"["file:///tmp/x"]"#, #"["/tmp/ok", "relative"]"#, #"["/tmp/ok", 7]"#,
            #"["/tmp/a\u0000b"]"#
        ]
        for json in malformed {
            #expect(throws: ACPError.self) { try roots(json) }
        }
    }

    @Test
    func theWorkingDirectoryIsNeverAnAdditionalRoot() async throws {
        let main = URL(fileURLWithPath: "/tmp/zen-main-\(UUID().uuidString)")
        let other = URL(fileURLWithPath: "/tmp/zen-other-\(UUID().uuidString)")
        let kept = ZenCODEACPBridge.additionalDirectories(
            [other, main, main.appendingPathComponent("sub"), main],
            excluding: main
        )
        #expect(kept.map(\.path) == [other.path, main.appendingPathComponent("sub").path])
        #expect(ZenCODEACPBridge.additionalDirectories([main], excluding: main).isEmpty)
    }

    // MARK: Malformed requests

    @Test(arguments: [
        #""/tmp/x""#, #"{}"#, #"[1]"#, #"[null]"#, #"["relative/path"]"#, #"[""]"#,
        #"["~/x"]"#, #"["/tmp/ok", "relative"]"#
    ])
    func aMalformedListIsInvalidParamsAndCreatesNothing(additionalDirectories: String) async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, _ in
            let bridge = try makeAdditionalDirectoriesBridge()

            // The ids the restores name are not live and have no history: were
            // the request read after the lookup, the answer would be `-32002`.
            let errors = [
                await additionalDirectoriesError {
                    try await bridge.newSession(
                        id: nil,
                        params: additionalDirectoriesRequest(
                            workspace: workspace,
                            additionalDirectories: additionalDirectoriesValue(additionalDirectories)
                        )
                    )
                },
                await additionalDirectoriesError {
                    try await bridge.loadSession(
                        id: nil,
                        params: additionalDirectoriesRequest(
                            workspace: workspace,
                            sessionID: "swift-agent-unknown",
                            additionalDirectories: additionalDirectoriesValue(additionalDirectories)
                        )
                    )
                },
                await additionalDirectoriesError {
                    try await bridge.resumeSession(
                        id: nil,
                        params: additionalDirectoriesRequest(
                            workspace: workspace,
                            sessionID: "swift-agent-unknown",
                            additionalDirectories: additionalDirectoriesValue(additionalDirectories),
                            withHistory: true
                        )
                    )
                }
            ]
            for error in errors {
                #expect(error?.code == -32602)
                #expect(error?.message == "additionalDirectories must be an array of absolute path strings.")
            }
            #expect(await bridge.sessionConfigurationsForTesting().isEmpty)
            await bridge.shutdown()
        }
    }

    @Test
    func aMalformedListLeavesALiveSessionAsItIs() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let session = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: extras
            )

            let error = await additionalDirectoriesError {
                try await bridge.resumeSession(
                    id: nil,
                    params: additionalDirectoriesRequest(
                        workspace: workspace,
                        sessionID: session.sessionID,
                        additionalDirectories: ["relative/path"]
                    )
                )
            }

            #expect(error?.code == -32602)
            let kept = await bridge.configurationForTesting(sessionID: session.sessionID)
            #expect(kept?.dynamicContext == session.dynamicContext)
            #expect(kept?.sessionRevision == session.sessionRevision)
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: session.sessionID)?.count == 2)
            await bridge.shutdown()
        }
    }

    // MARK: Session/new

    @Test
    func newSessionTakesTheRootsAndNamesThemToTheModel() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let plain = try await openAdditionalDirectoriesSession(bridge, workspace: workspace)
            let withRoots = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: extras
            )

            // The session holds the roots, in the client's order.
            let roots = try #require(await bridge.additionalDirectoriesForTesting(sessionID: withRoots.sessionID))
            #expect(roots.map(\.path) == extras.map(recordedPath))
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: plain.sessionID)?.isEmpty == true)

            // The model is told: the dynamic context, session-specific, ends
            // with a section naming every root. The stable system prompt, which
            // a provider caches, is the one of a session without roots.
            let context = try #require(withRoots.dynamicContext)
            #expect(context.contains(additionalDirectoriesSectionHeading))
            for extra in extras {
                #expect(context.contains("- \(recordedPath(extra))"))
            }
            #expect(context.hasPrefix(plain.dynamicContext ?? ""))
            #expect(withRoots.systemPrompt == plain.systemPrompt)
            #expect(withRoots.workingDirectory == plain.workingDirectory)

            // A session without roots composes exactly what it always did.
            #expect(plain.dynamicContext?.contains(additionalDirectoriesSectionHeading) != true)
            await bridge.shutdown()
        }
    }

    @Test
    func theWorkingDirectoryAndDuplicatesAreDroppedFromTheRootsOfASession() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let plain = try await openAdditionalDirectoriesSession(bridge, workspace: workspace)
            let known = Set(await bridge.sessionConfigurationsForTesting().map(\.sessionID))

            try await bridge.newSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    additionalDirectories: [
                        workspace.path, extras[0].path, extras[0].path + "/", workspace.path + "/.", extras[1].path
                    ]
                )
            )
            let created = try #require(
                await bridge.sessionConfigurationsForTesting().first { !known.contains($0.sessionID) }
            )

            let roots = try #require(await bridge.additionalDirectoriesForTesting(sessionID: created.sessionID))
            #expect(roots.map(\.path) == extras.map(recordedPath))
            #expect(created.dynamicContext?.contains("- \(recordedPath(workspace))") != true)

            // Only the working directory: nothing is added, and the session is
            // composed as one without roots.
            let known2 = Set(await bridge.sessionConfigurationsForTesting().map(\.sessionID))
            try await bridge.newSession(
                id: nil,
                params: additionalDirectoriesRequest(workspace: workspace, additionalDirectories: [workspace.path])
            )
            let onlyMain = try #require(
                await bridge.sessionConfigurationsForTesting().first { !known2.contains($0.sessionID) }
            )
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: onlyMain.sessionID)?.isEmpty == true)
            #expect(onlyMain.dynamicContext == plain.dynamicContext)
            await bridge.shutdown()
        }
    }

    // MARK: Session/load and session/resume

    @Test(arguments: [true, false])
    func restoreOfASessionThatIsNotLiveTakesTheRequestsRootsOnly(replayHistory: Bool) async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let plain = try await openAdditionalDirectoriesSession(bridge, workspace: workspace)

            // Neither id is live, and the client's history names its session.
            try await bridge.restoreSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: "restored-with-roots-\(UUID().uuidString)",
                    additionalDirectories: extras.map(\.path),
                    withHistory: true
                ),
                replayHistory: replayHistory
            )
            for omitted in [nil, [] as [String]] {
                try await bridge.restoreSession(
                    id: nil,
                    params: additionalDirectoriesRequest(
                        workspace: workspace,
                        sessionID: "restored-without-roots-\(UUID().uuidString)",
                        additionalDirectories: omitted,
                        withHistory: true
                    ),
                    replayHistory: replayHistory
                )
            }

            let restored = await bridge.sessionConfigurationsForTesting()
                .filter { $0.sessionID.hasPrefix("restored-") }
            let withRoots = try #require(restored.first { $0.sessionID.hasPrefix("restored-with-roots") })
            let withoutRoots = restored.filter { $0.sessionID.hasPrefix("restored-without-roots") }
            #expect(withoutRoots.count == 2)

            let roots = try #require(await bridge.additionalDirectoriesForTesting(sessionID: withRoots.sessionID))
            #expect(roots.map(\.path) == extras.map(recordedPath))
            for extra in extras {
                #expect(withRoots.dynamicContext?.contains("- \(recordedPath(extra))") == true)
            }
            #expect(withRoots.systemPrompt == plain.systemPrompt)

            for session in withoutRoots {
                #expect(await bridge.additionalDirectoriesForTesting(sessionID: session.sessionID)?.isEmpty == true)
                #expect(session.dynamicContext == plain.dynamicContext)
            }
            await bridge.shutdown()
        }
    }

    @Test
    func restoreOfALiveSessionReplacesKeepsOrRemovesTheRoots() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let plain = try await openAdditionalDirectoriesSession(bridge, workspace: workspace)
            let session = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: [extras[0]]
            )
            let sessionID = session.sessionID

            // The same list changes nothing and reconfigures nothing.
            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: [extras[0].path]
                )
            )
            var current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.dynamicContext == session.dynamicContext)
            #expect(current.sessionRevision == session.sessionRevision)

            // Another list is the complete list: it replaces the session's, as
            // a new revision of the same session.
            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: [extras[1].path]
                )
            )
            current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.dynamicContext?.contains("- \(recordedPath(extras[1]))") == true)
            #expect(current.dynamicContext?.contains(recordedPath(extras[0])) != true)
            #expect(current.sessionRevision == session.sessionRevision + 1)
            #expect(current.history == session.history)
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.map(\.path) == [recordedPath(extras[1])])

            // The list may grow, and load works as resume does.
            try await bridge.loadSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: extras.map(\.path)
                )
            )
            current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.sessionRevision == session.sessionRevision + 2)
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.count == 2)

            // The omission is the complete list too: no root. An empty list
            // does the same, with nothing left to change.
            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(workspace: workspace, sessionID: sessionID)
            )
            current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.dynamicContext == plain.dynamicContext)
            #expect(current.sessionRevision == session.sessionRevision + 3)
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.isEmpty == true)

            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: [] as [String]
                )
            )
            current = try #require(await bridge.configurationForTesting(sessionID: sessionID))
            #expect(current.sessionRevision == session.sessionRevision + 3)

            // `null` is the omission as well.
            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: NSNull()
                )
            )
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.isEmpty == true)
            await bridge.shutdown()
        }
    }

    @Test
    func restoreOfALiveSessionRefusesAChangeOfTheRootsWhileAPromptRuns() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let session = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: [extras[0]]
            )
            let sessionID = session.sessionID
            let slotID = try #require(await bridge.slotIDForTesting(sessionID: sessionID))
            let reservation = try await bridge.host.reservePrompt(in: slotID)

            // A different list is refused, and the session is as it was.
            let error = await additionalDirectoriesError {
                try await bridge.resumeSession(
                    id: nil,
                    params: additionalDirectoriesRequest(
                        workspace: workspace,
                        sessionID: sessionID,
                        additionalDirectories: [extras[1].path]
                    )
                )
            }
            #expect(error?.code == -32602)
            #expect(error?.message == "Cannot change the additional directories of the session while a prompt is running.")
            #expect(
                await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.map(\.path)
                    == [recordedPath(extras[0])]
            )
            #expect(await bridge.configurationForTesting(sessionID: sessionID)?.sessionRevision == session.sessionRevision)

            // The same list changes nothing, so it is never refused.
            let unchanged = await additionalDirectoriesError {
                try await bridge.resumeSession(
                    id: nil,
                    params: additionalDirectoriesRequest(
                        workspace: workspace,
                        sessionID: sessionID,
                        additionalDirectories: [extras[0].path]
                    )
                )
            }
            #expect(unchanged == nil)

            #expect(await bridge.host.releasePrompt(reservation))
            try await bridge.resumeSession(
                id: nil,
                params: additionalDirectoriesRequest(
                    workspace: workspace,
                    sessionID: sessionID,
                    additionalDirectories: [extras[1].path]
                )
            )
            #expect(
                await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.map(\.path)
                    == [recordedPath(extras[1])]
            )
            await bridge.shutdown()
        }
    }

    @Test
    func everyRecompositionOfALiveSessionKeepsTheRoots() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let session = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: extras
            )
            let sessionID = session.sessionID
            let expected = extras.map(recordedPath)

            // A reconfiguration of the MCP servers.
            let recomposed = try #require(
                await bridge.recomposedConfigurationForTesting(sessionID: sessionID)
            )
            #expect(recomposed.dynamicContext == session.dynamicContext)
            #expect(recomposed.sessionRevision == session.sessionRevision + 1)

            // The mention of an agent: its sections, then the roots.
            let agent = try #require(AgentProfileStore.defaultProfiles().last)
            let mentioned = try #require(await bridge.mentionForTesting(agent, sessionID: sessionID))
            #expect(mentioned.additionalDirectories.map(\.path) == expected)
            for path in expected {
                #expect(mentioned.configuration.dynamicContext?.contains("- \(path)") == true)
            }

            // The adoption of the runner's snapshot at the end of a turn.
            await bridge.refreshSessionStateIfAvailable(sessionID: sessionID)
            #expect(await bridge.additionalDirectoriesForTesting(sessionID: sessionID)?.map(\.path) == expected)
            for path in expected {
                #expect(
                    await bridge.configurationForTesting(sessionID: sessionID)?
                        .dynamicContext?.contains("- \(path)") == true
                )
            }
            await bridge.shutdown()
        }
    }

    // MARK: Persistence

    @Test
    func theSavedSessionNeverHoldsTheRootsAndNoRestoreReadsThemBack() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let first = try makeAdditionalDirectoriesBridge()
            let plain = try await openAdditionalDirectoriesSession(first, workspace: workspace)
            let session = try await openAdditionalDirectoriesSession(
                first,
                workspace: workspace,
                additionalDirectories: extras
            )
            #expect(session.dynamicContext?.contains(additionalDirectoriesSectionHeading) == true)

            // The end of a turn: the runner's snapshot, which holds the context
            // the model ran with, is saved.
            let snapshot = AgentRuntimeSessionSnapshot(
                sessionID: session.sessionID,
                modelID: session.modelID,
                workingDirectoryPath: session.workingDirectoryPath,
                systemPrompt: session.systemPrompt,
                dynamicContext: session.dynamicContext,
                cacheKey: nil,
                history: [
                    AgentRuntimeMessage(role: .user, content: "Hello"),
                    AgentRuntimeMessage(role: .assistant, content: "Hi")
                ],
                allowedToolNames: session.allowedToolNames,
                thinkingSelection: nil,
                preserveThinking: false
            )
            let epoch = await first.sessionEpochForTesting(sessionID: session.sessionID)
            await first.saveSession(sessionID: session.sessionID, epoch: epoch, snapshot: snapshot)

            let files = TerminalSessionStore.autosavedSessionFiles(
                sessionID: session.sessionID,
                autosaveChannel: TerminalSavedSession.acpAutosaveChannel
            )
            let file = try #require(files.first)
            #expect(files.count == 1)
            // The file holds the context ZenCODE composes, and not a trace of
            // the roots, anywhere in it (a binary property list keeps an ASCII
            // string as its bytes).
            let saved = try #require(await first.savedACPSession(id: session.sessionID, workingDirectory: workspace))
            #expect(saved.dynamicContext == plain.dynamicContext)
            #expect(saved.history.count == 2)
            let raw = try Data(contentsOf: file.url)
            #expect(raw.range(of: Data("Hello".utf8)) != nil)
            #expect(raw.range(of: Data("zen-extra-root".utf8)) == nil)
            #expect(raw.range(of: Data(additionalDirectoriesSectionHeading.utf8)) == nil)
            await first.shutdown()

            // Another process: the id is not live, and the saved session gives
            // the history and nothing else; the roots are the request's.
            for sentRoots in [false, true] {
                let restarted = try makeAdditionalDirectoriesBridge()
                try await restarted.resumeSession(
                    id: nil,
                    params: additionalDirectoriesRequest(
                        workspace: workspace,
                        sessionID: session.sessionID,
                        additionalDirectories: sentRoots ? extras.map(\.path) : nil
                    )
                )
                let restored = try #require(
                    await restarted.configurationForTesting(sessionID: session.sessionID)
                )
                #expect(restored.history.count == 2)
                let roots = await restarted.additionalDirectoriesForTesting(sessionID: session.sessionID)
                if sentRoots {
                    #expect(roots?.map(\.path) == extras.map(recordedPath))
                    #expect(restored.dynamicContext == session.dynamicContext)
                } else {
                    #expect(roots?.isEmpty == true)
                    #expect(restored.dynamicContext == plain.dynamicContext)
                }
                await restarted.shutdown()
            }
        }
    }

    @Test
    func theSavedDynamicContextLosesTheSectionOnlyWhenItIsItsSuffix() throws {
        let roots = [
            URL(fileURLWithPath: "/tmp/zen-a-\(UUID().uuidString)"),
            URL(fileURLWithPath: "/tmp/zen-b-\(UUID().uuidString)")
        ]
        let section = try #require(ZenCODEACPBridge.additionalDirectoriesSection(roots))
        #expect(section.hasPrefix(additionalDirectoriesSectionHeading))
        #expect(section.hasSuffix("- \(roots[1].path)"))
        let persisted = ZenCODEACPBridge.persistedDynamicContext

        #expect(persisted("Context\n\n\(section)", roots) == "Context")
        #expect(persisted(section, roots) == nil)
        // The composition and the persistence are one inverse of the other.
        let composed = ZenCODEACPBridge.appending(additionalDirectories: roots, toDynamicContext: "Context")
        #expect(composed == "Context\n\n\(section)")
        #expect(persisted(composed, roots) == "Context")
        #expect(ZenCODEACPBridge.appending(additionalDirectories: roots, toDynamicContext: " \n") == section)
        #expect(ZenCODEACPBridge.appending(additionalDirectories: [], toDynamicContext: "Context") == "Context")
        // Without roots, or with a context that does not end with the section,
        // nothing changes.
        #expect(persisted("Context\n\n\(section)", []) == "Context\n\n\(section)")
        #expect(persisted("Context", roots) == "Context")
        #expect(persisted("Context\n\(section)", roots) == "Context\n\(section)")
        #expect(persisted("\(section)\n\nMemory", roots) == "\(section)\n\nMemory")
        #expect(persisted(nil, roots) == nil)
        // A path the configuration would trim keeps the two comparable.
        let trailing = [URL(fileURLWithPath: "/tmp/zen-trailing-\(UUID().uuidString) ")]
        let trailingSection = try #require(ZenCODEACPBridge.additionalDirectoriesSection(trailing))
        #expect(persisted(trailingSection, trailing) == nil)
        #expect(ZenCODEACPBridge.additionalDirectoriesSection([]) == nil)
    }

    @Test
    func composedPromptSectionsWithoutRootsAreTheResolvedOnes() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let resolved = await bridge.resolvedPromptSections(
                providedSystemPrompt: nil,
                cwd: workspace.path,
                allowedToolNames: nil
            )
            let withoutRoots = await bridge.composedPromptSections(
                cwd: workspace.path,
                allowedToolNames: nil,
                selectedAgent: nil,
                clientSystemPrompt: nil,
                additionalDirectories: []
            )
            #expect(withoutRoots == resolved)

            // The roots go to the dynamic context only, after a blank line, and
            // do not touch the text the client appended to the system prompt.
            let composed = await bridge.composedPromptSections(
                cwd: workspace.path,
                allowedToolNames: nil,
                selectedAgent: nil,
                clientSystemPrompt: "CLIENT-RULE",
                additionalDirectories: extras
            )
            #expect(composed.systemPrompt == resolved.systemPrompt + "\n\nCLIENT-RULE")
            #expect(
                composed.dynamicContext
                    == ZenCODEACPBridge.appending(additionalDirectories: extras, toDynamicContext: resolved.dynamicContext)
            )
            await bridge.shutdown()
        }
    }

    // MARK: Tool layer

    @Test
    func aPromptTurnBindsTheRootsOfItsSessionToTheToolLayer() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let backend = RootsCapturingACPBackend()
            let bridge = try makeAdditionalDirectoriesBridge(backend: backend)
            let withRoots = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: extras
            )
            let withoutRoots = try await openAdditionalDirectoriesSession(bridge, workspace: workspace)

            for sessionID in [withRoots.sessionID, withoutRoots.sessionID] {
                await bridge.handleMessage([
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "session/prompt",
                    "params": [
                        "sessionId": sessionID,
                        "prompt": [["type": "text", "text": "Hello"]] as [[String: Any]]
                    ] as [String: Any]
                ])
            }

            // Bound to the task of the turn, for the session that runs it only.
            let captured = await backend.capturedTurnRoots()
            #expect(captured.count == 2)
            let bound = try #require(captured.first ?? nil)
            #expect(bound.sessionID == withRoots.sessionID)
            #expect(bound.additionalDirectories.map(\.path) == extras.map(recordedPath))
            #expect(captured.last == .some(nil))
            // And only for it: nothing stays bound once the turn ended.
            #expect(SessionWorkspaceRoots.current == nil)
            await bridge.shutdown()
        }
    }

    @Test
    func aTurnFromAnotherChannelRunsWithTheSameRoots() async throws {
        try await withAdditionalDirectoriesWorkspace { workspace, extras in
            let bridge = try makeAdditionalDirectoriesBridge()
            let withRoots = try await openAdditionalDirectoriesSession(
                bridge,
                workspace: workspace,
                additionalDirectories: extras
            )
            let withoutRoots = try await openAdditionalDirectoriesSession(bridge, workspace: workspace)

            // The environment the slot's Telegram channel runs a turn in.
            let controller = try #require(await bridge.chatSessionControllerForTesting(sessionID: withRoots.sessionID))
            let environment = try #require(await bridge.turnEnvironment(of: controller))
            let roots = try #require(environment.workspaceRoots)
            #expect(roots.sessionID == withRoots.sessionID)
            #expect(roots.additionalDirectories.map(\.path) == extras.map(recordedPath))
            let plainController = try #require(
                await bridge.chatSessionControllerForTesting(sessionID: withoutRoots.sessionID)
            )
            #expect(await bridge.turnEnvironment(of: plainController)?.workspaceRoots == nil)

            // The one scope both channels run their turn in binds the roots and
            // the client's files to the turn, and to nothing else.
            let seen = try await ZenCODEACPBridge.withTurnScope(clientFiles: nil, workspaceRoots: roots) {
                // The tasks the turn creates inherit them.
                await Task { SessionWorkspaceRoots.current }.value
            }
            #expect(seen == roots)
            #expect(SessionWorkspaceRoots.current == nil)
            await bridge.shutdown()
        }
    }
}
