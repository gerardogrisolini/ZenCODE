//
//  ACPWireCompatibilityTests+ToolCalls.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Wire compatibility tests of the ACP tool-call updates: the v1 keys, the
//  complete create and completion payloads (standard `name` and `rawInput`
//  on the `tool_call`, the tool and its arguments as the first `content`
//  block of both updates, the result and the changed files after it, no
//  `_meta` copies, no title on the completion), tool kinds, locations, and
//  titles (the tool's name, then its target).
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

extension ACPCompatibilityTests {

    @Test
    func toolCallCreatePreservesCompleteWirePayloadAndJSONWrapper() throws {
        let toolCall = presentedToolCall(
            id: "call_wire",
            name: "local.exec",
            argumentsObject: ["command": "swift test", "workingDirectory": "Sources"],
            argumentsJSON: #"{"command":"swift test","workingDirectory":"Sources"}"#
        )
        let workspace = URL(fileURLWithPath: "/tmp/acp-workspace")
        let expected: JSONValue = .object([
            "sessionUpdate": .string("tool_call"),
            "toolCallId": .string("call_wire"),
            "name": .string("local.exec"),
            "title": .string("local.exec swift test"),
            "kind": .string("execute"),
            "status": .string("pending"),
            "content": .array([Self.textBlock("""
            Tool: local.exec
            Arguments:
              command: swift test
              workingDirectory: Sources
            """)]),
            "locations": .array([.object(["path": .string("/tmp/acp-workspace/Sources")])]),
            "rawInput": .object([
                "command": .string("swift test"),
                "workingDirectory": .string("Sources"),
            ]),
        ])
        let update = ZenCODEACPBridge.toolCallCreateUpdate(for: toolCall, workingDirectory: workspace)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: update))
        #expect(decoded == expected)
        #expect(ZenCODEACPBridge.toolCallCreateJSONUpdate(for: toolCall, workingDirectory: workspace) == expected)
    }

    private static func textBlock(_ text: String) -> JSONValue {
        .object(["type": .string("content"), "content": .object([
            "type": .string("text"), "text": .string(text),
        ])])
    }

    /// Every completion repeats the tool and its arguments first (ACP replaces
    /// the content of the `tool_call`), then the result, then the lines that
    /// name the tool that changed each file, then the diffs.
    @Test
    func toolCallCompletionPreservesCompleteWirePayloadAndJSONWrapper() throws {
        let toolCall = presentedToolCall(
            id: "call_wire",
            name: "local.exec",
            argumentsObject: ["command": "swift test", "workingDirectory": "Sources"],
            argumentsJSON: #"{"command":"swift test","workingDirectory":"Sources"}"#
        )
        let workspace = URL(fileURLWithPath: "/tmp/acp-workspace")
        let arguments = Self.textBlock("""
        Tool: local.exec
        Arguments:
          command: swift test
          workingDirectory: Sources
        """)
        let cases: [(
            output: String,
            summary: String,
            status: DirectAgentToolResult.Status,
            wireStatus: String,
            fileChanges: [OperationFileChange],
            content: [JSONValue]
        )] = [
            ("", "", .completed, "completed", [], []),
            (" \n\t", "No output", .completed, "completed", [], []),
            ("", "", .failed, "failed", [], []),
            (" \n\t", "Denied", .permissionDenied, "failed", [], []),
            (" Done.\n", "Success", .completed, "completed", [], [Self.textBlock(" Done.\n")]),
            ("Failure details", "Failed", .failed, "failed", [], [Self.textBlock("Failure details")]),
            ("Tool error: unavailable", "Error", .completed, "failed", [], [
                Self.textBlock("Tool error: unavailable"),
            ]),
            (
                "output",
                "summary",
                .completed,
                "completed",
                [
                    .init(path: "/tmp/new.swift", oldText: nil, newText: "new"),
                    .init(
                        path: "/tmp/fallback.swift",
                        oldText: nil,
                        newText: nil,
                        explanation: "Diff unavailable"
                    ),
                    .init(path: "/tmp/old.swift", oldText: "old", newText: nil),
                ],
                [
                    Self.textBlock("summary\n\noutput"),
                    Self.textBlock("""
                    Files changed by local.exec:
                    - added /tmp/new.swift (+1 -0)
                    - changed /tmp/fallback.swift
                    - deleted /tmp/old.swift (+0 -1)
                    """),
                    .object([
                        "type": .string("diff"),
                        "path": .string("/tmp/new.swift"),
                        "oldText": .null,
                        "newText": .string("new"),
                    ]),
                    Self.textBlock("/tmp/fallback.swift: Diff unavailable"),
                    .object([
                        "type": .string("diff"),
                        "path": .string("/tmp/old.swift"),
                        "oldText": .string("old"),
                        "newText": .string(""),
                    ]),
                ]
            ),
            (
                "same",
                "same",
                .completed,
                "completed",
                [.init(path: "/tmp/fallback.swift", oldText: nil, newText: nil, explanation: "Diff unavailable")],
                [
                    Self.textBlock("same"),
                    Self.textBlock("Files changed by local.exec:\n- changed /tmp/fallback.swift"),
                    Self.textBlock("/tmp/fallback.swift: Diff unavailable"),
                ]
            ),
        ]
        for fixture in cases {
            let result = DirectAgentToolResult(
                output: fixture.output,
                summary: fixture.summary,
                modelOutput: "Not part of the ACP payload",
                status: fixture.status,
                fileChanges: fixture.fileChanges
            )
            let expected = JSONValue.object([
                "sessionUpdate": .string("tool_call_update"),
                "toolCallId": .string("call_wire"),
                "kind": .string("execute"),
                "status": .string(fixture.wireStatus),
                "locations": .array(
                    (fixture.fileChanges.isEmpty
                        ? ["/tmp/acp-workspace/Sources"]
                        : fixture.fileChanges.map(\.path))
                        .map { .object(["path": .string($0)]) }
                ),
                "content": .array([arguments] + fixture.content),
            ])
            let update = ZenCODEACPBridge.toolCallCompletionUpdate(
                for: toolCall, result: result, workingDirectory: workspace
            )
            let decoded = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: update))
            #expect(decoded == expected)
            #expect(ZenCODEACPBridge.toolCallCompletionJSONUpdate(
                for: toolCall, result: result, workingDirectory: workspace
            ) == expected)
        }
    }

    /// A delegated agent's completion names the agent in the arguments block
    /// and in the line that names the tool that changed each file.
    @Test
    func delegatedCompletionNamesTheAgentInTheArgumentsAndTheFileChanges() throws {
        let toolCall = presentedToolCall(
            id: "call_write",
            name: "local.write",
            argumentsObject: ["path": "Sources/New.swift", "content": "let value = 1\n"],
            argumentsJSON: #"{"path":"Sources/New.swift","content":"let value = 1\n"}"#
        )
        let workspace = URL(fileURLWithPath: "/tmp/acp-workspace")
        let result = DirectAgentToolResult(
            output: "Wrote Sources/New.swift",
            summary: "Wrote Sources/New.swift",
            fileChanges: [.init(path: "Sources/New.swift", oldText: nil, newText: "let value = 1\n")]
        )

        let update = try #require(ZenCODEACPBridge.toolCallCompletionJSONUpdate(
            for: toolCall, result: result, workingDirectory: workspace, delegatedAgentName: "Worker"
        ).objectValue)

        #expect(update["title"] == nil)
        #expect(update["content"] == .array([
            Self.textBlock("""
            Tool: local.write
            Agent: Worker
            Arguments:
              content: let value = 1… (2 lines, 14 characters)
              path: Sources/New.swift
            """),
            Self.textBlock("Wrote Sources/New.swift"),
            Self.textBlock("""
            Files changed by local.write (agent Worker):
            - added Sources/New.swift (+1 -0)
            """),
            .object([
                "type": .string("diff"),
                "path": .string("/tmp/acp-workspace/Sources/New.swift"),
                "oldText": .null,
                "newText": .string("let value = 1\n"),
            ]),
        ]))
    }

    @Test
    func toolCallAndCompletionShareTheKindOfTheCall() {
        let inspectToolCall = presentedToolCall(
            id: "call_inspect",
            name: "local.inspect",
            argumentsObject: ["path": "/tmp/workspace/alpha.swift"],
            argumentsJSON: #"{"path":"/tmp/workspace/alpha.swift"}"#
        )
        let directoryCreationToolCall = presentedToolCall(
            id: "call_mkdir",
            name: "local.mkdir",
            argumentsObject: ["path": "/tmp/workspace/new"],
            argumentsJSON: #"{"path":"/tmp/workspace/new"}"#
        )
        let fileWriteToolCall = presentedToolCall(
            id: "call_write",
            name: "local.write",
            argumentsObject: ["path": "/tmp/workspace/alpha.swift", "content": "let a = 1\n"],
            argumentsJSON: #"{"path":"/tmp/workspace/alpha.swift","content":"let a = 1\n"}"#
        )
        let taskCreationToolCall = presentedToolCall(
            id: "call_tasks",
            name: "tasks.create",
            argumentsObject: ["title": "Ship the fix"],
            argumentsJSON: #"{"title":"Ship the fix"}"#
        )
        let taskUpdateToolCall = presentedToolCall(
            id: "call_task_update",
            name: "tasks.update",
            argumentsObject: ["id": "task-1", "status": "completed"],
            argumentsJSON: #"{"id":"task-1","status":"completed"}"#
        )
        let featureToolCall = presentedToolCall(
            id: "call_feature",
            name: "feature.enable",
            argumentsObject: ["id": "sample-tools"],
            argumentsJSON: #"{"id":"sample-tools"}"#
        )

        for (toolCall, kind) in [
            (inspectToolCall, "read"),
            (directoryCreationToolCall, "other"),
            (fileWriteToolCall, "edit"),
            (taskCreationToolCall, "other"),
            (taskUpdateToolCall, "other"),
            (featureToolCall, "other")
        ] {
            let create = ZenCODEACPBridge.toolCallCreateUpdate(for: toolCall)
            let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
                for: toolCall,
                result: DirectAgentToolResult(output: "done", summary: "done")
            )
            for update in [create, completion] {
                #expect(update["kind"] as? String == kind, "\(toolCall.name)")
            }
        }
    }

    /// A call for ``toolKindFollowsTheDeclaredPresentationAndTheChangedFiles(_:)``.
    struct KindFixture: Sendable {
        let kind: String
        let declared: ToolPresentationKind?
        var name = "sample.call"
        /// Declares that the call changes files of the project.
        var editsFiles = false
        var path: String? = "a.swift"
        var format = ToolPresentationValueFormat.path
    }

    @Test(arguments: [
        KindFixture(kind: "read", declared: .read),
        KindFixture(kind: "read", declared: .read, path: nil),
        KindFixture(kind: "read", declared: .inspect),
        KindFixture(kind: "fetch", declared: .read, format: .url),
        KindFixture(kind: "search", declared: .search),
        KindFixture(kind: "execute", declared: .execute),
        // A mutation that changes no file of the project.
        KindFixture(kind: "other", declared: .create),
        KindFixture(kind: "other", declared: .edit),
        KindFixture(kind: "other", declared: .delete),
        KindFixture(kind: "other", declared: .move),
        KindFixture(kind: "other", declared: .communicate),
        KindFixture(kind: "other", declared: .manage),
        KindFixture(kind: "other", declared: .other),
        KindFixture(kind: "other", declared: nil),
        // Changes of files of the project, which need a file to name.
        KindFixture(kind: "edit", declared: .create, editsFiles: true),
        KindFixture(kind: "edit", declared: .edit, editsFiles: true),
        KindFixture(kind: "delete", declared: .delete, editsFiles: true),
        KindFixture(kind: "move", declared: .move, editsFiles: true),
        KindFixture(kind: "other", declared: .delete, editsFiles: true, path: nil),
        // Core file tools without a presentation.
        KindFixture(kind: "delete", declared: nil, name: "local.delete"),
        KindFixture(kind: "move", declared: nil, name: "local.move"),
        KindFixture(kind: "edit", declared: nil, name: "local.write")
    ])
    func toolKindFollowsTheDeclaredPresentationAndTheChangedFiles(_ fixture: KindFixture) {
        let toolCall = DirectAgentToolCall(
            id: "call_kind",
            name: fixture.name,
            argumentsObject: fixture.path.map { ["path": $0] } ?? [:],
            argumentsJSON: "{}",
            presentation: fixture.declared.map {
                .standard(
                    title: "Sample",
                    action: "Use",
                    kind: $0,
                    targetKeyPaths: ["path"],
                    targetFormat: fixture.format
                )
            },
            hostContract: fixture.editsFiles
                ? ToolHostContract(fileAccess: ToolFileAccess(editsFilesWhen: []))
                : nil
        )

        let create = ZenCODEACPBridge.toolCallCreateUpdate(for: toolCall)
        let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: toolCall,
            result: DirectAgentToolResult(output: "done", summary: "done")
        )

        #expect(create["kind"] as? String == fixture.kind)
        #expect(completion["kind"] as? String == fixture.kind)
    }

    /// Xcode 27.3 aborts when it looks up the path of a directory that was just
    /// removed, so the removal of one names no file, also in its completion,
    /// where the recorder reports the directory.
    @Test
    func directoryRemovalIsNoFileOperation() throws {
        let toolCall = presentedToolCall(
            id: "call_delete_directory",
            name: "local.delete",
            argumentsObject: ["path": "Demo", "recursive": true],
            argumentsJSON: #"{"path":"Demo","recursive":true}"#
        )
        let workspace = URL(fileURLWithPath: "/tmp/acp-workspace")
        let create = ZenCODEACPBridge.toolCallCreateUpdate(for: toolCall, workingDirectory: workspace)
        let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: toolCall,
            result: DirectAgentToolResult(output: "Deleted Demo.", summary: "Deleted Demo.", fileChanges: [
                .init(path: "Demo", oldText: nil, newText: nil, explanation: "Diff unavailable.")
            ]),
            workingDirectory: workspace
        )

        for update in [create, completion] {
            #expect(update["kind"] as? String == "other")
            #expect(try #require(update["locations"] as? [[String: Any]]).isEmpty)
        }
        #expect(create["title"] as? String == "local.delete Demo")
    }

    @Test
    func toolCallLocationsResolveRelativePathsAgainstTheSessionWorkspace() {
        let workspaceURL = URL(fileURLWithPath: "/tmp/acp-workspace")
        let relativeToolCall = presentedToolCall(
            id: "call_grep",
            name: "search.grep",
            argumentsObject: [
                "pattern": "needle",
                "path": "Sources/App"
            ],
            argumentsJSON: #"{"pattern":"needle","path":"Sources/App"}"#
        )
        let absoluteToolCall = presentedToolCall(
            id: "call_read",
            name: "local.read",
            argumentsObject: ["path": "/tmp/other/beta.swift"],
            argumentsJSON: #"{"path":"/tmp/other/beta.swift"}"#
        )

        let relativeLocations = ZenCODEACPBridge.toolLocations(
            for: relativeToolCall,
            workingDirectory: workspaceURL
        )
        let absoluteLocations = ZenCODEACPBridge.toolLocations(
            for: absoluteToolCall,
            workingDirectory: workspaceURL
        )

        #expect(relativeLocations.count == 1)
        #expect(relativeLocations.first?["path"] as? String == "/tmp/acp-workspace/Sources/App")
        #expect(absoluteLocations.first?["path"] as? String == "/tmp/other/beta.swift")

        let update = ZenCODEACPBridge.toolCallCreateUpdate(
            for: relativeToolCall,
            workingDirectory: workspaceURL
        )
        let updateLocations = update["locations"] as? [[String: Any]] ?? []
        #expect(updateLocations.first?["path"] as? String == "/tmp/acp-workspace/Sources/App")
    }

    @Test
    func toolCallUpdatesNeverCarryRawInputOrRawOutputInMeta() throws {
        let toolCalls = [
            presentedToolCall(
                id: "call_exec",
                name: "local.exec",
                argumentsObject: ["command": "swift test"],
                argumentsJSON: #"{"command":"swift test"}"#
            ),
            presentedToolCall(
                id: "call_grep",
                name: "search.grep",
                argumentsObject: ["pattern": "needle"],
                argumentsJSON: #"{"pattern":"needle"}"#
            ),
            DirectAgentToolCall(
                id: "call_mcp",
                name: "sample-server.Build",
                argumentsObject: ["tabIdentifier": "windowtab1"],
                argumentsJSON: #"{"tabIdentifier":"windowtab1"}"#
            ),
        ]
        let result = DirectAgentToolResult(output: "Build complete.", summary: "Build complete.")

        for toolCall in toolCalls {
            let create = try #require(ZenCODEACPBridge.toolCallCreateJSONUpdate(for: toolCall).objectValue)
            let completion = try #require(
                ZenCODEACPBridge.toolCallCompletionJSONUpdate(for: toolCall, result: result).objectValue
            )
            for update in [create, completion] {
                let meta = update["_meta"]?.objectValue ?? [:]
                #expect(meta["rawInput"] == nil)
                #expect(meta["rawOutput"] == nil)
            }
            // The result goes out once, as `content` after the tool and its
            // arguments, which the `tool_call` and its completion both list;
            // `rawInput` goes out once, on the `tool_call`.
            #expect(completion["rawOutput"] == nil)
            #expect(completion["rawInput"] == nil)
            #expect(completion["name"] == nil)
            #expect(create["rawOutput"] == nil)
            #expect(create["content"]?.arrayValue?.count == 1)
            #expect(completion["content"]?.arrayValue?.count == 2)
            #expect(completion["content"]?.arrayValue?.first == create["content"]?.arrayValue?.first)
        }
    }
}
