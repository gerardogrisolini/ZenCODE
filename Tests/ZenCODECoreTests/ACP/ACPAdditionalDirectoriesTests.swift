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
actor RootsCapturingACPBackend: InertAgentBackend {
    private var turnRoots: [SessionWorkspaceRoots?] = []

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
func additionalDirectoriesRequest(
    workspace: URL,
    sessionID: String? = nil,
    additionalDirectories: Any? = nil,
    withHistory: Bool = false
) -> [String: Any] {
    acpSessionRequest(
        workspace: workspace,
        sessionID: sessionID,
        withHistory: withHistory,
        extra: additionalDirectories.map { ["additionalDirectories": $0] } ?? [:]
    )
}

let additionalDirectoriesSectionHeading = "Additional workspace roots"

extension ACPCompatibilityTests {
    /// Runs `body` with a support directory and a workspace of its own, never
    /// the real `~/.zencode`, next to the directories a client adds as roots.
    func withAdditionalDirectoriesWorkspace(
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
    func recordedPath(_ directory: URL) -> String {
        directory.standardizedFileURL.resolvingSymlinksInPath().path
    }

    func makeAdditionalDirectoriesBridge(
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
    func openAdditionalDirectoriesSession(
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
    func additionalDirectoriesError(_ body: () async throws -> Void) async -> ACPError? {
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
}
