//
//  ACPToolCallPresentationTests.swift
//  ZenCODE
//
//  What a tool call shows the ACP client next to its result: the readable
//  header of its content (the tool, the delegated agent, every argument), the
//  lines that name the tool that changed each file, and the title of a
//  delegated agent's call.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
import ZenCODERuntime

@Suite
struct ACPToolCallPresentationTests {
    /// A call with `arguments`: the call keeps them in the canonical JSON it
    /// derives itself (the `argumentsJSON` it is given is not retained), and
    /// the presentation lists them from there.
    private static func call(
        name: String = "local.edit",
        _ arguments: [String: Any]
    ) -> DirectAgentToolCall {
        DirectAgentToolCall(id: "call-1", name: name, argumentsObject: arguments, argumentsJSON: "{}")
    }

    // MARK: argumentsText

    @Test
    func argumentsTextListsTheToolAndEveryArgumentInKeyOrder() {
        let toolCall = Self.call([
            "path": "Sources/App.swift", "old": "let value = 1", "new": "let value = 2",
        ])

        #expect(ACPToolCallPresentation.argumentsText(for: toolCall, agentName: nil) == """
        Tool: local.edit
        Arguments:
          new: let value = 2
          old: let value = 1
          path: Sources/App.swift
        """)
    }

    @Test
    func argumentsTextNamesTheDelegatedAgentRightAfterTheTool() {
        let toolCall = Self.call(["path": "Sources/App.swift"])

        #expect(ACPToolCallPresentation.argumentsText(for: toolCall, agentName: "Worker") == """
        Tool: local.edit
        Agent: Worker
        Arguments:
          path: Sources/App.swift
        """)
    }

    @Test
    func argumentsTextSaysNoneWhenTheCallHasNoArguments() {
        let toolCall = Self.call(name: "local.pwd", [:])

        #expect(ACPToolCallPresentation.argumentsText(for: toolCall, agentName: nil)
            == "Tool: local.pwd\nArguments: none")
        #expect(ACPToolCallPresentation.argumentsText(for: toolCall, agentName: "Worker")
            == "Tool: local.pwd\nAgent: Worker\nArguments: none")
    }

    /// The canonical JSON of the call decodes into exact values: an integer is
    /// written without decimals, a boolean and `null` as JSON writes them.
    @Test
    func argumentsTextWritesScalarsTheWayJSONDoes() {
        let toolCall = Self.call(name: "local.read", [
            "offset": 10, "limit": 1.5, "recursive": true, "filter": NSNull(), "path": "",
        ])

        #expect(ACPToolCallPresentation.argumentsText(for: toolCall, agentName: nil) == """
        Tool: local.read
        Arguments:
          filter: null
          limit: 1.5
          offset: 10
          path: ""
          recursive: true
        """)
    }

    @Test
    func argumentsTextCutsAMultiLineValueAfterItsFirstLine() {
        let content = "first line\nsecond line\nthird line\n"
        let toolCall = Self.call(name: "local.write", ["path": "New.swift", "content": content])

        let text = ACPToolCallPresentation.argumentsText(for: toolCall, agentName: nil)

        // `split` keeps the empty last line: three line feeds make four lines.
        #expect(text == """
        Tool: local.write
        Arguments:
          content: first line… (4 lines, \(content.count) characters)
          path: New.swift
        """)
        #expect(!text.contains("second line"))
    }

    @Test
    func argumentsTextCutsAValueLongerThanTheLimitAndSaysHowLongItIs() {
        let limit = ACPToolCallPresentation.maximumArgumentValueLength
        let long = String(repeating: "x", count: limit + 60)
        let toolCall = Self.call(name: "agent.create", ["prompt": long])

        let text = ACPToolCallPresentation.argumentsText(for: toolCall, agentName: nil)

        #expect(text.hasSuffix("  prompt: \(String(repeating: "x", count: limit))… (1 line, \(limit + 60) characters)"))
        #expect(!text.contains(long))
    }

    @Test
    func argumentsTextKeepsAValueOfExactlyTheLimit() {
        let limit = ACPToolCallPresentation.maximumArgumentValueLength
        let exact = String(repeating: "y", count: limit)
        let toolCall = Self.call(name: "agent.create", ["prompt": exact])

        #expect(ACPToolCallPresentation.argumentsText(for: toolCall, agentName: nil)
            .hasSuffix("  prompt: \(exact)"))
    }

    // MARK: valueText

    @Test
    func valueTextWritesAStringAsItIsAndAnEmptyOneQuoted() {
        #expect(ACPToolCallPresentation.valueText(.string("Sources/App.swift")) == "Sources/App.swift")
        #expect(ACPToolCallPresentation.valueText(.string("")) == "\"\"")
        #expect(ACPToolCallPresentation.valueText(.string("  padded  ")) == "  padded  ")
    }

    @Test
    func valueTextWritesNumbersBooleansAndNullWithoutDecoration() {
        #expect(ACPToolCallPresentation.valueText(.number(42)) == "42")
        #expect(ACPToolCallPresentation.valueText(.number(-3)) == "-3")
        #expect(ACPToolCallPresentation.valueText(.number(0.25)) == "0.25")
        #expect(ACPToolCallPresentation.valueText(.bool(true)) == "true")
        #expect(ACPToolCallPresentation.valueText(.bool(false)) == "false")
        #expect(ACPToolCallPresentation.valueText(.null) == "null")
    }

    @Test
    func valueTextWritesArraysAndObjectsAsCompactJSONWithSortedKeys() {
        let object = JSONValue.object([
            "b": .array([.number(1), .string("two"), .null]),
            "a": .object(["z": .bool(true), "y": .number(2)]),
        ])

        #expect(ACPToolCallPresentation.valueText(object) == #"{"a":{"y":2,"z":true},"b":[1,"two",null]}"#)
        #expect(ACPToolCallPresentation.valueText(.array([])) == "[]")
        #expect(ACPToolCallPresentation.valueText(.object([:])) == "{}")
    }

    @Test
    func valueTextCutsAMultiLineStringAndSaysHowManyLinesItHas() {
        let value = JSONValue.string("a\nb\nc")

        #expect(ACPToolCallPresentation.valueText(value) == "a… (3 lines, 5 characters)")
    }

    @Test
    func valueTextCutsALongArrayOnItsOneLine() {
        let items = (0..<200).map { JSONValue.number(Double($0)) }
        let value = JSONValue.array(items)
        let compact = value.compactString(sortedKeys: true)
        #expect(compact.count > ACPToolCallPresentation.maximumArgumentValueLength)

        let text = ACPToolCallPresentation.valueText(value)

        #expect(text == "\(compact.prefix(ACPToolCallPresentation.maximumArgumentValueLength))… (1 line, \(compact.count) characters)")
    }

    // MARK: fileChangesText

    private static func artifact(
        _ path: String,
        status: FileChangeArtifact.Status,
        additions: Int = 0,
        deletions: Int = 0,
        hasLineCounts: Bool = true,
        isBinary: Bool = false
    ) -> FileChangeArtifact {
        FileChangeArtifact(
            absolutePath: "/workspace/\(path)",
            displayPath: path,
            status: status,
            additions: additions,
            deletions: deletions,
            hasLineCounts: hasLineCounts,
            isBinary: isBinary
        )
    }

    @Test
    func fileChangesTextIsNilWhenTheToolChangedNothing() {
        #expect(ACPToolCallPresentation.fileChangesText([], toolName: "local.write", agentName: nil) == nil)
        #expect(ACPToolCallPresentation.fileChangesText([], toolName: "local.write", agentName: "Worker") == nil)
    }

    @Test
    func fileChangesTextNamesTheToolAndEveryChangedFile() {
        let artifacts = [
            Self.artifact("Sources/New.swift", status: .added, additions: 12),
            Self.artifact("Sources/App.swift", status: .modified, additions: 3, deletions: 1),
            Self.artifact("Sources/Old.swift", status: .deleted, deletions: 7),
            Self.artifact("Sources/Odd.swift", status: .unknown, hasLineCounts: false),
        ]

        #expect(ACPToolCallPresentation.fileChangesText(artifacts, toolName: "local.exec", agentName: nil) == """
        Files changed by local.exec:
        - added Sources/New.swift (+12 -0)
        - modified Sources/App.swift (+3 -1)
        - deleted Sources/Old.swift (+0 -7)
        - changed Sources/Odd.swift
        """)
    }

    @Test
    func fileChangesTextNamesTheDelegatedAgentThatRanTheTool() {
        let artifacts = [Self.artifact("Sources/New.swift", status: .added, additions: 12)]

        #expect(ACPToolCallPresentation.fileChangesText(artifacts, toolName: "local.write", agentName: "Worker") == """
        Files changed by local.write (agent Worker):
        - added Sources/New.swift (+12 -0)
        """)
    }

    @Test
    func fileChangesTextMarksABinaryFileInsteadOfCountingItsLines() {
        let artifacts = [
            Self.artifact("Assets/icon.png", status: .modified, additions: 4, deletions: 2, isBinary: true),
        ]

        #expect(ACPToolCallPresentation.fileChangesText(artifacts, toolName: "local.exec", agentName: nil) == """
        Files changed by local.exec:
        - modified Assets/icon.png (binary)
        """)
    }

    // MARK: delegatedTitle

    @Test
    func delegatedTitleWritesTheAgentBeforeTheCallsOwnTitle() {
        #expect(ACPToolCallPresentation.delegatedTitle(agentName: "Worker", title: "local.exec swift build")
            == "[agent Worker] local.exec swift build")
        #expect(ACPToolCallPresentation.delegatedTitle(agentName: "agent-1", title: "local.pwd")
            == "[agent agent-1] local.pwd")
    }
}
