//
//  ACPToolKindMappingTests.swift
//  ZenCODE
//
//  The ACP `kind` of a tool call: `edit` only for a call that changes files of
//  the project and names their locations, because a client builds the artifact
//  of a changed file (and its diff badge) from it; `other` for every other
//  call, whose row shows the title (``ACPToolKind``). Xcode draws a label of
//  its own for every kind other than `other` and ignores the title.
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

    private static func completionKind(of toolCall: DirectAgentToolCall) -> String? {
        ZenCODEACPBridge.toolCallCompletionUpdate(
            for: toolCall,
            result: DirectAgentToolResult(output: "done", summary: "done"),
            workingDirectory: workspace
        )["kind"] as? String
    }

    private static func locations(of toolCall: DirectAgentToolCall) -> [String] {
        let update = ZenCODEACPBridge.toolCallCreateUpdate(
            for: toolCall,
            workingDirectory: workspace
        )
        return (update["locations"] as? [[String: Any]] ?? [])
            .compactMap { $0["path"] as? String }
    }

    /// The tools that change files of the project, as ``ACPToolKind`` declares
    /// them, each with arguments that name one file of the workspace.
    private static func fileEditingTools() -> [(name: String, arguments: [String: Any])] {
        [
            ("local.write", ["path": "Sources/New.swift", "content": "let value = 1\n"]),
            ("local.append", ["path": "Sources/App.swift", "content": "\nlet value = 2\n"]),
            ("local.replace", ["path": "Sources/App.swift", "old": "let a = 1", "new": "let a = 2"]),
            ("local.edit", ["path": "Sources/App.swift", "old": "let a = 1", "new": "let a = 2"]),
            ("local.multiEdit", ["path": "Sources/App.swift", "edits": [["old": "a", "new": "b"]]]),
            ("local.applyPatch", ["patch": "*** Begin Patch\n*** Update File: Sources/App.swift\n*** End Patch"]),
            ("local.delete", ["path": "Sources/Old.swift"]),
            ("local.move", [
                "sourcePath": "Sources/Old.swift",
                "destinationPath": "Sources/New.swift",
            ]),
            ("xcode.XcodeWrite", ["filePath": "Sources/New.swift", "content": "let value = 1\n"]),
            ("xcode.XcodeUpdate", ["filePath": "Sources/App.swift", "content": "let value = 2\n"]),
            ("xcode.XcodeRM", ["filePath": "Sources/Old.swift"]),
            ("xcode.XcodeMV", [
                "sourcePath": "Sources/Old.swift",
                "destinationPath": "Sources/New.swift",
            ]),
        ]
    }

    /// The presentation the `xcode` feature gives `XcodeMV`: a move whose
    /// target is the destination and whose source is the `from` metadata.
    private static let xcodeMovePresentation = ToolPresentationDefinition(
        title: "Xcode file",
        action: "Move",
        kind: .move,
        target: .argument(["destinationPath", "destination_path", "to"], format: .path),
        metadata: [
            ToolPresentationMetadataDefinition(
                label: "from",
                value: .argument(["sourcePath", "source_path", "from"], format: .path)
            )
        ]
    )

    /// The presentation the `git-tools` feature gives `git.restore`.
    private static let gitRestorePresentation = ToolPresentationDefinition(
        title: "Git files",
        action: "Restore",
        kind: .edit,
        target: .argument(["paths", "path"], format: .path)
    )

    /// Every tool that changes files of the project is an `edit` when the call
    /// names a location, and the completion of the call repeats the same kind:
    /// a deletion and a move included, since the client builds the artifact of
    /// every changed file, of a removed one too.
    @Test
    func everyFileEditingToolIsAnEditWhenItNamesALocation() {
        for tool in Self.fileEditingTools() {
            let call = presentedToolCall(
                id: "call_\(tool.name)",
                name: tool.name,
                argumentsObject: tool.arguments,
                argumentsJSON: "{}"
            )
            #expect(Self.kind(of: call) == "edit", "\(tool.name)")
            #expect(Self.completionKind(of: call) == "edit", "\(tool.name)")
            #expect(!Self.locations(of: call).isEmpty, "\(tool.name)")
        }
    }

    /// The same tools without a location cannot name a changed file, so the
    /// client is given the open kind and shows the title.
    @Test
    func aFileEditingToolWithoutALocationIsOther() {
        for tool in Self.fileEditingTools() {
            let call = presentedToolCall(
                id: "call_no_location_\(tool.name)",
                name: tool.name,
                argumentsObject: ["description": "No file path here"],
                argumentsJSON: #"{"description":"No file path here"}"#
            )
            #expect(Self.kind(of: call) == "other", "\(tool.name)")
            #expect(Self.completionKind(of: call) == "other", "\(tool.name)")
        }
    }

    /// A directory is not a file the client tracks as modified, so the tools
    /// that create one stay `other` even when the call names a path.
    @Test
    func aDirectoryCreationIsNotAnEdit() {
        let mkdir = presentedToolCall(
            id: "call_mkdir",
            name: "local.mkdir",
            argumentsObject: ["path": "Sources/Generated"],
            argumentsJSON: #"{"path":"Sources/Generated"}"#
        )
        let xcodeMakeDir = presentedToolCall(
            id: "call_xcode_make_dir",
            name: "xcode.XcodeMakeDir",
            argumentsObject: ["filePath": "Sources/Generated"],
            argumentsJSON: #"{"filePath":"Sources/Generated"}"#
        )

        #expect(Self.kind(of: mkdir) == "other")
        #expect(Self.completionKind(of: mkdir) == "other")
        #expect(Self.kind(of: xcodeMakeDir) == "other")
        #expect(Self.locations(of: mkdir) == ["/tmp/acp-workspace/Sources/Generated"])
    }

    /// The `xcode.*` file tools are `edit` as well, so a file they write keeps
    /// the artifact, a creation included.
    @Test
    func theXcodeFileToolsAreEdits() {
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
        #expect(Self.kind(of: remove) == "edit")
        let locations = ZenCODEACPBridge.toolCallCreateUpdate(
            for: write,
            workingDirectory: Self.workspace
        )["locations"] as? [[String: Any]]
        #expect(locations?.first?["path"] as? String == "/tmp/acp-workspace/Sources/New.swift")
    }

    /// The Xcode move accepts its two paths as the canonical `sourcePath` and
    /// `destinationPath` or as the `from`/`to` and snake_case aliases. The call
    /// keeps the arguments the model issued, so every spelling must resolve to
    /// the file the move touches, and the `edit` kind must survive both the
    /// start and the completion with the real on-disk paths.
    @Test
    func theXcodeMoveIsAnEditAndKeepsBothLocationsWithEveryAlias() throws {
        let fromTo = presentedToolCall(
            id: "call_xcode_mv",
            name: "xcode.XcodeMV",
            argumentsObject: [
                "tabIdentifier": "window-1",
                "from": "App/Old.swift",
                "to": "App/New.swift",
            ],
            argumentsJSON: #"{"tabIdentifier":"window-1","from":"App/Old.swift","to":"App/New.swift"}"#,
            presentation: Self.xcodeMovePresentation
        )
        let snakeCase = presentedToolCall(
            id: "call_xcode_mv_snake",
            name: "xcode.XcodeMV",
            argumentsObject: [
                "source_path": "App/Snake.swift",
                "destination_path": "App/SnakeMoved.swift",
            ],
            argumentsJSON: #"{"source_path":"App/Snake.swift","destination_path":"App/SnakeMoved.swift"}"#,
            presentation: Self.xcodeMovePresentation
        )

        #expect(Self.kind(of: fromTo) == "edit")
        #expect(Self.locations(of: fromTo) == [
            "/tmp/acp-workspace/App/Old.swift",
            "/tmp/acp-workspace/App/New.swift",
        ])
        #expect(Self.kind(of: snakeCase) == "edit")
        #expect(Self.locations(of: snakeCase) == [
            "/tmp/acp-workspace/App/Snake.swift",
            "/tmp/acp-workspace/App/SnakeMoved.swift",
        ])

        // The same move once recorded: the completion publishes the deleted
        // source and the added destination and keeps the `edit` kind.
        let result = DirectAgentToolResult(
            output: "Moved App/Old.swift to App/New.swift",
            summary: "Moved App/Old.swift to App/New.swift",
            fileChanges: [
                .init(path: "App/Old.swift", oldText: "let value = 1\n", newText: nil),
                .init(path: "App/New.swift", oldText: nil, newText: "let value = 1\n"),
            ]
        )
        let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: fromTo,
            result: result,
            workingDirectory: Self.workspace
        )
        #expect(completion["kind"] as? String == "edit")
        let completionLocations = try #require(completion["locations"] as? [[String: Any]])
        #expect(completionLocations.compactMap { $0["path"] as? String } == [
            "/tmp/acp-workspace/App/Old.swift",
            "/tmp/acp-workspace/App/New.swift",
        ])
        let content = try #require(completion["content"] as? [[String: Any]])
        let texts = content.compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
        #expect(texts.contains { $0.hasPrefix("Files changed by xcode.XcodeMV:") })
    }

    /// A file the turn creates is an `edit` too: its completion publishes the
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

    /// Reading, searching, and running change no file of the project: the
    /// client shows our title on their rows instead of a label of its own
    /// (`AgentSearch`, `AgentRead`, `Terminal Command`), which would ignore it.
    @Test
    func theReadsSearchesCommandsAndFetchesAreOther() {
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

        #expect(Self.kind(of: read) == "other")
        #expect(Self.kind(of: inspect) == "other")
        #expect(Self.kind(of: search) == "other")
        #expect(Self.kind(of: command) == "other")
        #expect(Self.kind(of: fetch) == "other")
    }

    /// A mutation that changes no file of the project is `other` as well, even
    /// when its call names a path: a client that trusted the kind would build
    /// an artifact for a task, a to-do, a memory entry, a sub-agent, a feature,
    /// or the git index.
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
        let todoWrite = presentedToolCall(
            id: "call_todo",
            name: "todo.write",
            argumentsObject: ["id": "step-1", "status": "completed"],
            argumentsJSON: #"{"id":"step-1","status":"completed"}"#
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
        #expect(Self.kind(of: todoWrite) == "other")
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

    /// A `git.restore` that discards worktree changes rewrites the named files,
    /// so it is an `edit`; a staged-only restore changes the git index and is
    /// `other`. The pathspecs are resolved where git resolves them (the
    /// repository directory, `workingDirectory`), a collective pathspec never
    /// becomes a file, and the repository directory is never one either.
    @Test
    func theGitRestoreIsAnEditOnlyWhenItDiscardsWorktreeChanges() throws {
        let discard = presentedToolCall(
            id: "call_git_restore",
            name: "git.restore",
            argumentsObject: [
                "worktree": true,
                "discardChanges": true,
                "paths": ["Sources/App.swift", "*.md", "."],
                "workingDirectory": "Packages/App",
            ],
            argumentsJSON: #"{"worktree":true,"discardChanges":true,"paths":["Sources/App.swift","*.md","."],"workingDirectory":"Packages/App"}"#,
            presentation: Self.gitRestorePresentation
        )
        let singlePath = presentedToolCall(
            id: "call_git_restore_path",
            name: "git.restore",
            argumentsObject: ["worktree": true, "discardChanges": true, "path": "Package.swift"],
            argumentsJSON: #"{"worktree":true,"discardChanges":true,"path":"Package.swift"}"#,
            presentation: Self.gitRestorePresentation
        )
        // A JSON `null` decodes as an absent `paths`, so `path` stays in charge.
        let nullPaths = presentedToolCall(
            id: "call_git_restore_null_paths",
            name: "git.restore",
            argumentsObject: [
                "worktree": true,
                "discardChanges": true,
                "paths": NSNull(),
                "path": "Package.swift",
            ],
            argumentsJSON: #"{"worktree":true,"discardChanges":true,"paths":null,"path":"Package.swift"}"#,
            presentation: Self.gitRestorePresentation
        )
        // Git receives each pathspec literally: no shell expands `~`, and a
        // leading space is part of the file name.
        let literalPaths = presentedToolCall(
            id: "call_git_restore_literal",
            name: "git.restore",
            argumentsObject: [
                "worktree": true,
                "discardChanges": true,
                "paths": ["~/draft ~.swift", " leading.swift"],
            ],
            argumentsJSON: #"{"worktree":true,"discardChanges":true,"paths":["~/draft ~.swift"," leading.swift"]}"#,
            presentation: Self.gitRestorePresentation
        )
        let stagedOnly = presentedToolCall(
            id: "call_git_restore_staged",
            name: "git.restore",
            argumentsObject: ["staged": true, "paths": ["Sources/App.swift"]],
            argumentsJSON: #"{"staged":true,"paths":["Sources/App.swift"]}"#,
            presentation: Self.gitRestorePresentation
        )

        #expect(Self.kind(of: discard) == "edit")
        #expect(Self.locations(of: discard) == [
            "/tmp/acp-workspace/Packages/App/Sources/App.swift",
        ])
        #expect(Self.kind(of: singlePath) == "edit")
        #expect(Self.locations(of: singlePath) == ["/tmp/acp-workspace/Package.swift"])
        #expect(Self.kind(of: nullPaths) == "edit")
        #expect(Self.locations(of: nullPaths) == ["/tmp/acp-workspace/Package.swift"])
        #expect(Self.kind(of: literalPaths) == "edit")
        #expect(Self.locations(of: literalPaths) == [
            "/tmp/acp-workspace/~/draft ~.swift",
            "/tmp/acp-workspace/ leading.swift",
        ])

        let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: discard,
            result: DirectAgentToolResult(
                output: "Restored 1 file from HEAD",
                summary: "Restored 1 file from HEAD"
            ),
            workingDirectory: Self.workspace
        )
        #expect(completion["kind"] as? String == "edit")
        let completionLocations = try #require(completion["locations"] as? [[String: Any]])
        #expect(completionLocations.compactMap { $0["path"] as? String } == [
            "/tmp/acp-workspace/Packages/App/Sources/App.swift",
        ])

        // The index is not a file of the project: staging stays generic, and
        // the pathspec it names is still shown (as it is for `git.add`).
        #expect(Self.kind(of: stagedOnly) == "other")
        #expect(Self.locations(of: stagedOnly) == ["/tmp/acp-workspace/Sources/App.swift"])
        let stagedCompletion = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: stagedOnly,
            result: DirectAgentToolResult(output: "Restored 1 path", summary: "Restored 1 path"),
            workingDirectory: Self.workspace
        )
        #expect(stagedCompletion["kind"] as? String == "other")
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
        #expect(replay.objectValue?["kind"] == .string("other"))
        #expect(live["kind"] as? String == "other")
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
        #expect(kinds == ["other", "other"])
        let title = try #require(updates.first?["title"] as? String)
        #expect(title.hasPrefix("search.grep"))
    }

    /// The client knows two kinds only: `edit` for a call that changes files of
    /// the project, `other` for everything else.
    @Test
    func everyToolCallIsAnEditOrAnOther() {
        let clientKinds: Set<String> = [ACPToolKind.edit.rawValue, ACPToolKind.other.rawValue]
        let calls = Self.fileEditingTools().flatMap { tool in
            [
                presentedToolCall(
                    id: "call_\(tool.name)",
                    name: tool.name,
                    argumentsObject: tool.arguments,
                    argumentsJSON: "{}"
                ),
                presentedToolCall(
                    id: "call_no_location_\(tool.name)",
                    name: tool.name,
                    argumentsObject: ["description": "No file path here"],
                    argumentsJSON: "{}"
                ),
            ]
        } + [
            presentedToolCall(
                id: "call_mkdir",
                name: "local.mkdir",
                argumentsObject: ["path": "Sources/Generated"],
                argumentsJSON: #"{"path":"Sources/Generated"}"#
            ),
            presentedToolCall(
                id: "call_exec",
                name: "local.exec",
                argumentsObject: ["command": "swift build"],
                argumentsJSON: #"{"command":"swift build"}"#
            ),
        ]
        for call in calls {
            for update in [
                ZenCODEACPBridge.toolCallCreateUpdate(for: call, workingDirectory: Self.workspace),
                ZenCODEACPBridge.toolCallCompletionUpdate(
                    for: call,
                    result: DirectAgentToolResult(output: "done", summary: "done"),
                    workingDirectory: Self.workspace
                ),
            ] {
                let kind = update["kind"] as? String ?? ""
                #expect(clientKinds.contains(kind), "\(call.name)")
            }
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
