//
//  ACPToolCallChromeTests.swift
//  ZenCODE
//
//  The kind ACP presents a tool call with, for a client that draws its own
//  label for a specific kind: Xcode labels every `search` call `AgentSearch`
//  and shows a file mutation as the bare file names, while a call of the open
//  `other` kind shows the `title` it was given.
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

    /// A file mutation keeps its locations, the line that names the file it
    /// changed, and its diff: only the kind the client would draw over them
    /// changes.
    @Test
    func aFileMutationKeepsItsLocationsFileChangesAndDiff() throws {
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
        #expect(readable["kind"] as? String == "other")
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
        #expect(completion["kind"] as? String == "other")
        let completionLocations = try #require(completion["locations"] as? [[String: Any]])
        #expect(completionLocations.first?["path"] as? String == "/tmp/acp-workspace/Sources/App.swift")
        let content = try #require(completion["content"] as? [[String: Any]])
        let texts = content.compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
        #expect(texts.contains { $0.hasPrefix("Files changed by local.edit:") })
        #expect(content.contains { $0["type"] as? String == "diff" })
    }

    /// A delegated call names the agent and the tool on the row, in the kind
    /// the client reads the title of.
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
        #expect(object["kind"] == .string("other"))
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
