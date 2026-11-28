//
//  ACPWireCompatibilityTests+ToolCalls.swift
//  ZenCODE
//
//  Wire compatibility tests of the ACP tool-call updates: the v1 keys, the
//  complete create and completion payloads (standard `name` and `rawInput`
//  on the `tool_call`, the tool and its arguments as the first `content`
//  block of both updates, the result and the changed files after it, no
//  `_meta` copies, no title on the completion), tool kinds, locations, and
//  titles (the tool's name, then its target).
//

import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

extension ACPCompatibilityTests {
    @Test
    func toolCallUpdatesUseACPv1WireKeys() throws {
        let toolCall = presentedToolCall(
            id: "call_001",
            name: "local.exec",
            argumentsObject: [
                "command": "swift test",
                "workingDirectory": "/tmp/workspace"
            ],
            argumentsJSON: #"{"command":"swift test","workingDirectory":"/tmp/workspace"}"#
        )

        let create = ZenCODEACPBridge.toolCallCreateUpdate(for: toolCall)
        #expect(create["sessionUpdate"] as? String == "tool_call")
        #expect(create["toolCallId"] as? String == "call_001")
        #expect(create["title"] as? String == "local.exec swift test")
        #expect(create["name"] as? String == "local.exec")
        #expect(create["status"] as? String == "pending")
        #expect(create["tool_call_id"] == nil)

        let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: toolCall,
            result: DirectAgentToolResult(
                output: "Build complete.",
                summary: "Build complete."
            )
        )
        #expect(completion["sessionUpdate"] as? String == "tool_call_update")
        #expect(completion["toolCallId"] as? String == "call_001")
        #expect(completion["title"] == nil)
        #expect(completion["status"] as? String == "completed")
    }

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
    func completionLocationsIncludeEveryRecordedChangedFile() {
        let toolCall = presentedToolCall(
            id: "call_multi_file",
            name: "local.exec",
            argumentsObject: [
                "command": "swiftgen previews",
                "workingDirectory": "Sources"
            ],
            argumentsJSON: #"{"command":"swiftgen previews","workingDirectory":"Sources"}"#
        )
        let paths = (1...6).map { "/tmp/acp-workspace/Sources/Preview\($0).swift" }
        let changes = paths.map { path in
            OperationFileChange(path: path, oldText: "old\n", newText: "new\n")
        }

        let update = ZenCODEACPBridge.toolCallCompletionJSONUpdate(
            for: toolCall,
            result: DirectAgentToolResult(
                output: "updated six files",
                summary: "updated six files",
                fileChanges: changes
            ),
            workingDirectory: URL(fileURLWithPath: "/tmp/acp-workspace")
        )
        let locations = update.objectValue?["locations"]?.arrayValue?.compactMap {
            $0.objectValue?["path"]?.acpStringValue
        } ?? []
        let diffPaths = update.objectValue?["content"]?.arrayValue?.compactMap { content -> String? in
            guard content.objectValue?["type"] == .string("diff") else {
                return nil
            }
            return content.objectValue?["path"]?.acpStringValue
        } ?? []

        #expect(locations == paths)
        #expect(diffPaths == paths)
    }

    @Test
    func emptyToolResultsDoNotEmitEmptyContentBlocks() throws {
        let toolCall = presentedToolCall(
            id: "call_empty",
            name: "search.grep",
            argumentsObject: ["pattern": "missing"],
            argumentsJSON: #"{"pattern":"missing"}"#
        )

        let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: toolCall,
            result: DirectAgentToolResult(output: " \n", summary: "No matches")
        )

        #expect(completion["status"] as? String == "completed")
        // The tool and its arguments are the whole content: no block for a
        // blank result.
        let content = try #require(completion["content"] as? [[String: Any]])
        #expect(content.count == 1)
        let text = ((content.first?["content"] as? [String: Any])?["text"]) as? String
        #expect(text == "Tool: search.grep\nArguments:\n  pattern: missing")
        #expect(completion["rawOutput"] == nil)
        #expect(completion["_meta"] == nil)
    }

    @Test
    func toolCallUpdatesOnlyUseProtocolToolKinds() {
        let acpToolKinds: Set<String> = [
            "read", "edit", "delete", "move", "search",
            "execute", "think", "fetch", "switch_mode", "other"
        ]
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
        let taskCreationToolCall = presentedToolCall(
            id: "call_tasks",
            name: "tasks.create",
            argumentsObject: ["title": "Ship the fix"],
            argumentsJSON: #"{"title":"Ship the fix"}"#
        )
        let featureToolCall = presentedToolCall(
            id: "call_feature",
            name: "feature.enable",
            argumentsObject: ["id": "git-tools"],
            argumentsJSON: #"{"id":"git-tools"}"#
        )

        #expect(ZenCODEACPBridge.toolCallCreateUpdate(for: inspectToolCall)["kind"] as? String == "read")
        #expect(ZenCODEACPBridge.toolCallCreateUpdate(for: directoryCreationToolCall)["kind"] as? String == "edit")
        #expect(ZenCODEACPBridge.toolCallCreateUpdate(for: taskCreationToolCall)["kind"] as? String == "other")
        #expect(ZenCODEACPBridge.toolCallCreateUpdate(for: featureToolCall)["kind"] as? String == "other")
        #expect(ZenCODEACPBridge.acpToolKind("destructive") == "delete")
        #expect(ZenCODEACPBridge.acpToolKind("communicate") == "other")
        #expect(ZenCODEACPBridge.acpToolKind("search") == "search")

        for toolCall in [
            inspectToolCall,
            directoryCreationToolCall,
            taskCreationToolCall,
            featureToolCall
        ] {
            let create = ZenCODEACPBridge.toolCallCreateUpdate(for: toolCall)
            let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
                for: toolCall,
                result: DirectAgentToolResult(output: "done", summary: "done")
            )
            for update in [create, completion] {
                let kind = update["kind"] as? String ?? ""
                #expect(acpToolKinds.contains(kind))
            }
        }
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
    func toolCallTitlesAppendOnlySafeFallbackTargetsWithoutPresentation() {
        let searchableToolCall = DirectAgentToolCall(
            id: "call_search",
            name: "custom.search",
            argumentsObject: [
                "query": "needle",
                "content": "sensitive payload"
            ],
            argumentsJSON: "{}"
        )
        let payloadOnlyToolCall = DirectAgentToolCall(
            id: "call_send",
            name: "custom.send",
            argumentsObject: [
                "content": "sensitive payload",
                "token": "secret"
            ],
            argumentsJSON: "{}"
        )

        #expect(ZenCODEACPBridge.toolTitle(for: searchableToolCall) == "custom.search needle")
        #expect(ZenCODEACPBridge.toolTitle(for: payloadOnlyToolCall) == "custom.send")
    }

    // MARK: Standard fields: rawInput, name, rawOutput

    @Test
    func toolCallCreateCarriesNameAndRawInputAsStandardFields() throws {
        let toolCall = presentedToolCall(
            id: "call_read",
            name: "local.read",
            argumentsObject: ["path": "Sources/App.swift", "offset": 10],
            argumentsJSON: #"{"path":"Sources/App.swift","offset":10}"#
        )

        let create = ZenCODEACPBridge.toolCallCreateJSONUpdate(for: toolCall)
        let fields = try #require(create.objectValue)

        #expect(fields["name"] == .string("local.read"))
        #expect(fields["rawInput"] == .object([
            "path": .string("Sources/App.swift"),
            "offset": .number(10),
        ]))
        #expect(fields["_meta"] == nil)
    }

    @Test
    func toolCallCreateCarriesRawInputForToolsWithoutPresentation() throws {
        let toolCall = DirectAgentToolCall(
            id: "call_mcp",
            name: "xcode-tools.XcodeRead",
            argumentsObject: ["filePath": "App/main.swift", "tabIdentifier": "windowtab1"],
            argumentsJSON: #"{"filePath":"App/main.swift","tabIdentifier":"windowtab1"}"#
        )

        let fields = try #require(ZenCODEACPBridge.toolCallCreateJSONUpdate(for: toolCall).objectValue)

        #expect(fields["name"] == .string("xcode-tools.XcodeRead"))
        #expect(fields["rawInput"] == .object([
            "filePath": .string("App/main.swift"),
            "tabIdentifier": .string("windowtab1"),
        ]))
        #expect(fields["title"] == .string("xcode-tools.XcodeRead App/main.swift"))
        #expect(fields["kind"] == .string("other"))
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
                name: "xcode-tools.BuildProject",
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

    // MARK: Titles

    @Test
    func completionHasNoTitleEvenWhenTheExecutorMeasuredTheDuration() throws {
        let toolCall = presentedToolCall(
            id: "call_timed",
            name: "local.exec",
            argumentsObject: ["command": "git diff --check HEAD"],
            argumentsJSON: #"{"command":"git diff --check HEAD"}"#
        )
        let result = DirectAgentToolResult(
            output: "",
            summary: "No whitespace errors.",
            elapsed: .milliseconds(45)
        )

        let create = try #require(ZenCODEACPBridge.toolCallCreateJSONUpdate(for: toolCall).objectValue)
        let completion = try #require(
            ZenCODEACPBridge.toolCallCompletionJSONUpdate(for: toolCall, result: result).objectValue
        )

        #expect(create["title"] == .string("local.exec git diff --check HEAD"))
        #expect(completion["title"] == nil)
        let wire = String(
            decoding: try JSONSerialization.data(withJSONObject: ZenCODEACPBridge.toolCallCompletionUpdate(
                for: toolCall, result: result
            )),
            as: UTF8.self
        )
        #expect(!wire.contains("·"))
    }

    @Test
    func shellCommandTitleNamesTheToolAndTheCommand() {
        let simple = presentedToolCall(
            id: "call_simple",
            name: "local.exec",
            argumentsObject: ["command": "swift test --filter ACP"],
            argumentsJSON: #"{"command":"swift test --filter ACP"}"#
        )
        let withDirectory = presentedToolCall(
            id: "call_directory",
            name: "local.exec",
            argumentsObject: ["command": "git diff --check HEAD", "workingDirectory": "Sources"],
            argumentsJSON: #"{"command":"git diff --check HEAD","workingDirectory":"Sources"}"#
        )

        #expect(ZenCODEACPBridge.toolTitle(for: simple) == "local.exec swift test --filter ACP")
        #expect(ZenCODEACPBridge.toolTitle(for: withDirectory) == "local.exec git diff --check HEAD")
        #expect(
            ZenCODEACPBridge.toolCallCreateUpdate(for: simple)["title"] as? String
                == "local.exec swift test --filter ACP"
        )
    }

    @Test
    func presentedToolTitleIsTheToolNameAndTarget() {
        let read = presentedToolCall(
            id: "call_read",
            name: "local.read",
            argumentsObject: ["path": "Sources/App.swift"],
            argumentsJSON: #"{"path":"Sources/App.swift"}"#
        )
        let search = presentedToolCall(
            id: "call_search",
            name: "search.grep",
            argumentsObject: ["pattern": "needle", "path": "Sources"],
            argumentsJSON: #"{"pattern":"needle","path":"Sources"}"#
        )
        let list = presentedToolCall(
            id: "call_list",
            name: "local.ls",
            argumentsObject: ["path": "Sources/ZenCODECore"],
            argumentsJSON: #"{"path":"Sources/ZenCODECore"}"#
        )
        let pwd = presentedToolCall(
            id: "call_pwd",
            name: "local.pwd",
            argumentsObject: [:],
            argumentsJSON: "{}"
        )

        #expect(ZenCODEACPBridge.toolTitle(for: read) == "local.read Sources/App.swift")
        #expect(ZenCODEACPBridge.toolTitle(for: search) == "search.grep needle")
        #expect(ZenCODEACPBridge.toolTitle(for: list) == "local.ls Sources/ZenCODECore")
        // No target and no argument: the semantic title of the tool completes
        // the name, instead of a context-free verb.
        #expect(ZenCODEACPBridge.toolTitle(for: pwd) == "local.pwd Working directory")
    }

    @Test
    func presentationWithoutActionFallsBackToTheToolName() {
        let toolCall = presentedToolCall(
            id: "call_custom",
            name: "custom.inspect",
            argumentsObject: ["path": "Sources/App.swift"],
            argumentsJSON: #"{"path":"Sources/App.swift"}"#,
            presentation: ToolPresentationDefinition(
                title: "Inspect",
                action: nil,
                kind: .inspect,
                target: .argument(["path"], format: .path)
            )
        )
        let withoutTarget = presentedToolCall(
            id: "call_custom_bare",
            name: "custom.refresh",
            argumentsObject: [:],
            argumentsJSON: "{}",
            presentation: ToolPresentationDefinition(title: "Refresh", action: "Refresh", kind: .other)
        )

        #expect(ZenCODEACPBridge.toolTitle(for: toolCall) == "custom.inspect Sources/App.swift")
        // The title names the tool even when its presentation has an action
        // and no target.
        #expect(ZenCODEACPBridge.toolTitle(for: withoutTarget) == "custom.refresh")
    }

    @Test
    func toolWithoutPresentationIsTitledWithItsProgrammaticNameAndTarget() {
        let withTarget = DirectAgentToolCall(
            id: "call_mcp_target",
            name: "xcode-tools.XcodeRead",
            argumentsObject: ["filePath": "App/main.swift"],
            argumentsJSON: #"{"filePath":"App/main.swift"}"#
        )
        let withoutTarget = DirectAgentToolCall(
            id: "call_mcp_bare",
            name: "xcode-tools.BuildProject",
            argumentsObject: ["tabIdentifier": "windowtab1"],
            argumentsJSON: #"{"tabIdentifier":"windowtab1"}"#
        )

        #expect(ZenCODEACPBridge.toolTitle(for: withTarget) == "xcode-tools.XcodeRead App/main.swift")
        #expect(ZenCODEACPBridge.toolTitle(for: withoutTarget) == "xcode-tools.BuildProject")
    }

    /// ACP, Telegram, and the Zen app title a call the same way: the tool's
    /// exact identity, then the safest target.
    @Test
    func acpTitleIsTheTitleEveryOtherChannelUses() {
        let exec = presentedToolCall(
            id: "call_exec",
            name: "local.exec",
            argumentsObject: ["command": "swift test"],
            argumentsJSON: #"{"command":"swift test"}"#
        )
        let read = presentedToolCall(
            id: "call_read",
            name: "local.read",
            argumentsObject: ["path": "Sources/App.swift"],
            argumentsJSON: #"{"path":"Sources/App.swift"}"#
        )

        #expect(ToolCallPresentation.toolTitle(for: exec) == "local.exec swift test")
        #expect(ToolCallPresentation.toolTitle(for: read) == "local.read Sources/App.swift")
        #expect(ZenCODEACPBridge.toolTitle(for: exec) == ToolCallPresentation.toolTitle(for: exec))
        #expect(ZenCODEACPBridge.toolTitle(for: read) == ToolCallPresentation.toolTitle(for: read))
    }

    /// A delegated agent's call is titled after the agent's name, and only
    /// its `tool_call` carries the title.
    @Test
    func delegatedToolCallTitleNamesTheAgentBeforeTheTool() throws {
        let exec = presentedToolCall(
            id: "call_exec",
            name: "local.exec",
            argumentsObject: ["command": "swift build"],
            argumentsJSON: #"{"command":"swift build"}"#
        )

        #expect(ZenCODEACPBridge.toolTitle(for: exec, delegatedAgentName: "Worker")
            == "[agent Worker] local.exec swift build")
        #expect(ZenCODEACPBridge.toolTitle(for: exec, delegatedAgentName: nil) == "local.exec swift build")

        let create = try #require(
            ZenCODEACPBridge.toolCallCreateJSONUpdate(for: exec, delegatedAgentName: "Worker").objectValue
        )
        let completion = try #require(ZenCODEACPBridge.toolCallCompletionJSONUpdate(
            for: exec,
            result: DirectAgentToolResult(output: "ok", summary: "ok"),
            delegatedAgentName: "Worker"
        ).objectValue)
        #expect(create["title"] == .string("[agent Worker] local.exec swift build"))
        #expect(completion["title"] == nil)
        // Both name the agent in the first line after the tool.
        for update in [create, completion] {
            let first = update["content"]?.arrayValue?.first?.objectValue?["content"]?.objectValue?["text"]
            #expect(first == .string("Tool: local.exec\nAgent: Worker\nArguments:\n  command: swift build"))
        }
    }
}
