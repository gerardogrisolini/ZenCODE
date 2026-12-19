//
//  DS4Mistral5Tests.swift
//  ZenCODE
//
//  Mistral 5 in the in-process DS4 runtime: the `[TOOL_CALLS]name[ARGS]{json}`
//  syntax parsed once at the end of the turn (agent_mistral_finish), the
//  `[THINK]` reasoning tags, the live preview, the replay renderer
//  (append_mistral_calls), the system part of the transcript
//  (agent_worker_build_system_tokens with `[AVAILABLE_TOOLS]`) and the
//  sampling defaults. The existing families keep their behaviour.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

@Suite
struct DS4Mistral5Tests {

    // MARK: - Helpers

    /// Feeds `chunks` (one `consume` each) and finishes the parse.
    static func parse(
        _ chunks: [String],
        startsInsideThinking: Bool = false,
        endOfTurn: Bool = true,
        parameterTypes: [String: [String: DS4ToolParameterKind]] = [:]
    ) -> DS4ParsedOutput {
        var parser = DS4GeneratedOutputParser(
            syntax: .mistral5,
            startsInsideThinking: startsInsideThinking,
            parameterTypes: parameterTypes
        )
        for chunk in chunks {
            _ = parser.consume(chunk)
        }
        return parser.finish(endOfTurn: endOfTurn)
    }

    /// The arguments of a replay, by name.
    static func arguments(_ replay: DS4ToolCallReplay) -> [String: JSONValue] {
        let members = DS4JSONText.orderedMembers(replay.argumentsJSON) ?? []
        return Dictionary(uniqueKeysWithValues: members.map { ($0.key, $0.value) })
    }

    /// The upstream test stream (ds4_agent.c test_agent_mistral_tool_calls).
    static let upstreamChunks = [
        "[TH", "INK]plan[/TH", "INK][TOOL_", "CALLS]bash[AR",
        #"GS]{"command":"echo \"[TOOL_CALLS]\"\n","refresh_sec": 2}"#,
        #"[TOOL_CALLS]read[ARGS]{"path":"README.md"}"#,
    ]

    // MARK: - Syntax

    @Test
    func syntaxPropertiesAndExistingFamilies() {
        #expect(DS4ToolSyntax(rawValue: 4) == .mistral5)
        #expect(DS4ToolSyntax.dsml.usesDSML)
        #expect(DS4ToolSyntax.dsml41.usesDSML)
        #expect(!DS4ToolSyntax.glm.usesDSML)
        #expect(!DS4ToolSyntax.qwen.usesDSML)
        #expect(!DS4ToolSyntax.mistral5.usesDSML)
        #expect(!DS4ToolSyntax.mistral5.usesXMLToolCall)
        #expect(DS4ToolSyntax.mistral5.assistantTurnUsesEOS)
        #expect(!DS4ToolSyntax.glm.assistantTurnUsesEOS)
        #expect(DS4ToolSyntax.mistral5.toolCallOpenMarker == "[TOOL_CALLS]")
        #expect(DS4ToolSyntax.mistral5.displayName == "Mistral")
        #expect(DS4ToolSyntax.mistral5.thinkOpenTag == "[THINK]")
        #expect(DS4ToolSyntax.mistral5.thinkCloseTag == "[/THINK]")
        for syntax in [DS4ToolSyntax.dsml, .dsml41, .glm, .qwen] {
            #expect(syntax.thinkOpenTag == "<think>")
            #expect(syntax.thinkCloseTag == "</think>")
        }
        #expect(DS4ToolSyntax.mistral5.outputStartsInsideThinking(thinkModeEnabled: true))
        #expect(!DS4ToolSyntax.mistral5.outputStartsInsideThinking(thinkModeEnabled: false))
        #expect(
            DS4AssistantTurn.malformedToolCallObservation(detail: "bad", syntax: .mistral5)
                == "Tool error: invalid Mistral tool call: bad\n[TOOL_CALLS]name[ARGS]{\"argument\": \"value\"}\n"
        )
        #expect(
            DS4GeneratedOutputParser.thinkingToolCallDetail(for: .dsml)
                == "tool calling is not allowed inside <think></think>"
        )
    }

    // MARK: - Parsing

    @Test
    func parsesOneCall() {
        let output = Self.parse(["Sure.", #"[TOOL_CALLS]read[ARGS]{"path": "README.md"}"#])
        #expect(output.parseError == nil)
        #expect(output.visibleText == "Sure.")
        #expect(output.toolCalls.map(\.name) == ["read"])
        #expect(output.toolCallReplays.map(Self.arguments) == [["path": .string("README.md")]])
    }

    @Test
    func parsesTwoCallsAfterReasoning() throws {
        let output = Self.parse(Self.upstreamChunks)
        #expect(output.parseError == nil)
        #expect(output.reasoningText == "plan")
        #expect(output.visibleText.isEmpty)
        #expect(output.toolCalls.map(\.name) == ["bash", "read"])
        try #require(output.toolCallReplays.count == 2)
        let first = output.toolCallReplays[0]
        #expect(DS4JSONText.orderedMembers(first.argumentsJSON)?.map(\.key) == ["command", "refresh_sec"])
        #expect(Self.arguments(first) == [
            "command": .string("echo \"[TOOL_CALLS]\"\n"),
            "refresh_sec": .number(2),
        ])
        #expect(Self.arguments(output.toolCallReplays[1]) == ["path": .string("README.md")])
    }

    @Test
    func parsesCallsFedByteByByte() {
        var parser = DS4GeneratedOutputParser(syntax: .mistral5, startsInsideThinking: false)
        for character in Self.upstreamChunks.joined() {
            _ = parser.consume(String(character))
            #expect(!parser.shouldStopGeneration)
        }
        let output = parser.finish(endOfTurn: true)
        #expect(output.parseError == nil)
        #expect(output.toolCalls.map(\.name) == ["bash", "read"])
    }

    @Test
    func decodesStringEscapes() {
        let output = Self.parse([#"[TOOL_CALLS]write[ARGS]{"a":"\ud83d\ude00 caff\u00e8","b":"\ud83dx","c":"t\tab\/"}"#])
        #expect(output.parseError == nil)
        #expect(output.toolCallReplays.map(Self.arguments) == [[
            "a": .string("😀 caffè"),
            "b": .string("\u{FFFD}x"),
            "c": .string("t\tab/"),
        ]])
    }

    @Test(arguments: [
        // ds4_agent.c test_agent_mistral_tool_calls
        #"[TOOL_CALLS]bash[ARGS]{}[TOOL_CALLS]edit[ARGS]{"#,
        #"[TOOL_CALLS]bash[ARGS]{"command":"ok","command":"bad"}"#,
        #"[TOOL_CALLS]bash[ARGS]{"command":"one\u0000two"}"#,
        // Malformed JSON, missing [ARGS], not an object, empty key, bad
        // escape, no name.
        #"[TOOL_CALLS]bash[ARGS]{"command":}"#,
        #"[TOOL_CALLS]bash {"command":"ls"}"#,
        #"[TOOL_CALLS]bash[ARGS]["ls"]"#,
        #"[TOOL_CALLS]bash[ARGS]{"":"ls"}"#,
        #"[TOOL_CALLS]bash[ARGS]{"command":"\q"}"#,
        #"[TOOL_CALLS][ARGS]{"command":"ls"}"#,
    ])
    func rejectsMalformedBlocks(_ text: String) {
        let output = Self.parse([text])
        #expect(output.parseError?.detail == "expected [TOOL_CALLS]name[ARGS] followed by one JSON object")
        #expect(output.toolCalls.isEmpty)
        #expect(output.toolCallReplays.isEmpty)
    }

    @Test
    func aValidCallDoesNotRunWithABrokenOne() {
        let output = Self.parse([#"[TOOL_CALLS]read[ARGS]{"path":"a"}[TOOL_CALLS]bash[ARGS]{"command":1,}"#])
        #expect(output.parseError?.detail == DS4MistralToolCalls.malformedDetail)
        #expect(output.toolCalls.isEmpty)
    }

    @Test
    func requiresTheEndOfTurn() {
        let complete = Self.parse([#"[TOOL_CALLS]read[ARGS]{"path":"a"}"#], endOfTurn: false)
        #expect(complete.parseError?.detail == "missing end of turn after tool call")
        #expect(complete.toolCalls.isEmpty)

        // A malformed block keeps its own error.
        let broken = Self.parse([#"[TOOL_CALLS]read[ARGS]{"path":"#], endOfTurn: false)
        #expect(broken.parseError?.detail == DS4MistralToolCalls.malformedDetail)

        // Without a tool call the end of turn does not matter.
        let text = Self.parse(["Just text."], endOfTurn: false)
        #expect(text.parseError == nil)
        #expect(text.visibleText == "Just text.")
    }

    @Test
    func keepsNonStringValues() {
        let output = Self.parse(
            [#"[TOOL_CALLS]t[ARGS]{"n": 42, "f": 1.5, "b": true, "z": null, "a": [3, "x"], "o": {"k": "v"}, "d": 7, "s": "8"}"#],
            parameterTypes: ["t": ["d": .string, "s": .integer]]
        )
        #expect(output.parseError == nil)
        #expect(output.toolCallReplays.map(Self.arguments) == [[
            "n": .number(42),
            "f": .number(1.5),
            "b": .bool(true),
            "z": .null,
            "a": .array([.number(3), .string("x")]),
            "o": .object(["k": .string("v")]),
            // Declared `string`: the raw JSON text.
            "d": .string("7"),
            // A JSON string stays a string whatever is declared.
            "s": .string("8"),
        ]])
    }

    // MARK: - Thinking

    @Test
    func splitsReasoningWithMistralTags() {
        let output = Self.parse(
            ["plan", "[/TH", "INK]", "\n\nHello <think>x</think> [link] [T"],
            startsInsideThinking: true
        )
        #expect(output.parseError == nil)
        #expect(output.reasoningText == "plan")
        #expect(output.visibleText == "Hello <think>x</think> [link] [T")
        #expect(output.toolCalls.isEmpty)
    }

    @Test
    func opensReasoningOutsideThePrefix() {
        let output = Self.parse(["[THINK]why[/THINK]Answer."])
        #expect(output.reasoningText == "why")
        #expect(output.visibleText == "Answer.")
    }

    @Test
    func rejectsAToolCallInsideReasoning() {
        var parser = DS4GeneratedOutputParser(syntax: .mistral5, startsInsideThinking: true)
        _ = parser.consume(#"let me call [TOOL_CALLS]read[ARGS]{}"#)
        #expect(parser.shouldStopGeneration)
        let output = parser.finish(endOfTurn: true)
        #expect(output.parseError?.detail == "tool calling is not allowed inside [THINK][/THINK]")
        #expect(!output.reasoningText.contains("[TOOL_CALLS]"))
        #expect(output.toolCalls.isEmpty)
    }

    // MARK: - Sampling

    @Test
    func neverSamplesGreedily() {
        var parser = DS4GeneratedOutputParser(syntax: .mistral5, startsInsideThinking: false)
        for character in Self.upstreamChunks.joined() {
            _ = parser.consume(String(character))
            #expect(!parser.wantsGreedySampling)
        }

        // DSML still forces greedy sampling between structural tags.
        var dsml = DS4GeneratedOutputParser(syntax: .dsml, startsInsideThinking: false)
        _ = dsml.consume("<｜DSML｜tool_calls>\n")
        #expect(dsml.wantsGreedySampling)
    }

    @Test
    func samplingDefaultsAndOverrides() {
        let defaults = RemoteGenerationClient.ds4Sampling(
            overrides: AgentGenerationParameterOverrides(),
            syntax: .mistral5,
            modelID: 0
        )
        #expect(defaults == DS4SamplingParameters(temperature: 1.0, topK: 0, topP: 1.0, minP: 0.005))

        let overridden = RemoteGenerationClient.ds4Sampling(
            overrides: AgentGenerationParameterOverrides(temperature: 0.3, topP: 0.9, topK: 40, minP: 0.1),
            syntax: .mistral5,
            modelID: 0
        )
        #expect(overridden == DS4SamplingParameters(temperature: 0.3, topK: 40, topP: 0.9, minP: 0.1))

        let dsml = RemoteGenerationClient.ds4Sampling(
            overrides: AgentGenerationParameterOverrides(),
            syntax: .dsml,
            modelID: 0
        )
        #expect(dsml == DS4SamplingParameters(temperature: 0.6, topK: 0, topP: 0.95, minP: 0))
    }

    // MARK: - Live preview

    @Test
    func previewsCallsWhileTheyStream() {
        var parser = DS4GeneratedOutputParser(syntax: .mistral5, startsInsideThinking: false)
        var previews: [DirectAgentToolCallPreview] = []
        let stream = Self.upstreamChunks.joined()
            + #"[TOOL_CALLS]edit[ARGS]{"list": [1, {"a": "]"}], "ok": false}"#
        for character in stream {
            _ = parser.consume(String(character))
            previews += parser.drainToolCallPreviews()
        }
        _ = parser.finish(endOfTurn: true)
        previews += parser.drainToolCallPreviews()

        // Text fragments depend on how the stream was cut: merge them.
        var merged: [DirectAgentToolCallPreview] = []
        for preview in previews {
            if case let .parameterText(text) = preview, case let .parameterText(previous)? = merged.last {
                merged[merged.count - 1] = .parameterText(previous + text)
            } else {
                merged.append(preview)
            }
        }
        #expect(merged == [
            .toolStarted(name: "bash"),
            .parameterStarted(name: "command"),
            .parameterText("echo \"[TOOL_CALLS]\"\n"),
            .parameterEnded,
            .parameterStarted(name: "refresh_sec"),
            .parameterText("2"),
            .parameterEnded,
            .toolStarted(name: "read"),
            .parameterStarted(name: "path"),
            .parameterText("README.md"),
            .parameterEnded,
            .toolStarted(name: "edit"),
            .parameterStarted(name: "list"),
            .parameterText(#"[1, {"a": "]"}]"#),
            .parameterEnded,
            .parameterStarted(name: "ok"),
            .parameterText("false"),
            .parameterEnded,
            .ended,
        ])
    }

    // MARK: - Renderer

    @Test
    func rendersCallsWithPythonSeparators() {
        let replays = [
            DS4ToolCallReplay(
                name: "read",
                argumentsJSON: #"{"path":"README.md","limit":20,"flags":[true,null],"opts":{"a":"b"}}"#
            ),
            DS4ToolCallReplay(name: "bash", argumentsJSON: #"{"command":"echo \"hi\"\n\tdone\u0001\/","refresh_sec":2}"#),
            DS4ToolCallReplay(name: "noargs", argumentsJSON: ""),
            DS4ToolCallReplay(name: "raw", argumentsJSON: "not json"),
        ]
        let rendered = DS4ToolCallRenderer.renderToolCalls(replays, syntax: .mistral5, hasContent: true)
        let expected = #"[TOOL_CALLS]read[ARGS]{"path": "README.md", "limit": 20, "flags": [true, null], "opts": {"a": "b"}}"#
            + #"[TOOL_CALLS]bash[ARGS]{"command": "echo \"hi\"\n\tdone\u0001/", "refresh_sec": 2}"#
            + #"[TOOL_CALLS]noargs[ARGS]{}"#
            + #"[TOOL_CALLS]raw[ARGS]{"arguments": "not json"}"#
        #expect(rendered == expected)
        #expect(
            DS4MistralToolCalls.spacedJSON(#"{ "a" :1,"b":[1 , 2],"c":"x\/y \u00e8"}"#)
                == #"{"a": 1, "b": [1, 2], "c": "x/y è"}"#
        )
    }

    @Test
    func renderedCallsParseBack() {
        let replays = [
            DS4ToolCallReplay(name: "read", argumentsJSON: #"{"path":"README.md","limit":20}"#),
            DS4ToolCallReplay(name: "bash", argumentsJSON: #"{"command":"echo \"[TOOL_CALLS]\"\n","opts":{"a":[1,"b"]}}"#),
            DS4ToolCallReplay(name: "noargs", argumentsJSON: "{}"),
        ]
        let rendered = DS4ToolCallRenderer.renderToolCalls(replays, syntax: .mistral5)
        let output = Self.parse([rendered])
        #expect(output.parseError == nil)
        #expect(output.toolCalls.map(\.name) == ["read", "bash", "noargs"])
        #expect(output.toolCallReplays.map(\.name) == replays.map(\.name))
        #expect(output.toolCallReplays.map(Self.arguments) == replays.map(Self.arguments))
        #expect(
            output.toolCallReplays.map { DS4JSONText.orderedMembers($0.argumentsJSON)?.map(\.key) }
                == replays.map { DS4JSONText.orderedMembers($0.argumentsJSON)?.map(\.key) }
        )
    }

    // MARK: - Prompt and transcript

    static let descriptors = [
        DirectToolDescriptor(
            name: "b",
            description: "B",
            inputSchema: #"{"type":"object","properties":{"x":{"type":"string"}}}"#
        ),
        DirectToolDescriptor(name: "a", description: "A tool", inputSchema: #"{ "type": "object" }"#),
    ]

    static let toolsJSON =
        #"[{"type": "function", "function": {"name":"a","description":"A tool","parameters":{"type":"object"}}}, "#
        + #"{"type": "function", "function": {"name":"b","description":"B","#
        + #""parameters":{"type":"object","properties":{"x":{"type":"string"}}}}}]"#

    @Test
    func buildsTheToolsPromptAndAvailableTools() {
        #expect(DS4ToolsPrompt.availableToolsJSON(descriptors: Self.descriptors) == Self.toolsJSON)
        #expect(DS4ToolsPrompt.cachedAvailableToolsJSON(descriptors: Self.descriptors) == Self.toolsJSON)
        #expect(DS4ToolsPrompt.availableToolsJSON(descriptors: []).isEmpty)
        #expect(
            DS4ToolsPrompt.toolsPrompt(descriptors: Self.descriptors, syntax: .mistral5, hasVision: true)
                == "Use the available tools to complete the task.\n"
        )
        #expect(DS4ToolsPrompt.toolsPrompt(descriptors: [], syntax: .mistral5, hasVision: false).isEmpty)
    }

    static func context(
        tools: Bool = true,
        systemNote: String? = nil,
        preserveThinking: Bool = false
    ) -> DS4TranscriptRenderer.Context {
        DS4TranscriptRenderer.Context(
            syntax: .mistral5,
            thinkMode: DS4EngineABI.ThinkMode.high,
            toolsPrompt: tools ? DS4ToolsPrompt.mistralPrompt : "",
            availableToolsJSON: tools ? Self.toolsJSON : "",
            preserveThinking: preserveThinking,
            systemNote: systemNote
        )
    }

    @Test
    func rendersTheMistralSystemPart() {
        let rendered = DS4TranscriptRenderer.render(
            messages: [["role": "system", "content": "SYS"], ["role": "user", "content": "hi"]],
            context: Self.context(systemNote: "NOTE")
        )
        #expect(rendered.operations == [
            .begin,
            .message(role: "system", content: "Use the available tools to complete the task.\n\n\nSYS\n\nNOTE"),
            .renderedChat("[AVAILABLE_TOOLS]"),
            .text(Self.toolsJSON),
            .renderedChat("[/AVAILABLE_TOOLS]"),
            .thinkPrefix(mode: DS4EngineABI.ThinkMode.high),
            .message(role: "user", content: "hi"),
            .assistantPrefix(mode: DS4EngineABI.ThinkMode.high),
        ])

        let withoutTools = DS4TranscriptRenderer.systemOperations(systemPrompt: "SYS", context: Self.context(tools: false))
        #expect(withoutTools == [
            .begin,
            .message(role: "system", content: "SYS"),
            .thinkPrefix(mode: DS4EngineABI.ThinkMode.high),
        ])
    }

    @Test
    func remindsAndReplaysLikeTheTemplate() {
        let context = Self.context(preserveThinking: true)
        #expect(DS4TranscriptRenderer.reminderOperations(systemPrompt: "SYS", context: context) == [
            .message(
                role: "system",
                content: "\n\n[System prompt reminder follows.]\nUse the available tools to complete the task.\n"
                    + "[End system prompt reminder.]\n\n"
            ),
            .message(role: "system", content: "SYS"),
        ])

        let assistant: [String: Any] = [
            "role": "assistant",
            "content": "Done.",
            "reasoning_content": "why",
            DS4MessageKeys.toolCallReplays: [["name": "read", "arguments": #"{"path":"a"}"#]],
        ]
        #expect(DS4TranscriptRenderer.assistantOperations(for: assistant, context: context) == [
            .assistantPrefix(mode: DS4EngineABI.ThinkMode.high),
            .renderedChat(#"why[/THINK]Done.[TOOL_CALLS]read[ARGS]{"path": "a"}"#),
            .endOfSequence,
        ])
    }
}
