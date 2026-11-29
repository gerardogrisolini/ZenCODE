//
//  ACPToolCallChromeTests.swift
//  ZenCODE
//
//  The kind ACP presents a tool call with, for a client that draws its own
//  label for a specific kind: Xcode labels every `search` call `AgentSearch`
//  and shows a file mutation as the bare file names, while a call of the open
//  `other` kind shows the `title` it was given. A file mutation keeps its
//  semantic kind, because the same client builds the artifact of a changed
//  file from it.
//

import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

@Suite("ACP tool call chrome")
struct ACPToolCallChromeTests {
    private static let workspace = URL(fileURLWithPath: "/tmp/acp-workspace")

    @Test
    func aClientThatNamesItselfXcodeAsksForTheReadableTitle() {
        #expect(ACPToolCallChrome.advertised(in: [
            "clientInfo": ["name": "Xcode", "version": "26.0"]
        ]) == .readableTitle)
        #expect(ACPToolCallChrome.advertised(in: [
            "clientInfo": ["name": "com.apple.dt.Xcode", "title": "Xcode"]
        ]) == .readableTitle)
        #expect(ACPToolCallChrome.advertised(in: [
            "clientInfo": ["name": "Zed", "title": "Zed"]
        ]) == .standard)
        #expect(ACPToolCallChrome.advertised(in: [:]) == .standard)
    }

    @Test
    func theXcodeToolsServerOfASessionAsksForTheReadableTitle() {
        #expect(ACPToolCallChrome.implied(byMCPServerNames: ["xcode-tools"]) == .readableTitle)
        #expect(ACPToolCallChrome.implied(byMCPServerNames: ["github", "xcode-tools"]) == .readableTitle)
        #expect(ACPToolCallChrome.implied(byMCPServerNames: ["github"]) == .standard)
        #expect(ACPToolCallChrome.implied(byMCPServerNames: []) == .standard)
    }

    /// A search keeps the `search` kind for a client that renders it, and is
    /// presented as `other` for one that draws its own label there: its row
    /// then names the tool and its target, as the title does, and nothing else
    /// of the call changes.
    @Test
    func aSearchIsPresentedWithItsTitleWhereTheClientDrawsItsOwnLabel() throws {
        let search = presentedToolCall(
            id: "call_grep",
            name: "search.grep",
            argumentsObject: ["pattern": "needle", "path": "Sources"],
            argumentsJSON: #"{"pattern":"needle","path":"Sources"}"#
        )
        let standard = ZenCODEACPBridge.toolCallCreateUpdate(
            for: search,
            workingDirectory: Self.workspace
        )
        #expect(standard["kind"] as? String == "search")

        let readable = ZenCODEACPBridge.toolCallCreateUpdate(
            for: search,
            workingDirectory: Self.workspace,
            chrome: .readableTitle
        )
        #expect(readable["kind"] as? String == "other")
        let title = try #require(readable["title"] as? String)
        #expect(title.hasPrefix("search.grep"))
        #expect(title == standard["title"] as? String)
        #expect(readable["toolCallId"] as? String == "call_grep")
        #expect(readable["name"] as? String == "search.grep")
        #expect(readable["status"] as? String == "pending")
        let locations = try #require(readable["locations"] as? [[String: Any]])
        #expect(locations.first?["path"] as? String == "/tmp/acp-workspace/Sources")
        let rawInput = try #require(readable["rawInput"] as? [String: Any])
        #expect(rawInput["pattern"] as? String == "needle")
        let content = try #require(readable["content"] as? [[String: Any]])
        let argumentsText = try #require((content.first?["content"] as? [String: Any])?["text"] as? String)
        #expect(argumentsText.hasPrefix("Tool: search.grep"))
    }

    /// A file mutation keeps its semantic kind even for the client that draws
    /// its own labels, because that client builds the artifact and the diff
    /// badge of the changed file from it. It keeps the locations, the line that
    /// names the file it changed, and its diff as well.
    @Test
    func aFileMutationKeepsItsSemanticKindLocationsFileChangesAndDiff() throws {
        let edit = presentedToolCall(
            id: "call_edit",
            name: "local.edit",
            argumentsObject: ["path": "Sources/App.swift", "old": "let a = 1", "new": "let a = 2"],
            argumentsJSON: #"{"path":"Sources/App.swift","old":"let a = 1","new":"let a = 2"}"#
        )
        let standard = ZenCODEACPBridge.toolCallCreateUpdate(
            for: edit,
            workingDirectory: Self.workspace
        )
        #expect(standard["kind"] as? String == "edit")

        let readable = ZenCODEACPBridge.toolCallCreateUpdate(
            for: edit,
            workingDirectory: Self.workspace,
            chrome: .readableTitle
        )
        #expect(readable["kind"] as? String == "edit")
        let locations = try #require(readable["locations"] as? [[String: Any]])
        #expect(locations.first?["path"] as? String == "/tmp/acp-workspace/Sources/App.swift")

        let result = DirectAgentToolResult(
            output: "Edited Sources/App.swift",
            summary: "Edited Sources/App.swift",
            fileChanges: [
                .init(path: "Sources/App.swift", oldText: "let a = 1\n", newText: "let a = 2\n")
            ]
        )
        let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: edit,
            result: result,
            workingDirectory: Self.workspace,
            chrome: .readableTitle
        )
        #expect(completion["kind"] as? String == "edit")
        let completionLocations = try #require(completion["locations"] as? [[String: Any]])
        #expect(completionLocations.first?["path"] as? String == "/tmp/acp-workspace/Sources/App.swift")
        let content = try #require(completion["content"] as? [[String: Any]])
        let texts = content.compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
        #expect(texts.contains { $0.hasPrefix("Files changed by local.edit:") })
        #expect(content.contains { $0["type"] as? String == "diff" })
    }

    /// Every file mutation keeps its kind, including a deletion and a move,
    /// while a call that changes nothing stays readable.
    @Test
    func everyFileMutationKeepsItsKindForTheClientThatDrawsItsOwnLabels() {
        let delete = presentedToolCall(
            id: "call_delete",
            name: "local.delete",
            argumentsObject: ["path": "Sources/Old.swift"],
            argumentsJSON: #"{"path":"Sources/Old.swift"}"#
        )
        let move = presentedToolCall(
            id: "call_move",
            name: "local.move",
            argumentsObject: ["sourcePath": "Sources/Old.swift", "destinationPath": "Sources/New.swift"],
            argumentsJSON: #"{"sourcePath":"Sources/Old.swift","destinationPath":"Sources/New.swift"}"#
        )
        let read = presentedToolCall(
            id: "call_read",
            name: "local.read",
            argumentsObject: ["path": "Sources/App.swift"],
            argumentsJSON: #"{"path":"Sources/App.swift"}"#
        )

        let deleteKind = ZenCODEACPBridge.toolCallCreateUpdate(
            for: delete, workingDirectory: Self.workspace, chrome: .readableTitle
        )["kind"] as? String
        let moveKind = ZenCODEACPBridge.toolCallCreateUpdate(
            for: move, workingDirectory: Self.workspace, chrome: .readableTitle
        )["kind"] as? String
        let readKind = ZenCODEACPBridge.toolCallCreateUpdate(
            for: read, workingDirectory: Self.workspace, chrome: .readableTitle
        )["kind"] as? String

        #expect(deleteKind == "delete")
        #expect(moveKind == "move")
        #expect(readKind == "other")
    }

    /// A file the turn creates is a mutation too: `local.write` has the `edit`
    /// kind whatever the file is (a new one included), and its completion
    /// publishes the diff of a file with no previous text. ACP has no
    /// `create` kind, so a creation is an `edit`.
    @Test
    func aNewFileIsWrittenWithTheEditKindAndADiffWithoutOldText() throws {
        let write = presentedToolCall(
            id: "call_write",
            name: "local.write",
            argumentsObject: ["path": "Sources/New.swift", "content": "let value = 1\n"],
            argumentsJSON: #"{"path":"Sources/New.swift","content":"let value = 1\n"}"#
        )
        let create = ZenCODEACPBridge.toolCallCreateUpdate(
            for: write,
            workingDirectory: Self.workspace,
            chrome: .readableTitle
        )
        #expect(create["kind"] as? String == "edit")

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
            workingDirectory: Self.workspace,
            chrome: .readableTitle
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

    /// A tool that creates a filesystem entry names it: the protocol maps that
    /// `create` onto `edit`, so it keeps the kind instead of becoming `other`.
    /// A creation that names no file (a task or an agent) stays generic.
    @Test
    func aFileCreationIsAnEditWhileATaskCreationStaysGeneric() {
        let mkdir = presentedToolCall(
            id: "call_mkdir",
            name: "local.mkdir",
            argumentsObject: ["path": "Sources/Generated"],
            argumentsJSON: #"{"path":"Sources/Generated"}"#
        )
        let task = presentedToolCall(
            id: "call_task",
            name: "tasks.create",
            argumentsObject: ["title": "Fix the parser"],
            argumentsJSON: #"{"title":"Fix the parser"}"#,
            presentation: .standard(
                title: "Tasks",
                action: "Create",
                kind: .create,
                targetKeyPaths: ["graphID", "graph_id", "title", "name", "id"]
            )
        )

        let mkdirKind = ZenCODEACPBridge.toolCallCreateUpdate(
            for: mkdir, workingDirectory: Self.workspace, chrome: .readableTitle
        )["kind"] as? String
        let taskKind = ZenCODEACPBridge.toolCallCreateUpdate(
            for: task, workingDirectory: Self.workspace, chrome: .readableTitle
        )["kind"] as? String

        #expect(mkdirKind == "edit")
        #expect(taskKind == "other")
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
        let update = ZenCODEACPBridge.toolCallCreateUpdate(
            for: write,
            workingDirectory: Self.workspace,
            chrome: .readableTitle
        )
        #expect(update["kind"] as? String == "edit")
        let locations = update["locations"] as? [[String: Any]]
        #expect(locations?.first?["path"] as? String == "/tmp/acp-workspace/Sources/New.swift")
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
            workingDirectory: Self.workspace,
            chrome: .readableTitle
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
        let readable = ACPHistoryReplay.update(
            for: .toolCall(search, toolCallID: "call_grep"),
            workingDirectory: Self.workspace,
            chrome: .readableTitle
        )
        #expect(readable.objectValue?["kind"] == .string("other"))
        let standard = ACPHistoryReplay.update(
            for: .toolCall(search, toolCallID: "call_grep"),
            workingDirectory: Self.workspace
        )
        #expect(standard.objectValue?["kind"] == .string("search"))
    }

    /// The presenter of a turn writes the kind of the client it runs for, on
    /// the `tool_call` and on its completion, which never changes it.
    @Test
    func thePresenterWritesTheKindOfItsClient() async throws {
        let recorded = ACPUpdateRecorder()
        let presenter = ACPPromptPresenter(
            sessionID: "session-chrome",
            workspaceURL: Self.workspace,
            writer: ACPWriter(sink: { recorded.append($0) }),
            updatePipeline: nil,
            toolCallChrome: .readableTitle,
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
        #expect(kinds == ["other", "other"])
        let title = try #require(updates.first?["title"] as? String)
        #expect(title.hasPrefix("search.grep"))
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
