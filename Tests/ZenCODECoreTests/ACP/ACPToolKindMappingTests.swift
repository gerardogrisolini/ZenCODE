//
//  ACPToolKindMappingTests.swift
//  ZenCODE
//
//  The ACP `kind` of a tool call: the kind its presentation declares, mapped
//  onto the closed ACP set. A mutation keeps its kind only for a tool that
//  changes files of the project, because a client builds the artifact of a
//  changed file (and its diff badge) from it; every other mutation is the open
//  `other` kind, whose row shows the title.
//

import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

@Suite("ACP tool kind mapping")
struct ACPToolKindMappingTests {
    private static let workspace = URL(fileURLWithPath: "/tmp/acp-workspace")

    private static func kind(of toolCall: DirectAgentToolCall) -> String? {
        ZenCODEACPBridge.toolCallCreateUpdate(
            for: toolCall,
            workingDirectory: workspace
        )["kind"] as? String
    }

    /// The tools that change files of the project keep the kind of their
    /// presentation, so the client builds the artifact of every changed file,
    /// a deletion and a move included.
    @Test
    func theFileToolsKeepTheKindOfTheirPresentation() {
        let edit = presentedToolCall(
            id: "call_edit",
            name: "local.edit",
            argumentsObject: ["path": "Sources/App.swift", "old": "let a = 1", "new": "let a = 2"],
            argumentsJSON: #"{"path":"Sources/App.swift","old":"let a = 1","new":"let a = 2"}"#
        )
        let write = presentedToolCall(
            id: "call_write",
            name: "local.write",
            argumentsObject: ["path": "Sources/New.swift", "content": "let value = 1\n"],
            argumentsJSON: #"{"path":"Sources/New.swift","content":"let value = 1\n"}"#
        )
        let mkdir = presentedToolCall(
            id: "call_mkdir",
            name: "local.mkdir",
            argumentsObject: ["path": "Sources/Generated"],
            argumentsJSON: #"{"path":"Sources/Generated"}"#
        )
        let delete = presentedToolCall(
            id: "call_delete",
            name: "local.delete",
            argumentsObject: ["path": "Sources/Old.swift"],
            argumentsJSON: #"{"path":"Sources/Old.swift"}"#
        )
        let move = presentedToolCall(
            id: "call_move",
            name: "local.move",
            argumentsObject: [
                "sourcePath": "Sources/Old.swift",
                "destinationPath": "Sources/New.swift",
            ],
            argumentsJSON: #"{"sourcePath":"Sources/Old.swift","destinationPath":"Sources/New.swift"}"#
        )

        #expect(Self.kind(of: edit) == "edit")
        #expect(Self.kind(of: write) == "edit")
        // ACP has no `create`: a file a tool creates is an `edit`.
        #expect(Self.kind(of: mkdir) == "edit")
        #expect(Self.kind(of: delete) == "delete")
        #expect(Self.kind(of: move) == "move")
    }

    /// The `xcode.*` file tools are file mutations as well, so a file they
    /// write keeps the artifact, a creation included.
    @Test
    func theXcodeFileToolsKeepTheEditKind() {
        let write = presentedToolCall(
            id: "call_xcode_write",
            name: "xcode.XcodeWrite",
            argumentsObject: ["filePath": "Sources/New.swift", "content": "let value = 1\n"],
            argumentsJSON: #"{"filePath":"Sources/New.swift","content":"let value = 1\n"}"#,
            presentation: .fileWrite(
                title: "Xcode file",
                action: "Write",
                targetKeyPaths: ["filePath", "file_path", "path"],
                contentKeyPaths: ["content", "text"]
            )
        )
        let remove = presentedToolCall(
            id: "call_xcode_rm",
            name: "xcode.XcodeRM",
            argumentsObject: ["filePath": "Sources/Old.swift"],
            argumentsJSON: #"{"filePath":"Sources/Old.swift"}"#,
            presentation: .standard(
                title: "Xcode file",
                action: "Delete",
                kind: .delete,
                targetKeyPaths: ["filePath", "file_path", "path"],
                targetFormat: .path
            )
        )

        #expect(Self.kind(of: write) == "edit")
        #expect(Self.kind(of: remove) == "delete")
        let locations = ZenCODEACPBridge.toolCallCreateUpdate(
            for: write,
            workingDirectory: Self.workspace
        )["locations"] as? [[String: Any]]
        #expect(locations?.first?["path"] as? String == "/tmp/acp-workspace/Sources/New.swift")
    }

    /// A file the turn creates is a mutation too: its completion publishes the
    /// diff of a file with no previous text, which the client shows as a new
    /// file.
    @Test
    func aNewFileIsWrittenWithTheEditKindAndADiffWithoutOldText() throws {
        let write = presentedToolCall(
            id: "call_write",
            name: "local.write",
            argumentsObject: ["path": "Sources/New.swift", "content": "let value = 1\n"],
            argumentsJSON: #"{"path":"Sources/New.swift","content":"let value = 1\n"}"#
        )
        let result = DirectAgentToolResult(
            output: "Wrote /tmp/acp-workspace/Sources/New.swift (14 bytes).",
            summary: "Wrote /tmp/acp-workspace/Sources/New.swift (14 bytes).",
            fileChanges: [
                .init(path: "Sources/New.swift", oldText: nil, newText: "let value = 1\n")
            ]
        )
        let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: write,
            result: result,
            workingDirectory: Self.workspace
        )
        #expect(completion["kind"] as? String == "edit")
        let completionLocations = try #require(completion["locations"] as? [[String: Any]])
        #expect(completionLocations.first?["path"] as? String == "/tmp/acp-workspace/Sources/New.swift")
        let content = try #require(completion["content"] as? [[String: Any]])
        let diff = try #require(content.first { $0["type"] as? String == "diff" })
        #expect(diff["path"] as? String == "/tmp/acp-workspace/Sources/New.swift")
        #expect(diff["oldText"] is NSNull)
        #expect(diff["newText"] as? String == "let value = 1\n")
    }

    /// Reading, searching, and running keep the kind the client draws: an
    /// inspection is a read, a command is an execution, and a web page is a
    /// fetch even though the tool reads a URL.
    @Test
    func theReadsSearchesCommandsAndFetchesKeepTheirKind() {
        let read = presentedToolCall(
            id: "call_read",
            name: "local.read",
            argumentsObject: ["path": "Sources/App.swift"],
            argumentsJSON: #"{"path":"Sources/App.swift"}"#
        )
        let inspect = presentedToolCall(
            id: "call_inspect",
            name: "local.inspect",
            argumentsObject: ["path": "Sources/App.swift"],
            argumentsJSON: #"{"path":"Sources/App.swift"}"#
        )
        let search = presentedToolCall(
            id: "call_grep",
            name: "search.grep",
            argumentsObject: ["pattern": "needle", "path": "Sources"],
            argumentsJSON: #"{"pattern":"needle","path":"Sources"}"#
        )
        let command = presentedToolCall(
            id: "call_exec",
            name: "local.exec",
            argumentsObject: ["command": "git diff --check HEAD"],
            argumentsJSON: #"{"command":"git diff --check HEAD"}"#
        )
        let fetch = presentedToolCall(
            id: "call_fetch",
            name: "web.fetch",
            argumentsObject: ["url": "https://swift.org"],
            argumentsJSON: #"{"url":"https://swift.org"}"#,
            presentation: .standard(
                title: "Web page",
                action: "Fetch",
                kind: .read,
                targetKeyPaths: ["url"],
                targetFormat: .url
            )
        )

        #expect(Self.kind(of: read) == "read")
        #expect(Self.kind(of: inspect) == "read")
        #expect(Self.kind(of: search) == "search")
        #expect(Self.kind(of: command) == "execute")
        #expect(Self.kind(of: fetch) == "fetch")
    }

    /// A mutation that changes no file of the project is the open `other`
    /// kind, even when its call names a path: a client that trusted the kind
    /// would build an artifact for a task, a memory entry, a sub-agent, a
    /// feature, or the git index.
    @Test
    func aMutationThatChangesNoProjectFileStaysGeneric() {
        let taskCreation = presentedToolCall(
            id: "call_task",
            name: "tasks.create",
            argumentsObject: ["title": "Fix the parser"],
            argumentsJSON: #"{"title":"Fix the parser"}"#
        )
        let taskUpdate = presentedToolCall(
            id: "call_task_update",
            name: "tasks.update",
            argumentsObject: ["id": "task-1", "status": "completed"],
            argumentsJSON: #"{"id":"task-1","status":"completed"}"#
        )
        let taskCancel = presentedToolCall(
            id: "call_task_cancel",
            name: "tasks.cancel",
            argumentsObject: ["id": "task-1"],
            argumentsJSON: #"{"id":"task-1"}"#
        )
        let memoryWrite = presentedToolCall(
            id: "call_memory",
            name: "memory.write",
            argumentsObject: ["content": "A durable fact"],
            argumentsJSON: #"{"content":"A durable fact"}"#
        )
        let agentClose = presentedToolCall(
            id: "call_agent",
            name: "agent.close",
            argumentsObject: ["id": "agent-1"],
            argumentsJSON: #"{"id":"agent-1"}"#
        )
        let gitAdd = presentedToolCall(
            id: "call_git_add",
            name: "git.add",
            argumentsObject: ["path": "Sources/App.swift"],
            argumentsJSON: #"{"path":"Sources/App.swift"}"#,
            presentation: .standard(
                title: "Git index",
                action: "Stage",
                kind: .edit,
                targetKeyPaths: ["paths", "path"]
            )
        )
        let featureInstall = presentedToolCall(
            id: "call_feature_install",
            name: "feature.install",
            argumentsObject: ["id": "git-tools", "path": "~/.zencode/features/git-tools"],
            argumentsJSON: #"{"id":"git-tools","path":"~/.zencode/features/git-tools"}"#,
            presentation: .standard(
                title: "Feature",
                action: "Install",
                kind: .create,
                targetKeyPaths: ["id", "featureID", "feature_id", "name", "path"]
            )
        )

        #expect(Self.kind(of: taskCreation) == "other")
        #expect(Self.kind(of: taskUpdate) == "other")
        #expect(Self.kind(of: taskCancel) == "other")
        #expect(Self.kind(of: memoryWrite) == "other")
        #expect(Self.kind(of: agentClose) == "other")
        #expect(Self.kind(of: gitAdd) == "other")
        #expect(Self.kind(of: featureInstall) == "other")

        // The git index names a path, and the call still shows it: only the
        // kind is generic, so no artifact is claimed.
        let locations = ZenCODEACPBridge.toolCallCreateUpdate(
            for: gitAdd,
            workingDirectory: Self.workspace
        )["locations"] as? [[String: Any]]
        #expect(locations?.first?["path"] as? String == "/tmp/acp-workspace/Sources/App.swift")
    }

    /// The completion keeps the kind of the `tool_call` it closes, and leaves
    /// the row readable for a call that changed no file.
    @Test
    func theCompletionKeepsTheKindOfTheCall() {
        let edit = presentedToolCall(
            id: "call_edit",
            name: "local.edit",
            argumentsObject: ["path": "Sources/App.swift", "old": "a", "new": "b"],
            argumentsJSON: #"{"path":"Sources/App.swift","old":"a","new":"b"}"#
        )
        let taskUpdate = presentedToolCall(
            id: "call_task_update",
            name: "tasks.update",
            argumentsObject: ["id": "task-1", "status": "completed"],
            argumentsJSON: #"{"id":"task-1","status":"completed"}"#
        )
        let result = DirectAgentToolResult(
            output: "Edited Sources/App.swift",
            summary: "Edited Sources/App.swift",
            fileChanges: [
                .init(path: "Sources/App.swift", oldText: "a\n", newText: "b\n")
            ]
        )

        let editCreate = ZenCODEACPBridge.toolCallCreateUpdate(for: edit)
        let editCompletion = ZenCODEACPBridge.toolCallCompletionUpdate(for: edit, result: result)
        #expect(editCreate["kind"] as? String == "edit")
        #expect(editCompletion["kind"] as? String == "edit")
        let content = editCompletion["content"] as? [[String: Any]] ?? []
        let texts = content.compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
        #expect(texts.contains { $0.hasPrefix("Files changed by local.edit:") })
        #expect(content.contains { $0["type"] as? String == "diff" })

        let taskResult = DirectAgentToolResult(output: "updated", summary: "updated")
        #expect(ZenCODEACPBridge.toolCallCreateUpdate(for: taskUpdate)["kind"] as? String == "other")
        #expect(
            ZenCODEACPBridge.toolCallCompletionUpdate(for: taskUpdate, result: taskResult)["kind"]
                as? String == "other"
        )
    }

    /// A delegated call names the agent and the tool on the row, with the same
    /// kind the session's own call of that tool has.
    @Test
    func aDelegatedCallNamesTheAgentAndTheTool() throws {
        let edit = presentedToolCall(
            id: "call_edit",
            name: "local.edit",
            argumentsObject: ["path": "Sources/App.swift", "old": "a", "new": "b"],
            argumentsJSON: #"{"path":"Sources/App.swift","old":"a","new":"b"}"#
        )
        let update = ZenCODEACPBridge.delegatedToolCallCreateUpdate(
            edit,
            id: "acp:tool:agent-1:call_edit",
            agentName: "Worker",
            workingDirectory: Self.workspace
        )
        let object = try #require(update.objectValue)
        #expect(object["kind"] == .string("edit"))
        #expect(object["toolCallId"] == .string("acp:tool:agent-1:call_edit"))
        let title = try #require(object["title"]?.stringValue)
        #expect(title.hasPrefix("[agent Worker] local.edit"))
        let argumentsText = try #require(
            (object["content"]?.arrayValue?.first?.objectValue?["content"]?.objectValue)?["text"]?.stringValue
        )
        #expect(argumentsText.contains("\nAgent: Worker\n"))
    }

    /// A replayed call looks like the live one, so a reopened conversation
    /// keeps the rows it had.
    @Test
    func theReplayPresentsTheSameKindAsTheLiveCall() throws {
        let search = presentedToolCall(
            id: "call_grep",
            name: "search.grep",
            argumentsObject: ["pattern": "needle"],
            argumentsJSON: #"{"pattern":"needle"}"#
        )
        let replay = ACPHistoryReplay.update(
            for: .toolCall(search, toolCallID: "call_grep"),
            workingDirectory: Self.workspace
        )
        let live = ZenCODEACPBridge.toolCallCreateUpdate(for: search)
        #expect(replay.objectValue?["kind"] == .string("search"))
        #expect(live["kind"] as? String == "search")
    }

    /// The presenter of a turn writes the kind of the call on the `tool_call`
    /// and on its completion, which never changes it.
    @Test
    func thePresenterWritesTheKindOfTheCall() async throws {
        let recorded = ACPUpdateRecorder()
        let presenter = ACPPromptPresenter(
            sessionID: "session-kinds",
            workspaceURL: Self.workspace,
            writer: ACPWriter(sink: { recorded.append($0) }),
            updatePipeline: nil,
            ensureTasklessObserver: {},
            presentDelegatedToolEvent: { _ in },
            presentSharedChatMessages: {}
        )
        let search = presentedToolCall(
            id: "call_grep",
            name: "search.grep",
            argumentsObject: ["pattern": "needle"],
            argumentsJSON: #"{"pattern":"needle"}"#
        )
        let result = DirectAgentToolResult(output: "1 match", summary: "1 match")
        await presenter.presentToolCallStarted(search)
        await presenter.presentToolCallCompleted(search, result: result)

        let updates = recorded.sessionUpdates()
        let kinds = updates.compactMap { $0["kind"] as? String }
        let sessionUpdates = updates.compactMap { $0["sessionUpdate"] as? String }
        #expect(sessionUpdates == ["tool_call", "tool_call_update"])
        #expect(kinds == ["search", "search"])
        let title = try #require(updates.first?["title"] as? String)
        #expect(title.hasPrefix("search.grep"))
    }

    /// Every internal presentation kind reaches the client as one of the
    /// closed ACP kinds, and a kind alone never claims a project file.
    @Test
    func thePresentationKindsMapOntoTheClosedProtocolSet() {
        let acpToolKinds: Set<String> = [
            "read", "edit", "delete", "move", "search",
            "execute", "think", "fetch", "switch_mode", "other",
        ]
        for kind in ["read", "search", "execute", "think", "fetch", "switch_mode"] {
            #expect(ZenCODEACPBridge.acpToolKind(kind) == kind)
        }
        #expect(ZenCODEACPBridge.acpToolKind("inspect") == "read")
        #expect(ZenCODEACPBridge.acpToolKind("communicate") == "other")
        #expect(ZenCODEACPBridge.acpToolKind("manage") == "other")
        #expect(ZenCODEACPBridge.acpToolKind("create") == "other")
        #expect(ZenCODEACPBridge.acpToolKind("destructive") == "delete")

        // A kind alone (a permission request) is never attributed to a file.
        #expect(ZenCODEACPBridge.acpToolKind("edit", hasFileLocations: true) == "other")
        #expect(
            ZenCODEACPBridge.acpToolKind("create", toolName: "local.mkdir", hasFileLocations: true)
                == "edit"
        )
        #expect(
            ZenCODEACPBridge.acpToolKind("create", toolName: "tasks.create", hasFileLocations: true)
                == "other"
        )
        #expect(
            ZenCODEACPBridge.acpToolKind("edit", toolName: "git.add", hasFileLocations: true)
                == "other"
        )
        #expect(
            ZenCODEACPBridge.acpToolKind("edit", toolName: "local.edit", hasFileLocations: true)
                == "edit"
        )
        #expect(
            ZenCODEACPBridge.acpToolKind("read", toolName: "web.fetch") == "fetch"
        )

        for kind in ["read", "edit", "delete", "move", "search", "execute", "think", "fetch", "switch_mode", "other"] {
            #expect(acpToolKinds.contains(ZenCODEACPBridge.acpToolKind(kind)))
        }
    }
}

/// The `session/update` payloads a recording writer received, decoded.
private final class ACPUpdateRecorder: Sendable {
    private let messages = Mutex<[Data]>([])

    func append(_ data: Data) {
        messages.withLock { $0.append(data) }
    }

    func sessionUpdates() -> [[String: Any]] {
        messages.withLock { $0 }.compactMap { data in
            guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  message["method"] as? String == "session/update",
                  let params = message["params"] as? [String: Any] else {
                return nil
            }
            return params["update"] as? [String: Any]
        }
    }
}
