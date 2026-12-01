//
//  ACPReplayPresentationTests.swift
//  ZenCODE
//
//  The `session/load` replay of tool calls rebuilt from an
//  `AgentRuntimeMessage` history: the history stores a call without the
//  descriptor metadata a live one carries, so the replay presents it with the
//  descriptors the process already knows.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("ACP history replay presentation")
struct ACPReplayPresentationTests {
    private static let workspace = URL(fileURLWithPath: "/tmp/acp-replay-workspace")

    /// A `session/load` of a client history replays both the start and the
    /// completion of every call with the kind and title the live turn gave it,
    /// from the descriptors the process already knows: `search.grep` and
    /// `local.exec` are the open `other` kind, whose row shows the title, and
    /// the built-in descriptors are there even though the scripted backend
    /// knows none.
    @Test
    func sessionLoadReplaysTheDescriptorsTheProcessAlreadyKnows() async throws {
        try await ACPPresentationFixture.withHarness { harness in
            let history: [[String: Any]] = [
                ["role": "user", "content": "Find the needle and run the tests"],
                [
                    "role": "assistant",
                    "content": "",
                    "tool_calls": [
                        [
                            "id": "call_grep",
                            "function": [
                                "name": "search.grep",
                                "arguments": ["pattern": "needle", "path": "Sources"],
                            ],
                        ],
                        [
                            "id": "call_exec",
                            "function": [
                                "name": "local.exec",
                                "arguments": ["command": "swift test"],
                            ],
                        ],
                    ],
                ],
                [
                    "role": "tool",
                    "content": "Sources/App.swift:1: let needle = 1",
                    "tool_call_id": "call_grep",
                    "name": "search.grep",
                ],
                [
                    "role": "tool",
                    "content": "Build complete!",
                    "tool_call_id": "call_exec",
                    "name": "local.exec",
                ],
            ]
            try await harness.bridge.loadSession(
                id: .number(2),
                params: [
                    "sessionId": "replay-known-descriptors",
                    "cwd": harness.cwd,
                    "history": history,
                ]
            )

            let updates = harness.output.updates().compactMap(\.objectValue)
            let searchStart = try #require(updates.first {
                $0["sessionUpdate"] == .string("tool_call")
                    && $0["toolCallId"] == .string("call_grep")
            })
            #expect(searchStart["kind"] == .string("other"))
            let searchTitle = try #require(searchStart["title"]?.acpStringValue)
            #expect(searchTitle.hasPrefix("search.grep"))

            let searchCompletion = try #require(updates.first {
                $0["sessionUpdate"] == .string("tool_call_update")
                    && $0["toolCallId"] == .string("call_grep")
            })
            #expect(searchCompletion["kind"] == .string("other"))
            #expect(searchCompletion["status"] == .string("completed"))

            let execStart = try #require(updates.first {
                $0["sessionUpdate"] == .string("tool_call")
                    && $0["toolCallId"] == .string("call_exec")
            })
            #expect(execStart["kind"] == .string("other"))
            let execTitle = try #require(execStart["title"]?.acpStringValue)
            #expect(execTitle.hasPrefix("local.exec"))

            let execCompletion = try #require(updates.first {
                $0["sessionUpdate"] == .string("tool_call_update")
                    && $0["toolCallId"] == .string("call_exec")
            })
            #expect(execCompletion["kind"] == .string("other"))
            #expect(execCompletion["status"] == .string("completed"))
        }
    }

    /// A call rebuilt from a transcript takes the presentation of a known
    /// feature descriptor as well, on its start and on its completion: the
    /// replay is not limited to the built-ins, and a file tool is an `edit`
    /// because it names the file it writes.
    @Test
    func aKnownFeatureDescriptorPresentsTheRebuiltStartAndCompletion() throws {
        let descriptor = DirectToolDescriptor(
            name: "xcode.XcodeWrite",
            description: "Writes a file through Xcode.",
            inputSchema: #"{"type":"object"}"#,
            title: "Xcode file",
            presentation: .fileWrite(
                title: "Xcode file",
                action: "Write",
                targetKeyPaths: ["filePath", "file_path", "path"],
                contentKeyPaths: ["content", "text"]
            )
        )
        let history = [
            AgentRuntimeMessage(
                role: .assistant,
                content: "",
                toolCalls: [
                    AgentRuntimeToolCall(
                        id: "call_write",
                        name: "xcode.XcodeWrite",
                        argumentsJSON: #"{"filePath":"Sources/New.swift","content":"let value = 1\n"}"#
                    )
                ]
            ),
            AgentRuntimeMessage(
                role: .tool,
                content: "Wrote Sources/New.swift",
                toolCallID: "call_write",
                toolName: "xcode.XcodeWrite"
            ),
        ]
        let entries = ACPHistoryReplay.entries(
            history: history,
            sessionID: "replay-feature-descriptor",
            displayTexts: [:],
            descriptorsByName: [descriptor.name: descriptor]
        )

        guard case let .toolCall(start, startID) = try #require(entries.first) else {
            Issue.record("The replay did not start the call")
            return
        }
        #expect(startID == "call_write")
        let startUpdate = ZenCODEACPBridge.toolCallCreateUpdate(
            for: start,
            workingDirectory: Self.workspace
        )
        #expect(startUpdate["kind"] as? String == "edit")
        #expect(startUpdate["title"] as? String == "xcode.XcodeWrite Sources/New.swift")

        guard case let .toolCallCompletion(completion, result, completionID) = try #require(entries.last) else {
            Issue.record("The replay did not complete the call")
            return
        }
        #expect(completionID == "call_write")
        let completionUpdate = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: completion,
            result: result,
            workingDirectory: Self.workspace
        )
        #expect(completionUpdate["kind"] as? String == "edit")
        #expect(completionUpdate["status"] as? String == "completed")
    }
}
