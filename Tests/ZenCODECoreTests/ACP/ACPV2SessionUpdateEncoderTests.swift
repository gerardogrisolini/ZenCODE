//
//  ACPV2SessionUpdateEncoderTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The ACP v2 shapes of the session updates the bridge produces in v1 shape,
//  and the two places that need the version before the writer translates them:
//  the plan's cancelled tasks and the diffs of a completed tool call.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ACPV2SessionUpdateEncoderTests {
    @Test
    func aToolCallBecomesAnUpsertWithoutTheLineZero() throws {
        let update = try Self.json(#"""
        {"sessionUpdate":"tool_call","toolCallId":"call_1","title":"local.read a","name":"local.read",
         "kind":"read","status":"pending","rawInput":{"path":"a"},
         "locations":[{"path":"/w/a","line":0},{"path":"/w/b","line":7},{"path":"/w/c"}]}
        """#)
        let expected = try Self.json(#"""
        {"sessionUpdate":"tool_call_update","toolCallId":"call_1","title":"local.read a","name":"local.read",
         "kind":"read","status":"pending","rawInput":{"path":"a"},
         "locations":[{"path":"/w/a"},{"path":"/w/b","line":7},{"path":"/w/c"}]}
        """#)

        #expect(ACPV2SessionUpdateEncoder.encode(update) == expected)
        #expect(ACPV2SessionUpdateEncoder.encode(expected) == expected)
    }

    @Test
    func aPlanBecomesThePlanUpdateOfTheTaskGraph() throws {
        let update = try Self.json(#"""
        {"sessionUpdate":"plan","entries":[{"content":"Build","priority":"high","status":"pending"}]}
        """#)
        let expected = try Self.json(#"""
        {"sessionUpdate":"plan_update","plan":{"type":"items","planId":"tasks",
         "entries":[{"content":"Build","priority":"high","status":"pending"}]}}
        """#)

        #expect(ACPV2SessionUpdateEncoder.encode(update) == expected)
        #expect(ACPV2SessionUpdateEncoder.encode(expected) == expected)
    }

    @Test
    func onlyAV2PlanHasCancelledEntries() throws {
        let graph = TaskGraphSnapshot(id: "graph", source: .manual, state: .active, tasks: [
            TaskRecord(id: "a", title: "Dropped", order: 1, status: .cancelled),
            TaskRecord(id: "b", title: "Broken", order: 2, status: .failed),
            TaskRecord(id: "c", title: "Stuck", order: 3, status: .blocked)
        ])
        let v1 = try Self.json(#"""
        {"sessionUpdate":"plan","entries":[
         {"content":"[cancelled] Dropped","priority":"medium","status":"pending"},
         {"content":"[failed] Broken","priority":"medium","status":"pending"},
         {"content":"[blocked] Stuck","priority":"medium","status":"pending"}]}
        """#)
        let v2 = try Self.json(#"""
        {"sessionUpdate":"plan","entries":[
         {"content":"Dropped","priority":"medium","status":"cancelled"},
         {"content":"[failed] Broken","priority":"medium","status":"pending"},
         {"content":"[blocked] Stuck","priority":"medium","status":"pending"}]}
        """#)

        #expect(ACPTaskPresentation.planUpdate(for: graph) == v1)
        #expect(ACPTaskPresentation.planUpdate(for: graph, protocolVersion: .v2) == v2)
    }

    @Test
    func commandsAndTheirInputsSayTheirType() throws {
        let commands = try Self.json(#"""
        [{"name":"goal","description":"Work","input":{"hint":"Goal"}},{"name":"tasks","description":"Tasks"}]
        """#)
        let expected = try Self.json(#"""
        [{"type":"command","name":"goal","description":"Work","input":{"type":"text","hint":"Goal"}},
         {"type":"command","name":"tasks","description":"Tasks"}]
        """#)

        #expect(ACPV2SessionUpdateEncoder.commands(commands) == expected)
        #expect(ACPV2SessionUpdateEncoder.commands(expected) == expected)
        #expect(ACPV2SessionUpdateEncoder.encode(.object([
            "sessionUpdate": .string("available_commands_update"),
            "availableCommands": commands
        ])) == .object([
            "sessionUpdate": .string("available_commands_update"),
            "availableCommands": expected
        ]))
    }

    @Test
    func configOptionsUseTheV2IDsAndOrderTheThinkingLevels() throws {
        let options = try Self.json(#"""
        [{"id":"model","name":"Model","category":"model","type":"select","currentValue":"b",
          "options":[{"value":"b","name":"B","description":"second"},{"value":"a","name":"A"}]},
         {"id":"thinking","name":"Thinking","category":"thought_level","type":"select","currentValue":"high",
          "options":[{"value":"max","name":"Max"},{"value":"high","name":"High"},
                     {"value":"off","name":"Off"},{"value":"low","name":"Low"}]},
         {"id":"grouped","name":"Grouped","currentValue":"x",
          "options":[{"group":"g","name":"G","options":[{"value":"x","name":"X"}]}]},
         {"id":"flag","name":"Flag","currentValue":true}]
        """#)
        let expected = try Self.json(#"""
        [{"configId":"model","name":"Model","category":"model","type":"select","currentValue":"b",
          "options":[{"value":"b","name":"B","description":"second"},{"value":"a","name":"A"}]},
         {"configId":"thinking","name":"Thinking","category":"thought_level","type":"select","currentValue":"high",
          "options":[{"value":"off","name":"Off"},{"value":"low","name":"Low"},
                     {"value":"high","name":"High"},{"value":"max","name":"Max"}]},
         {"configId":"grouped","name":"Grouped","type":"select","currentValue":"x",
          "options":[{"groupId":"g","name":"G","options":[{"value":"x","name":"X"}]}]},
         {"configId":"flag","name":"Flag","type":"boolean","currentValue":true}]
        """#)

        #expect(ACPV2SessionUpdateEncoder.configOptions(options) == expected)
        #expect(ACPV2SessionUpdateEncoder.configOptions(expected) == expected)
        #expect(ACPV2SessionUpdateEncoder.encode(.object([
            "sessionUpdate": .string("config_option_update"),
            "configOptions": options
        ])) == .object([
            "sessionUpdate": .string("config_option_update"),
            "configOptions": expected
        ]))
    }

    @Test
    func sessionModesAreNotWrittenAndTheOtherUpdatesStayAsTheyAre() throws {
        let mode = try Self.json(#"{"sessionUpdate":"current_mode_update","currentModeId":"code"}"#)
        #expect(ACPV2SessionUpdateEncoder.encode(mode) == nil)

        for text in [
            #"{"sessionUpdate":"agent_message_chunk","messageId":"m","content":{"type":"text","text":"a"}}"#,
            #"{"sessionUpdate":"usage_update","used":1,"size":2}"#,
            #"{"sessionUpdate":"session_info_update","title":"T"}"#,
            #"{"sessionUpdate":"state_update","state":"running"}"#
        ] {
            let update = try Self.json(text)
            #expect(ACPV2SessionUpdateEncoder.encode(update) == update)
        }
    }

    @Test
    func aV2CompletionNamesTheOperationOfEveryFile() throws {
        let content = try Self.completionContent(changes: [
            .init(path: "/w/added.txt", oldText: nil, newText: "a\n"),
            .init(path: "/w/modified.txt", oldText: "a\n", newText: "b\n"),
            .init(path: "/w/deleted.txt", oldText: "a\n", newText: nil)
        ], protocolVersion: .v2)
        let diffs = content.compactMap(\.objectValue).filter { $0["type"] == .string("diff") }
        let changes = diffs.compactMap { $0["changes"]?.arrayValue?.first?.objectValue }

        #expect(changes.map { $0["operation"]?.stringValue } == ["add", "modify", "delete"])
        #expect(changes.map { $0["path"]?.stringValue } == ["/w/added.txt", "/w/modified.txt", "/w/deleted.txt"])
        #expect(changes.map { $0["fileType"]?.stringValue } == ["text", "text", "text"])
        #expect(diffs.allSatisfy { Set($0.keys) == ["type", "changes", "patch"] })
        #expect(diffs[1]["patch"] == .object([
            "format": .string("git_patch"),
            "text": .string("""
            diff --git /w/modified.txt /w/modified.txt
            --- /w/modified.txt
            +++ /w/modified.txt
            @@ -1,1 +1,1 @@
            -a
            +b

            """)
        ]))
    }

    @Test
    func aV2CompletionKeepsAnExplanationAsText() throws {
        let changes: [OperationFileChange] = [
            .init(path: "/w/opaque.bin", oldText: nil, newText: nil, explanation: "Diff unavailable: binary.")
        ]

        let v2 = try Self.completionContent(changes: changes, protocolVersion: .v2)

        #expect(try Self.completionContent(changes: changes, protocolVersion: .v1) == v2)
        #expect(!v2.contains { $0.objectValue?["type"] == .string("diff") })
        #expect(v2.last?.objectValue?["content"]?.objectValue?["text"]
            == .string("/w/opaque.bin: Diff unavailable: binary."))
    }

    @Test
    func aV1CompletionKeepsItsDiffAndItsCompactPatchText() throws {
        let changes: [OperationFileChange] = [
            .init(path: "/w/added.txt", oldText: nil, newText: "a\n"),
            .init(path: "/w/large.txt", oldText: nil, newText: nil,
                  compactDiff: .init(patch: "@@ -1,1 +1,1 @@\n-a\n+b\n", additions: 1, deletions: 1))
        ]

        let content = try Self.completionContent(changes: changes, protocolVersion: .v1)

        #expect(Array(content.suffix(2)) == [
            .object([
                "type": .string("diff"), "path": .string("/w/added.txt"),
                "oldText": .null, "newText": .string("a\n")
            ]),
            .object([
                "type": .string("content"),
                "content": .object([
                    "type": .string("text"),
                    "text": .string("/w/large.txt:\n@@ -1,1 +1,1 @@\n-a\n+b\n")
                ])
            ])
        ])
    }

    @Test
    func thePresenterOfAV2ConnectionWritesV2ToolCalls() async throws {
        let lines = Mutex<[Data]>([])
        let writer = ACPWriter(sink: { data in lines.withLock { $0.append(data) } })
        await writer.use(.v2)
        let presenter = ACPPromptPresenter(
            sessionID: "s",
            workspaceURL: URL(fileURLWithPath: "/w"),
            writer: writer,
            updatePipeline: nil,
            ensureSubAgentObserver: {},
            presentDelegatedToolEvent: { _ in },
            presentSharedChatMessages: {},
            protocolVersion: .v2
        )

        await presenter.presentToolCallCompleted(
            DirectAgentToolCall(id: "call_1", name: "local.write", argumentsObject: ["path": "a"], argumentsJSON: "{}"),
            result: DirectAgentToolResult(
                output: "done", summary: "done",
                fileChanges: [.init(path: "a", oldText: nil, newText: "x\n")]
            )
        )

        let updates = try lines.withLock { $0 }.map {
            try JSONDecoder().decode(JSONValue.self, from: $0)
                .objectValue?["params"]?.objectValue?["update"]?.objectValue
        }
        #expect(updates.map { $0?["sessionUpdate"]?.stringValue } == ["tool_call_update", "tool_call_update"])
        let diff = updates.last??["content"]?.arrayValue?.last?.objectValue
        #expect(diff?["changes"] == .array([.object([
            "operation": .string("add"), "path": .string("/w/a"), "fileType": .string("text")
        ])]))
        #expect(diff?["oldText"] == nil)
    }

    private static func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    private static func completionContent(
        changes: [OperationFileChange],
        protocolVersion: ACPProtocolVersion
    ) throws -> [JSONValue] {
        let update = ZenCODEACPBridge.toolCallCompletionJSONUpdate(
            for: DirectAgentToolCall(
                id: "call_1", name: "local.write", argumentsObject: ["path": "a"], argumentsJSON: "{}"
            ),
            result: DirectAgentToolResult(output: "done", summary: "done", fileChanges: changes),
            workingDirectory: URL(fileURLWithPath: "/w"),
            protocolVersion: protocolVersion
        )
        return try #require(update.objectValue?["content"]?.arrayValue)
    }
}
