//
//  DS4ToolSyntaxTests.swift
//  ZenCODE
//
//  Fixtures ported from ds4_agent.c's internal tests (7599-7990) plus
//  round-trip, prompt and every-byte-split coverage.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

// MARK: - Harness

private typealias JSONObject = [String: JSONValue]

/// Decodes a byte stream like the engine bridge: an incomplete UTF-8 scalar is
/// held and yields an empty string.
private struct UTF8ChunkDecoder {
    private var pending: [UInt8] = []

    mutating func decode(_ bytes: some Sequence<UInt8>) -> String {
        pending.append(contentsOf: bytes)
        let length = DS4Bytes.completeUTF8PrefixLength(pending)
        let text = String(decoding: pending[..<length], as: UTF8.self)
        pending.removeFirst(length)
        return text
    }
}

private struct Summary: Equatable, CustomStringConvertible {
    let visible: String
    let thought: String
    let calls: [String]
    let error: String?

    var description: String {
        "visible=\(visible.debugDescription) thought=\(thought.debugDescription) calls=\(calls) error=\(error ?? "nil")"
    }
}

private struct ParseRun {
    let output: DS4ParsedOutput
    let deltas: [DS4ParsedOutputDelta]
    /// Accumulated visible text after each consumed chunk.
    let visibleSnapshots: [String]

    var summary: Summary {
        Summary(
            visible: output.visibleText,
            thought: output.reasoningText,
            calls: output.toolCalls.map { $0.name + " " + $0.argumentsJSON },
            error: output.parseError?.detail
        )
    }

    var visibleFromDeltas: String {
        deltas.compactMap { delta -> String? in
            if case let .visible(text) = delta {
                return text
            }
            return nil
        }.joined()
    }

    var thoughtFromDeltas: String {
        deltas.compactMap { delta -> String? in
            if case let .thought(text) = delta {
                return text
            }
            return nil
        }.joined()
    }
}

private func run(
    _ chunks: [String],
    syntax: DS4ToolSyntax,
    thinking: Bool = false,
    types: [String: [String: DS4ToolParameterKind]] = [:]
) -> ParseRun {
    var parser = DS4GeneratedOutputParser(syntax: syntax, startsInsideThinking: thinking, parameterTypes: types)
    var deltas: [DS4ParsedOutputDelta] = []
    var snapshots: [String] = []
    var visible = ""
    for chunk in chunks {
        let produced = parser.consume(chunk)
        for case let .visible(text) in produced {
            visible += text
        }
        deltas += produced
        snapshots.append(visible)
    }
    let output = parser.finish()
    return ParseRun(output: output, deltas: deltas + output.finalDeltas, visibleSnapshots: snapshots)
}

/// Splits `bytes` at the given byte offsets and decodes each piece like the
/// engine bridge (incomplete scalars yield empty chunks).
private func chunks(_ text: String, splittingAt offsets: [Int]) -> [String] {
    let bytes = Array(text.utf8)
    var decoder = UTF8ChunkDecoder()
    var result: [String] = []
    var start = 0
    for offset in offsets + [bytes.count] {
        result.append(decoder.decode(bytes[start..<offset]))
        start = offset
    }
    return result
}

private func bytewiseChunks(_ text: String) -> [String] {
    chunks(text, splittingAt: Array(0..<text.utf8.count))
}

private func arguments(_ call: DirectAgentToolCall) throws -> [String: JSONValue] {
    try JSONDecoder().decode(JSONObject.self, from: Data(call.argumentsJSON.utf8))
}

private func descriptor(_ name: String, _ schema: String, description: String? = nil) -> DirectToolDescriptor {
    DirectToolDescriptor(name: name, description: description ?? "The \(name) tool.", inputSchema: schema)
}
private let writeDescriptor = descriptor(
    "write",
    #"{"type": "object", "properties": {"path": {"type": "string"}, "content": {"type": "string"}, "overwrite": {"type": "boolean"}}, "required": ["path", "content"]}"#
)
private let searchDescriptor = descriptor(
    "search",
    #"{"type":"object","properties":{"query":{"type":"string"},"max_results":{"type":"integer"},"ratio":{"type":"number"},"paths":{"type":"array","items":{"type":"string"}},"options":{"type":"object"},"none":{},"maybe":{"type":["string","null"]}}}"#
)

// MARK: - Fixtures for every-byte splits

struct DS4ToolOutputFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let syntax: DS4ToolSyntax
    let thinking: Bool
    let text: String

    var testDescription: String { name }
}

// MARK: - Tests

@Suite
struct DS4ToolSyntaxTests {
    // MARK: Syntax

    @Test
    func syntaxMatchesEngineABIAndDS4AgentMarkers() {
        #expect(DS4ToolSyntax.allCases.map(\.rawValue) == [0, 1, 2, 3])
        #expect(DS4ToolSyntax(rawValue: 2) == .glm)
        #expect(DS4ToolSyntax.dsml.toolCallOpenMarker == "<｜DSML｜tool_calls>")
        #expect(DS4ToolSyntax.dsml41.toolCallOpenMarker == "<｜DSML｜ calls>")
        #expect(DS4ToolSyntax.glm.toolCallOpenMarker == "<tool_call>")
        #expect(DS4ToolSyntax.qwen.toolCallOpenMarker == "<tool_call>")
        #expect(DS4ToolSyntax.allCases.filter { !$0.assistantTurnUsesEOS } == [.glm])
        #expect(DS4ToolSyntax.allCases.filter(\.usesXMLToolCall) == [.glm, .qwen])
        #expect(DS4ToolSyntax.dsml.parameterCloseMarker == "</｜DSML｜parameter>")
        #expect(DS4ToolSyntax.dsml41.parameterCloseMarker == "</｜DSML｜ parameter>")
        #expect(DS4ToolSyntax.dsml41.dsmlOpenTag(.invoke) == "<｜DSML｜ invoke")
        #expect(DS4ToolSyntax.dsml41.dsmlCloseTag(.toolCalls) == "</｜DSML｜ calls>")
        #expect(DS4ToolSyntax.qwen.syntaxReminder.contains("<function=$TOOL_NAME>"))
        for syntax in DS4ToolSyntax.allCases {
            #expect(syntax.outputStartsInsideThinking(thinkModeEnabled: true))
            #expect(!syntax.outputStartsInsideThinking(thinkModeEnabled: false))
        }
    }

    @Test
    func incompleteBlocksAreReportedPerSyntax() {
        let cases: [(DS4ToolSyntax, String, String)] = [
            (.dsml, "<｜DSML｜tool_calls>\n<｜DSML｜invoke name=\"read\">", "incomplete DSML tool call"),
            (.dsml41, "<｜DSML｜ calls>\n<｜DSML｜ invoke name=\"read\">\n<｜DSML｜ parameter name=\"p\" string=\"true\">x", "incomplete DSML tool call"),
            (.glm, "<tool_call>read<arg_key>path</arg_key><arg_value>a", "incomplete GLM tool call"),
            (.qwen, "<tool_call>\n<function=read>\n", "incomplete Qwen tool call"),
            (.glm, "<tool_call>read<arg_key>path</arg_key><arg_value>a</arg_value></tool_call><tool_c", "incomplete GLM tool call"),
        ]
        for (syntax, text, detail) in cases {
            let result = run([text], syntax: syntax)
            #expect(result.output.toolCalls.isEmpty, "\(syntax)")
            #expect(result.output.parseError == DS4ToolParseError(detail: detail), "\(syntax)")
            #expect(result.output.visibleText.isEmpty, "\(syntax)")
        }
    }

    @Test(arguments: DS4ToolSyntax.allCases)
    func renderThenParseRoundTrips(_ syntax: DS4ToolSyntax) throws {
        let content = "line1\n</｜DSML｜parameter> &lt;/｜DSML｜parameter> </｜DSML｜ parameter> </arg_value> &lt;/arg_value> "
            + "</parameter> &lt;/parameter> &amp;lt;/parameter> </tool_call> </think> <think> & &amp; 🙂\n"
        let calls = [
            DS4ToolCallReplay(
                name: "write",
                argumentsJSON: #"{"path": "/tmp/a b.txt", "content": "#
                    + DS4JSONText.quoted(content) + #", "overwrite": true}"#
            ),
            DS4ToolCallReplay(
                name: "search",
                argumentsJSON: #"{"query":"123","max_results":5,"ratio":1.5,"paths":["a","</｜DSML｜parameter>"],"options":{"flags":[1,2],"mode":"regex"},"none":null}"#
            ),
            DS4ToolCallReplay(name: "list", argumentsJSON: "{}"),
        ]
        let types = DS4ToolParameterKind.map(from: [writeDescriptor, searchDescriptor])
        let rendered = DS4ToolCallRenderer.renderToolCalls(calls, syntax: syntax)
        let text = "plan</think>" + rendered
        for chunks in [[text], bytewiseChunks(text)] {
            let output = run(chunks, syntax: syntax, thinking: true, types: types).output
            #expect(output.parseError == nil)
            #expect(output.reasoningText == "plan")
            #expect(output.visibleText.isEmpty)
            #expect(output.toolCalls.map(\.name) == calls.map(\.name))
            for (call, original) in zip(output.toolCalls, calls) {
                let expected = try JSONDecoder().decode(JSONObject.self, from: Data(original.argumentsJSON.utf8))
                #expect(try arguments(call) == expected)
            }
            let expectedReplays = calls.map { call in
                DS4ToolCallReplay(
                    name: call.name,
                    argumentsJSON: DS4JSONText.object((DS4JSONText.orderedMembers(call.argumentsJSON) ?? []).map { ($0.key, $0.value) })
                )
            }
            #expect(output.toolCallReplays == expectedReplays)
            #expect(DS4ToolCallRenderer.renderToolCalls(output.toolCallReplays, syntax: syntax) == rendered)
        }
    }
}
