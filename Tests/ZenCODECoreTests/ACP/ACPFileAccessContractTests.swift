//
//  ACPFileAccessContractTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The ACP `kind` and `locations` of a call come from the file access its tool
//  declares in the host contract, whatever the tool is called: live, delegated,
//  and replayed by `session/load`. A call without a contract takes the file
//  access the catalog declares for its tool.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ACPFileAccessContractTests {
    private static let workspace = URL(fileURLWithPath: "/tmp/acp-workspace")

    /// Edits only when both flags are true; its paths are pathspecs of the
    /// repository that `workingDirectory` names.
    private static let restore = descriptor("sample.restore", fileAccess: ToolFileAccess(
        editsFilesWhen: ["worktree", "discardChanges"],
        locations: [ToolPathArgument(keys: ["paths", "path"], style: .pathspec, baseKey: "workingDirectory")]
    ))
    /// Always edits, and names one file per role.
    private static let move = descriptor("sample.move", fileAccess: ToolFileAccess(
        editsFilesWhen: [],
        locations: [
            ToolPathArgument(keys: ["sourcePath", "source_path", "from"]),
            ToolPathArgument(keys: ["destinationPath", "destination_path", "to"])
        ]
    ))
    /// Always edits, and names its files with the arguments the host knows.
    private static let write = descriptor("sample.write", fileAccess: ToolFileAccess(editsFilesWhen: []))
    private static let lookup = descriptor("sample.lookup", fileAccess: nil)
    /// Names files without editing them.
    private static let show = descriptor("sample.show", fileAccess: ToolFileAccess(
        locations: [ToolPathArgument(keys: ["target"])]
    ))

    private static func descriptor(_ name: String, fileAccess: ToolFileAccess?) -> DirectToolDescriptor {
        DirectToolDescriptor(
            name: name,
            description: "D",
            inputSchema: #"{"type":"object"}"#,
            hostContract: fileAccess.map { ToolHostContract(fileAccess: $0) }
        )
    }

    /// The call as a live round receives it: the provider's name and arguments,
    /// completed by the wire catalog with its descriptor's metadata.
    private static func liveCall(
        _ descriptor: DirectToolDescriptor,
        _ arguments: [String: Any]
    ) -> DirectAgentToolCall {
        RemoteToolWireCatalog(descriptors: [descriptor]).localToolCall(
            from: DirectAgentToolCall(
                id: "call_1", name: descriptor.name, argumentsObject: arguments, argumentsJSON: "{}"
            )
        )
    }

    /// The `kind` and the location paths of the `tool_call` of `call`, which its
    /// completion must repeat.
    private static func wire(_ call: DirectAgentToolCall) -> (kind: String?, paths: [String]) {
        let create = ZenCODEACPBridge.toolCallCreateUpdate(for: call, workingDirectory: workspace)
        let completion = ZenCODEACPBridge.toolCallCompletionUpdate(
            for: call,
            result: DirectAgentToolResult(output: "done", summary: "done"),
            workingDirectory: workspace
        )
        let paths = (create["locations"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
        #expect(completion["kind"] as? String == create["kind"] as? String)
        #expect((completion["locations"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String } == paths)
        return (create["kind"] as? String, paths)
    }

    @Test
    func aConditionalEditNeedsEveryListedFlag() {
        let cases: [([String: Any], String)] = [
            (["worktree": true, "discardChanges": true], "edit"),
            (["worktree": true], "other"),
            (["discardChanges": true], "other"),
            (["worktree": true, "discardChanges": false], "other"),
            (["staged": true], "other")
        ]
        for (flags, kind) in cases {
            let update = Self.wire(Self.liveCall(
                Self.restore, flags.merging(["path": "Sources/App.swift"]) { first, _ in first }
            ))
            #expect(update.kind == kind)
            #expect(update.paths == ["/tmp/acp-workspace/Sources/App.swift"])
        }
    }

    @Test
    func pathspecsStayLiteralAndCollectiveOnesNameNoFile() {
        let pathspecs: [Any] = [
            ".", "./", " . ", "", "  ", "*.swift", "file?.txt", "[ab].c", ":(top)", ":/",
            "a.swift", "a.swift", "~/notes.txt", "/tmp/other/b.swift"
        ]
        let update = Self.wire(Self.liveCall(
            Self.restore, ["paths": pathspecs, "worktree": true, "discardChanges": true]
        ))

        #expect(update.kind == "edit")
        #expect(update.paths == [
            "/tmp/acp-workspace/a.swift",
            "/tmp/acp-workspace/~/notes.txt",
            "/tmp/other/b.swift"
        ])

        let collective = Self.wire(Self.liveCall(
            Self.restore, ["paths": ["."], "worktree": true, "discardChanges": true]
        ))
        #expect(collective.kind == "other")
        #expect(collective.paths.isEmpty)

        let spaced = Self.wire(Self.liveCall(Self.restore, ["path": "name "]))
        #expect(spaced.paths == ["/tmp/acp-workspace/name "])
    }

    @Test
    func theFirstPresentKeyWinsAndTheBaseDirectoryIsNoLocation() {
        let cases: [([String: Any], [String])] = [
            (["paths": ["a"], "path": "b"], ["/tmp/acp-workspace/a"]),
            (["paths": NSNull(), "path": "b"], ["/tmp/acp-workspace/b"]),
            (["paths": [], "path": "b"], []),
            (["workingDirectory": "Repo"], []),
            (["path": "a", "workingDirectory": "Repo"], ["/tmp/acp-workspace/Repo/a"]),
            (["path": "a", "workingDirectory": "/tmp/repo"], ["/tmp/repo/a"]),
            (["path": "a", "workingDirectory": "  "], ["/tmp/acp-workspace/a"])
        ]
        for (arguments, paths) in cases {
            #expect(Self.wire(Self.liveCall(Self.restore, arguments)).paths == paths)
        }
    }

    @Test
    func eachRoleNamesOneFileInAnyOfItsSpellings() {
        let cases: [([String: Any], [String])] = [
            (["sourcePath": "Old.swift", "destinationPath": "New.swift"], ["Old.swift", "New.swift"]),
            (["from": "Old.swift", "to": "New.swift"], ["Old.swift", "New.swift"]),
            (["source_path": " Old.swift ", "destination_path": "New.swift"], ["Old.swift", "New.swift"]),
            (["sourcePath": "Old.swift", "from": "Ignored.swift", "to": "New.swift"], ["Old.swift", "New.swift"]),
            (["sourcePath": NSNull(), "from": "Old.swift"], ["Old.swift"]),
            (["from": "Same.swift", "to": "Same.swift"], ["Same.swift"]),
            // A declared tool names files through its roles only.
            (["path": "Unrelated.swift", "workingDirectory": "Sources"], [])
        ]
        for (arguments, names) in cases {
            let update = Self.wire(Self.liveCall(Self.move, arguments))
            #expect(update.paths == names.map { "/tmp/acp-workspace/\($0)" })
            #expect(update.kind == (names.isEmpty ? "other" : "edit"))
        }
    }

    @Test
    func theDeclarationAloneMakesACallAnEdit() {
        let arguments = ["filePath": "Sources/App.swift"]
        let written = Self.wire(Self.liveCall(Self.write, arguments))
        #expect(written.kind == "edit")
        #expect(written.paths == ["/tmp/acp-workspace/Sources/App.swift"])

        #expect(Self.wire(Self.liveCall(Self.lookup, arguments)).kind == "other")

        let shown = Self.wire(Self.liveCall(Self.show, ["target": "Sources/App.swift"]))
        #expect(shown.kind == "other")
        #expect(shown.paths == written.paths)

        // An edit with no file to name builds no artifact.
        #expect(Self.wire(Self.liveCall(Self.write, ["content": "text"])).kind == "other")
    }

    @Test
    func aDelegatedCallKeepsTheDeclaration() throws {
        let update = try #require(ZenCODEACPBridge.delegatedToolCallCreateUpdate(
            Self.liveCall(Self.move, ["from": "Old.swift", "to": "New.swift"]),
            id: "acp:tool:agent:call_1",
            agentName: "Worker",
            workingDirectory: Self.workspace
        ).objectValue)

        #expect(update["kind"] == .string("edit"))
        #expect(update["locations"]?.arrayValue?.count == 2)
    }

    /// A call without a contract takes the file access the catalog declares
    /// for its tool: a `session/load` of a cold process, and a feature
    /// installed before the contracts, keep the rows of before.
    @Test
    func aCallWithoutAContractTakesTheFileAccessOfTheCatalog() throws {
        #expect(SwiftBundledFeatureCatalog.toolFileAccess.keys.sorted() == [
            "git.restore", "xcode.XcodeMV", "xcode.XcodeRM", "xcode.XcodeUpdate", "xcode.XcodeWrite"
        ])
        let discard: [String: Any] = ["paths": ["a.swift"], "worktree": true, "discardChanges": true]
        let calls: [(name: String, arguments: [String: Any], kind: String, paths: [String])] = [
            ("git.restore", discard, "edit", ["a.swift"]),
            ("git.restore", ["path": "a.swift", "workingDirectory": "Repo", "staged": true], "other", ["Repo/a.swift"]),
            ("git.restore", ["path": ".", "worktree": true, "discardChanges": true], "other", []),
            ("xcode.XcodeWrite", ["filePath": "App/A.swift", "content": "x"], "edit", ["App/A.swift"]),
            ("xcode.XcodeUpdate", ["filePath": "App/A.swift"], "edit", ["App/A.swift"]),
            ("xcode.XcodeRM", ["path": "App/A.swift"], "edit", ["App/A.swift"]),
            ("xcode.XcodeMV", ["from": "Old.swift", "to": "New.swift"], "edit", ["Old.swift", "New.swift"])
        ]
        for call in calls {
            let paths = call.paths.map { "/tmp/acp-workspace/\($0)" }

            let outdated = Self.wire(Self.liveCall(Self.descriptor(call.name, fileAccess: nil), call.arguments))
            #expect(outdated.kind == call.kind, "\(call.name)")
            #expect(outdated.paths == paths, "\(call.name)")

            let argumentsJSON = String(
                decoding: try JSONSerialization.data(withJSONObject: call.arguments),
                as: UTF8.self
            )
            let replayed = Self.replayedToolUpdates(name: call.name, argumentsJSON: argumentsJSON, descriptors: [:])
            #expect(replayed.map { $0["kind"] } == [.string(call.kind), .string(call.kind)], "\(call.name)")
            for update in replayed {
                #expect(
                    update["locations"]?.arrayValue?.compactMap { $0.objectValue?["path"]?.stringValue } == paths,
                    "\(call.name)"
                )
            }
        }
    }

    /// A contract is authoritative: one without file access declares none,
    /// whatever the catalog says for a tool of that name.
    @Test
    func aContractReplacesTheDeclarationOfTheCatalog() {
        let declared = DirectToolDescriptor(
            name: "xcode.XcodeWrite",
            description: "D",
            inputSchema: #"{"type":"object"}"#,
            hostContract: ToolHostContract()
        )

        #expect(Self.wire(Self.liveCall(declared, ["filePath": "App/A.swift"])).kind == "other")
    }

    /// The history keeps no contract: a replayed call takes the one of the
    /// descriptor the process knows, and stays `other` without one.
    @Test
    func aReplayedCallTakesTheDeclarationOfItsKnownDescriptor() {
        let move = #"{"from":"Old.swift","to":"New.swift"}"#
        let known = Self.replayedToolUpdates(
            name: Self.move.name, argumentsJSON: move, descriptors: [Self.move.name: Self.move]
        )
        #expect(known.map { $0["kind"] } == [.string("edit"), .string("edit")])
        #expect(known.map { $0["locations"]?.arrayValue?.count } == [2, 2])

        let unknown = Self.replayedToolUpdates(name: Self.move.name, argumentsJSON: move, descriptors: [:])
        #expect(unknown.map { $0["kind"] } == [.string("other"), .string("other")])
    }

    /// The `tool_call` and its completion a `session/load` writes for one call
    /// of `name` kept in the history.
    private static func replayedToolUpdates(
        name: String,
        argumentsJSON: String,
        descriptors: [String: DirectToolDescriptor]
    ) -> [[String: JSONValue]] {
        let history = [
            AgentRuntimeMessage(role: .user, content: "Do it"),
            AgentRuntimeMessage(role: .assistant, content: "", toolCalls: [
                AgentRuntimeToolCall(id: "call_1", name: name, argumentsJSON: argumentsJSON)
            ]),
            AgentRuntimeMessage(role: .tool, content: "done", toolCallID: "call_1", toolName: name)
        ]
        return ACPHistoryReplay.entries(
            history: history, sessionID: "s", displayTexts: [:], descriptorsByName: descriptors
        )
        .compactMap { entry in
            ACPHistoryReplay.update(for: entry, workingDirectory: workspace).objectValue
        }
        .filter { $0["toolCallId"] != nil }
    }
}
