//
//  OpenAIRealtimeDialectTests.swift
//  ZenCODE
//
//  The OpenAI Realtime dialect of the live voice (OpenAI, xAI, and custom
//  compatible endpoints): the session payload of each style, the input
//  messages, the server events including the tool round and the interruption,
//  and the error mapping that never keeps provider text.
//

import Foundation
import Testing
import ToolCore
import ZenCODERuntime

@Suite("OpenAI realtime dialect")
struct OpenAIRealtimeDialectTests {
    // MARK: - Fixtures

    private static let secretMessage = "Incorrect API key sk-secret-123 for org-private."

    private static let echoTool = RealtimeToolDeclaration(
        wireName: "fixture_echo",
        description: "Echoes the text.",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "text": .object(["type": .string("string")]),
                "note": .object(["type": .array([.string("null"), .string("string")])])
            ]),
            "required": .array([.string("text")])
        ])
    )
    private static let pingTool = RealtimeToolDeclaration(wireName: "fixture_ping", description: "Pings.")

    /// `echoTool` as the dialect sends it: flat, with the union type flattened.
    private static let echoToolJSON = #"""
    {"description":"Echoes the text.","name":"fixture_echo","parameters":{"properties":{"note":{"type":"string"},"text":{"type":"string"}},"required":["text"],"type":"object"},"type":"function"}
    """#
    /// `pingTool` as the dialect sends it: with the empty object schema.
    private static let pingToolJSON = #"""
    {"description":"Pings.","name":"fixture_ping","parameters":{"properties":{},"type":"object"},"type":"function"}
    """#

    private static func dialect(_ style: OpenAIRealtimeStyle) -> OpenAIRealtimeDialect {
        OpenAIRealtimeDialect(style: style)
    }

    private static func makeParser(_ style: OpenAIRealtimeStyle = .openAI) -> any RealtimeEventParser {
        dialect(style).makeParser()
    }

    private static func encoded(_ message: [String: Any]) throws -> String {
        try RealtimeWireJSON.encode(message)
    }

    /// The failure a parser throws for `text`, or `nil` when it parses.
    private static func parseFailure(_ text: String) -> RealtimeFailure? {
        var parser = makeParser()
        do {
            _ = try parser.parse(text)
            return nil
        } catch {
            return error as? RealtimeFailure
        }
    }

    // MARK: - Dialect properties

    @Test("the dialect waits for the server and continues by itself", arguments: [
        OpenAIRealtimeStyle.openAI, OpenAIRealtimeStyle.xAI
    ])
    func properties(_ style: OpenAIRealtimeStyle) throws {
        let dialect = Self.dialect(style)

        #expect(dialect.style == style)
        #expect(!dialect.sendsConfigurationFirst)
        #expect(dialect.connectionLifetime == nil)
        #expect(!dialect.supportsResumption)
        #expect(dialect.continuesAfterToolResults)
        #expect(dialect.audioStreamEnd() == nil)
        let continuation = try #require(dialect.continuation())
        let cancellation = try #require(dialect.cancelResponse())
        #expect(try Self.encoded(continuation) == #"{"type":"response.create"}"#)
        #expect(try Self.encoded(cancellation) == #"{"type":"response.cancel"}"#)
    }

    @Test("the dialect configures no thinking, whatever the selection", arguments: [
        OpenAIRealtimeStyle.openAI, OpenAIRealtimeStyle.xAI
    ])
    func noThinkingLevel(_ style: OpenAIRealtimeStyle) throws {
        let dialect = Self.dialect(style)

        #expect(dialect.thinkingLevel(for: nil) == nil)
        for selection in AgentThinkingSelection.allCases {
            #expect(dialect.thinkingLevel(for: selection) == nil, "\(selection)")
        }
        // A level in the configuration leaves the session as it is.
        let plain = RealtimeSessionConfiguration(modelID: "gpt-realtime", instructions: "Be brief.", tools: [Self.echoTool])
        let thinking = RealtimeSessionConfiguration(
            modelID: "gpt-realtime", instructions: "Be brief.", tools: [Self.echoTool], thinkingLevel: "HIGH"
        )
        #expect(try Self.encoded(dialect.configurationMessage(thinking)) == Self.encoded(dialect.configurationMessage(plain)))
    }

    // MARK: - Configuration

    @Test("the OpenAI session carries the GA audio, turn detection, transcription, and tools")
    func openAIConfiguration() throws {
        let configuration = RealtimeSessionConfiguration(
            modelID: "gpt-realtime",
            instructions: "Be brief.",
            tools: [Self.echoTool, Self.pingTool],
            voice: "marin",
            inputTranscriptionModel: "gpt-4o-mini-transcribe",
            sampleRate: 24_000
        )

        let message = try Self.encoded(Self.dialect(.openAI).configurationMessage(configuration))

        #expect(message == #"""
        {"session":{"audio":{"input":{"format":{"rate":24000,"type":"audio/pcm"},"transcription":{"model":"gpt-4o-mini-transcribe"},"turn_detection":{"prefix_padding_ms":300,"silence_duration_ms":700,"type":"server_vad"}},"output":{"format":{"rate":24000,"type":"audio/pcm"},"voice":"marin"}},"instructions":"Be brief.","model":"gpt-realtime","output_modalities":["audio"],"tool_choice":"auto","tools":[\#(Self.echoToolJSON),\#(Self.pingToolJSON)],"type":"realtime"},"type":"session.update"}
        """#)
    }

    @Test("the OpenAI session omits the voice, the transcription, the tools, and blank instructions")
    func openAIConfigurationWithoutOptionals() throws {
        let configuration = RealtimeSessionConfiguration(
            modelID: "my-realtime",
            instructions: " \n",
            voice: "  ",
            inputTranscriptionModel: "",
            sampleRate: 16_000
        )

        let message = try Self.encoded(Self.dialect(.openAI).configurationMessage(configuration))

        #expect(message == #"""
        {"session":{"audio":{"input":{"format":{"rate":16000,"type":"audio/pcm"},"turn_detection":{"prefix_padding_ms":300,"silence_duration_ms":700,"type":"server_vad"}},"output":{"format":{"rate":16000,"type":"audio/pcm"}}},"model":"my-realtime","output_modalities":["audio"],"type":"realtime"},"type":"session.update"}
        """#)
    }

    @Test("the xAI session is flat, has no model, tool choice, or transcription")
    func xAIConfiguration() throws {
        let configuration = RealtimeSessionConfiguration(
            modelID: "grok-voice-latest",
            instructions: "Be brief.",
            tools: [Self.echoTool, Self.pingTool],
            voice: "eve",
            inputTranscriptionModel: "ignored-transcriber",
            sampleRate: 24_000
        )

        let message = try Self.encoded(Self.dialect(.xAI).configurationMessage(configuration))

        #expect(message == #"""
        {"session":{"audio":{"input":{"format":{"rate":24000,"type":"audio/pcm"}},"output":{"format":{"rate":24000,"type":"audio/pcm"}}},"instructions":"Be brief.","tools":[\#(Self.echoToolJSON),\#(Self.pingToolJSON)],"turn_detection":{"type":"server_vad"},"voice":"eve"},"type":"session.update"}
        """#)
    }

    @Test("the xAI session omits the voice, the tools, and empty instructions")
    func xAIConfigurationWithoutOptionals() throws {
        let configuration = RealtimeSessionConfiguration(
            modelID: "grok-voice-latest",
            instructions: "",
            sampleRate: 16_000
        )

        let message = try Self.encoded(Self.dialect(.xAI).configurationMessage(configuration))

        #expect(message == #"""
        {"session":{"audio":{"input":{"format":{"rate":16000,"type":"audio/pcm"}},"output":{"format":{"rate":16000,"type":"audio/pcm"}}},"turn_detection":{"type":"server_vad"}},"type":"session.update"}
        """#)
    }

    // MARK: - Input messages

    @Test("text input creates a user message and asks for a response")
    func textInput() throws {
        let messages = try Self.dialect(.openAI).textInput("Hello \"there\"").map(Self.encoded)

        #expect(messages == [
            #"{"item":{"content":[{"text":"Hello \"there\"","type":"input_text"}],"role":"user","type":"message"},"type":"conversation.item.create"}"#,
            #"{"type":"response.create"}"#
        ])
    }

    @Test("audio input appends the base64 PCM16 to the input buffer")
    func audioInput() throws {
        let message = try Self.encoded(Self.dialect(.xAI).audioInput(pcm16: Data([1, 2, 3])))

        #expect(message == #"{"audio":"AQID","type":"input_audio_buffer.append"}"#)
    }

    @Test("a tool result is a function call output whose output stays a string")
    func toolResult() throws {
        let dialect = Self.dialect(.openAI)

        let text = try Self.encoded(dialect.toolResult(callID: "call_1", wireName: "fixture_echo", output: "done"))
        let json = try Self.encoded(
            dialect.toolResult(callID: "call_2", wireName: "fixture_echo", output: #"{"ok":true}"#)
        )

        #expect(text == #"{"item":{"call_id":"call_1","output":"done","type":"function_call_output"},"type":"conversation.item.create"}"#)
        #expect(json == #"{"item":{"call_id":"call_2","output":"{\"ok\":true}","type":"function_call_output"},"type":"conversation.item.create"}"#)
    }

    @Test("a long tool output is cut, also when it is valid JSON")
    func longToolResult() throws {
        let dialect = Self.dialect(.openAI)
        let limit = RealtimeWireJSON.maximumToolOutputCharacters
        let longText = String(repeating: "x", count: limit + 4_000)
        let longJSON = #"{"text":"\#(String(repeating: "y", count: limit + 4_000))"}"#
        let exactText = String(repeating: "z", count: limit)
        let shortJSON = #"{"ok":true}"#

        func output(_ value: String) throws -> String {
            let message = dialect.toolResult(callID: "c", wireName: "w", output: value)
            let item = try #require(message["item"] as? [String: Any])
            return try #require(item["output"] as? String)
        }

        #expect(try output(longText) == String(repeating: "x", count: limit))
        #expect(try output(longJSON) == String(longJSON.prefix(limit)))
        #expect(try output(exactText) == exactText)
        #expect(try output(shortJSON) == shortJSON)
    }

    @Test("the truncation cuts the audio of an item where it stopped being heard", arguments: [
        OpenAIRealtimeStyle.openAI, OpenAIRealtimeStyle.xAI
    ])
    func truncation(_ style: OpenAIRealtimeStyle) throws {
        let dialect = Self.dialect(style)
        let item = RealtimeAudioItem(id: "item_7", contentIndex: 1)

        let message = try #require(dialect.truncation(item, audioEndMilliseconds: 1_250))
        let negative = try #require(dialect.truncation(item, audioEndMilliseconds: -5))

        #expect(try Self.encoded(message) == #"{"audio_end_ms":1250,"content_index":1,"event_id":"zencode_truncate","item_id":"item_7","type":"conversation.item.truncate"}"#)
        #expect(negative["audio_end_ms"] as? Int == 0)
    }

    // MARK: - Session events

    @Test("the session events configure the connection", arguments: [
        OpenAIRealtimeStyle.openAI, OpenAIRealtimeStyle.xAI
    ])
    func sessionEvents(_ style: OpenAIRealtimeStyle) throws {
        var parser = Self.makeParser(style)

        let created = try parser.parse(#"{"type":"session.created","session":{"id":"sess_1"}}"#)
        let conversation = try parser.parse(#"{"type":"conversation.created","conversation":{"id":"conv_1"}}"#)
        let updated = try parser.parse(#"{"type":"session.updated","session":{"id":"sess_1"}}"#)
        let started = try parser.parse(#"{"type":"response.created","response":{"id":"resp_1"}}"#)

        // Either opening event asks for the configuration: xAI documents
        // `conversation.created` as the first message, OpenAI sends it after
        // `session.created`. The connection sends the configuration once.
        #expect(created == [.awaitingConfiguration])
        #expect(conversation == [.awaitingConfiguration])
        #expect(updated == [.ready])
        #expect(started == [.responseStarted])
    }

    @Test("events without effect are ignored", arguments: [
        "rate_limits.updated", "response.output_audio.done", "response.content_part.added",
        "input_audio_buffer.speech_stopped", "input_audio_buffer.committed", "conversation.item.truncated",
        "response.output_item.done", "something.unknown"
    ])
    func ignoredEvents(_ type: String) throws {
        var parser = Self.makeParser()

        let events = try parser.parse(#"{"type":"\#(type)"}"#)

        #expect(events == [.ignored])
    }

    // MARK: - Audio and transcription

    @Test("audio deltas decode under the GA and the beta names", arguments: [
        "response.output_audio.delta", "response.audio.delta"
    ])
    func audioDelta(_ type: String) throws {
        var parser = Self.makeParser()

        let events = try parser.parse(#"{"type":"\#(type)","delta":"AQID"}"#)

        #expect(events == [.audio(Data([1, 2, 3]))])
    }

    @Test("an empty audio delta has no effect")
    func emptyAudioDelta() throws {
        var parser = Self.makeParser()

        let events = try parser.parse(#"{"type":"response.output_audio.delta","delta":""}"#)

        #expect(events == [.ignored])
    }

    @Test("the item of the audio is reported before its first delta", arguments: [
        OpenAIRealtimeStyle.openAI, OpenAIRealtimeStyle.xAI
    ])
    func audioItem(_ style: OpenAIRealtimeStyle) throws {
        var parser = Self.makeParser(style)

        let first = try parser.parse(
            #"{"type":"response.output_audio.delta","item_id":"item_1","content_index":0,"delta":"AQI="}"#
        )
        let second = try parser.parse(
            #"{"type":"response.output_audio.delta","item_id":"item_1","content_index":0,"delta":"AwQ="}"#
        )
        let nextPart = try parser.parse(
            #"{"type":"response.output_audio.delta","item_id":"item_1","content_index":1,"delta":"BQY="}"#
        )
        let nextItem = try parser.parse(#"{"type":"response.audio.delta","item_id":"item_2","delta":"Bwg="}"#)

        #expect(first == [.audioItem(RealtimeAudioItem(id: "item_1", contentIndex: 0)), .audio(Data([1, 2]))])
        #expect(second == [.audio(Data([3, 4]))])
        #expect(nextPart == [.audioItem(RealtimeAudioItem(id: "item_1", contentIndex: 1)), .audio(Data([5, 6]))])
        // Without a content index the first part is meant.
        #expect(nextItem == [.audioItem(RealtimeAudioItem(id: "item_2", contentIndex: 0)), .audio(Data([7, 8]))])
    }

    @Test("an audio delta that is not base64 is an invalid event", arguments: [
        #"{"type":"response.output_audio.delta","delta":"not base64!"}"#,
        #"{"type":"response.audio.delta","delta":"****"}"#,
        #"{"type":"response.output_audio.delta","delta":42}"#,
        #"{"type":"response.output_audio.delta"}"#
    ])
    func invalidAudioDelta(_ text: String) {
        #expect(Self.parseFailure(text)?.cause == .invalidEvent)
    }

    @Test("output transcription deltas decode under the GA and the beta names", arguments: [
        "response.output_audio_transcript.delta", "response.audio_transcript.delta",
        "response.output_text.delta", "response.text.delta"
    ])
    func outputTranscription(_ type: String) throws {
        var parser = Self.makeParser()

        let events = try parser.parse(#"{"type":"\#(type)","delta":"Ciao "}"#)
        let empty = try parser.parse(#"{"type":"\#(type)","delta":""}"#)
        let absent = try parser.parse(#"{"type":"\#(type)"}"#)

        #expect(events == [.outputTranscription("Ciao ")])
        #expect(empty == [.ignored])
        #expect(absent == [.ignored])
    }

    @Test("the transcription of the user's speech is reported once completed")
    func inputTranscription() throws {
        var parser = Self.makeParser()

        let events = try parser.parse(
            #"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_1","transcript":"Hello there"}"#
        )
        let empty = try parser.parse(
            #"{"type":"conversation.item.input_audio_transcription.completed","transcript":""}"#
        )

        #expect(events == [.inputTranscription("Hello there")])
        #expect(empty == [.ignored])
    }

    // MARK: - Tool round

    @Test("a response with tool calls ends a tool round, the next one ends a turn", arguments: [
        OpenAIRealtimeStyle.openAI, OpenAIRealtimeStyle.xAI
    ])
    func toolRound(_ style: OpenAIRealtimeStyle) throws {
        var parser = Self.makeParser(style)

        let started = try parser.parse(#"{"type":"response.created","response":{"id":"resp_1"}}"#)
        let first = try parser.parse(
            #"{"type":"response.function_call_arguments.done","call_id":"call_1","name":"fixture_echo","arguments":"{\"text\":\"hi\",\"n\":2}"}"#
        )
        let second = try parser.parse(
            #"{"type":"response.function_call_arguments.done","call_id":"call_2","name":"fixture_ping","arguments":""}"#
        )
        let done = try parser.parse(#"{"type":"response.done","response":{"id":"resp_1","status":"completed"}}"#)
        let continued = try parser.parse(#"{"type":"response.created","response":{"id":"resp_2"}}"#)
        let finished = try parser.parse(#"{"type":"response.done","response":{"id":"resp_2","status":"completed"}}"#)

        #expect(started == [.responseStarted])
        #expect(first == [.toolCalls([
            RealtimeToolCall(id: "call_1", wireName: "fixture_echo", argumentsJSON: #"{"text":"hi","n":2}"#)
        ])])
        #expect(second == [.toolCalls([RealtimeToolCall(id: "call_2", wireName: "fixture_ping", argumentsJSON: nil)])])
        #expect(done == [.toolRoundComplete])
        #expect(continued == [.responseStarted])
        #expect(finished == [.turnComplete])
    }

    @Test("tool call arguments keep their JSON types")
    func toolCallArguments() throws {
        var parser = Self.makeParser()

        let events = try parser.parse(
            #"{"type":"response.function_call_arguments.done","call_id":"call_1","name":"w","arguments":"{\"n\":1,\"flag\":true,\"text\":\"a/b\"}"}"#
        )

        guard case let .toolCalls(calls) = try #require(events.first), let call = calls.first else {
            Issue.record("Expected a tool call.")
            return
        }
        #expect(calls.count == 1)
        #expect(call.argumentsAreValid)
        #expect(call.arguments["n"] == .number(1))
        #expect(call.arguments["flag"] == .bool(true))
        #expect(call.arguments["text"] == .string("a/b"))
    }

    @Test("arguments that are not a JSON object make the call invalid", arguments: [
        "not json", "[1]", "{"
    ])
    func invalidToolCallArguments(_ arguments: String) throws {
        var parser = Self.makeParser()
        let text = try Self.encoded([
            "type": "response.function_call_arguments.done",
            "call_id": "call_1",
            "name": "w",
            "arguments": arguments
        ])

        let events = try parser.parse(text)

        guard case let .toolCalls(calls) = try #require(events.first), let call = calls.first else {
            Issue.record("Expected a tool call.")
            return
        }
        #expect(!call.argumentsAreValid)
        #expect(call.arguments.isEmpty)
    }

    @Test("the name comes from the item announced before the arguments", arguments: [
        "response.output_item.added", "conversation.item.added"
    ])
    func toolNameFromAnnouncedItem(_ type: String) throws {
        var parser = Self.makeParser()

        let added = try parser.parse(
            #"{"type":"\#(type)","item":{"id":"item_1","type":"function_call","name":"fixture_echo","call_id":"call_1","arguments":""}}"#
        )
        let events = try parser.parse(
            #"{"type":"response.function_call_arguments.done","item_id":"item_1","call_id":"call_1","arguments":"{\"text\":\"hi\"}"}"#
        )

        #expect(added == [.ignored])
        #expect(events == [.toolCalls([
            RealtimeToolCall(id: "call_1", wireName: "fixture_echo", argumentsJSON: #"{"text":"hi"}"#)
        ])])
    }

    @Test("a name in the arguments event prevails over the announced one")
    func toolNameInEventPrevails() throws {
        var parser = Self.makeParser()

        _ = try parser.parse(
            #"{"type":"response.output_item.added","item":{"id":"item_1","type":"function_call","name":"announced","call_id":"call_1"}}"#
        )
        let events = try parser.parse(
            #"{"type":"response.function_call_arguments.done","item_id":"item_1","call_id":"call_1","name":"fixture_echo","arguments":"{}"}"#
        )

        #expect(events == [.toolCalls([RealtimeToolCall(id: "call_1", wireName: "fixture_echo", argumentsJSON: "{}")])])
    }

    @Test("a call whose name is unknown is still reported, so it can be answered")
    func toolCallWithoutName() throws {
        var parser = Self.makeParser()

        _ = try parser.parse(
            #"{"type":"conversation.item.added","item":{"id":"item_9","type":"message","name":"not-a-function"}}"#
        )
        let events = try parser.parse(
            #"{"type":"response.function_call_arguments.done","item_id":"item_9","call_id":"call_9","arguments":"{}"}"#
        )

        #expect(events == [.toolCalls([RealtimeToolCall(id: "call_9", wireName: "", argumentsJSON: "{}")])])
    }

    @Test("a tool call without a call ID is an invalid event")
    func toolCallWithoutCallID() {
        let text = #"{"type":"response.function_call_arguments.done","name":"fixture_echo","arguments":"{}"}"#

        #expect(Self.parseFailure(text)?.cause == .invalidEvent)
    }

    // MARK: - Interruption

    @Test("speech during a response interrupts it and its closing event is ignored", arguments: [
        OpenAIRealtimeStyle.openAI, OpenAIRealtimeStyle.xAI
    ])
    func interruption(_ style: OpenAIRealtimeStyle) throws {
        var parser = Self.makeParser(style)

        let started = try parser.parse(#"{"type":"response.created","response":{"id":"resp_1"}}"#)
        let speech = try parser.parse(#"{"type":"input_audio_buffer.speech_started","audio_start_ms":1200}"#)
        let cancelled = try parser.parse(#"{"type":"response.done","response":{"id":"resp_1","status":"cancelled"}}"#)
        let secondSpeech = try parser.parse(#"{"type":"input_audio_buffer.speech_started"}"#)
        let next = try parser.parse(#"{"type":"response.created","response":{"id":"resp_2"}}"#)
        let finished = try parser.parse(#"{"type":"response.done","response":{"id":"resp_2","status":"completed"}}"#)

        #expect(started == [.responseStarted])
        #expect(speech == [.userSpeechStarted, .interrupted])
        #expect(cancelled == [.ignored])
        #expect(secondSpeech == [.userSpeechStarted])
        #expect(next == [.responseStarted])
        #expect(finished == [.turnComplete])
    }

    @Test("speech after the response ended only starts the user's turn: the voice controller stops the playback")
    func speechWithoutResponse() throws {
        var parser = Self.makeParser()

        let events = try parser.parse(#"{"type":"input_audio_buffer.speech_started"}"#)
        let afterTurn = try parser.parse(#"{"type":"response.created","response":{}}"#)
        let done = try parser.parse(#"{"type":"response.done","response":{"status":"completed"}}"#)
        let speech = try parser.parse(#"{"type":"input_audio_buffer.speech_started"}"#)

        #expect(events == [.userSpeechStarted])
        #expect(afterTurn == [.responseStarted])
        #expect(done == [.turnComplete])
        // The provider has nothing left to interrupt, but its audio may still
        // be playing: `userSpeechStarted` is what stops it, locally, and no
        // `interrupted` ends the turn a second time.
        #expect(speech == [.userSpeechStarted])
    }

    @Test("a response cancelled without the user speaking is reported as interrupted")
    func cancelledWithoutInterruption() throws {
        var parser = Self.makeParser()

        _ = try parser.parse(#"{"type":"response.created","response":{"id":"resp_1"}}"#)
        let cancelled = try parser.parse(#"{"type":"response.done","response":{"id":"resp_1","status":"cancelled"}}"#)
        let again = try parser.parse(#"{"type":"response.created","response":{"id":"resp_2"}}"#)
        let completed = try parser.parse(#"{"type":"response.done","response":{"id":"resp_2","status":"completed"}}"#)

        #expect(cancelled == [.interrupted])
        #expect(again == [.responseStarted])
        #expect(completed == [.turnComplete])
    }

    @Test("a response without status ends the turn")
    func responseDoneWithoutStatus() throws {
        var parser = Self.makeParser()

        let events = try parser.parse(#"{"type":"response.done"}"#)

        #expect(events == [.turnComplete])
    }

    @Test("each connection keeps its own response state")
    func parsersKeepTheirOwnState() throws {
        let dialect = Self.dialect(.openAI)
        var first = dialect.makeParser()
        var second = dialect.makeParser()

        _ = try first.parse(#"{"type":"response.created","response":{}}"#)
        let interrupted = try first.parse(#"{"type":"input_audio_buffer.speech_started"}"#)
        let other = try second.parse(#"{"type":"input_audio_buffer.speech_started"}"#)

        #expect(interrupted == [.userSpeechStarted, .interrupted])
        #expect(other == [.userSpeechStarted])
    }

    // MARK: - Errors

    struct ErrorCase: CustomTestStringConvertible, Sendable {
        let code: String?
        let type: String?
        let cause: RealtimeFailure.Cause
        let status: String?

        var testDescription: String { "code \(code ?? "nil"), type \(type ?? "nil")" }
    }

    static let errorCases: [ErrorCase] = [
        ErrorCase(code: "invalid_api_key", type: "invalid_request_error", cause: .authRejected, status: "invalid_api_key"),
        ErrorCase(code: "insufficient_quota", type: nil, cause: .quota, status: "insufficient_quota"),
        ErrorCase(code: "rate_limit_exceeded", type: nil, cause: .rateLimited, status: "rate_limit_exceeded"),
        ErrorCase(code: "model_not_found", type: nil, cause: .modelUnavailable, status: "model_not_found"),
        ErrorCase(code: "session_expired", type: nil, cause: .sessionExpired, status: "session_expired"),
        ErrorCase(code: "server_error", type: nil, cause: .serverError, status: "server_error"),
        ErrorCase(code: nil, type: "server_error", cause: .serverError, status: "server_error"),
        ErrorCase(code: "unlisted_code", type: "insufficient_quota", cause: .quota, status: "insufficient_quota"),
        ErrorCase(code: "Rate_Limit_Exceeded", type: nil, cause: .rateLimited, status: "rate_limit_exceeded"),
        ErrorCase(code: "invalid_value", type: "invalid_request_error", cause: .providerError, status: nil),
        ErrorCase(code: nil, type: nil, cause: .providerError, status: nil)
    ]

    private static func errorObject(_ errorCase: ErrorCase) -> [String: Any] {
        var error: [String: Any] = ["message": secretMessage]
        if let code = errorCase.code {
            error["code"] = code
        }
        if let type = errorCase.type {
            error["type"] = type
        }
        return error
    }

    /// Nothing of the provider's text may be reachable from a failure.
    private func expectNoProviderText(_ failure: RealtimeFailure) {
        let reachable = "\(failure.errorDescription ?? "") \(String(describing: failure)) \(failure.providerStatus ?? "")"
        #expect(!reachable.contains("sk-secret"))
        #expect(!reachable.contains("org-private"))
        #expect(!reachable.contains("Incorrect"))
    }

    @Test("an error event maps to a failure that keeps no provider text", arguments: errorCases)
    func errorEvent(_ errorCase: ErrorCase) throws {
        var parser = Self.makeParser()
        let text = try Self.encoded(["type": "error", "error": Self.errorObject(errorCase)])

        let events = try parser.parse(text)

        #expect(events == [.failure(RealtimeFailure(errorCase.cause, providerStatus: errorCase.status))])
        if case let .failure(failure)? = events.first {
            expectNoProviderText(failure)
        }
    }

    @Test("an error event without a body is a provider error")
    func errorEventWithoutBody() throws {
        var parser = Self.makeParser()

        let events = try parser.parse(#"{"type":"error"}"#)

        #expect(events == [.failure(RealtimeFailure(.providerError))])
    }

    @Test("a cancellation that arrived after the response ended and a failed truncation do not end the session")
    func benignErrors() throws {
        var parser = Self.makeParser()

        let lateCancel = try parser.parse(
            #"{"type":"error","error":{"type":"invalid_request_error","code":"response_cancel_not_active","message":"x"}}"#
        )
        let truncation = try parser.parse(
            #"{"type":"error","error":{"type":"invalid_request_error","code":"invalid_value","event_id":"zencode_truncate"}}"#
        )
        let other = try parser.parse(
            #"{"type":"error","error":{"type":"invalid_request_error","code":"invalid_value","event_id":"evt_1"}}"#
        )

        #expect(lateCancel == [.ignored])
        #expect(truncation == [.ignored])
        #expect(other == [.failure(RealtimeFailure(.providerError))])
    }

    @Test("a failed response maps the error of its status details", arguments: errorCases)
    func failedResponse(_ errorCase: ErrorCase) throws {
        var parser = Self.makeParser()
        let text = try Self.encoded([
            "type": "response.done",
            "response": [
                "id": "resp_1",
                "status": "failed",
                "status_details": ["type": "failed", "error": Self.errorObject(errorCase)] as [String: Any]
            ] as [String: Any]
        ])
        _ = try parser.parse(#"{"type":"response.created","response":{"id":"resp_1"}}"#)

        let events = try parser.parse(text)

        #expect(events == [.failure(RealtimeFailure(errorCase.cause, providerStatus: errorCase.status))])
        if case let .failure(failure)? = events.first {
            expectNoProviderText(failure)
        }
    }

    @Test("a failed response without details is a provider error")
    func failedResponseWithoutDetails() throws {
        var parser = Self.makeParser()

        let events = try parser.parse(#"{"type":"response.done","response":{"status":"failed"}}"#)

        #expect(events == [.failure(RealtimeFailure(.providerError))])
    }

    // MARK: - Invalid events

    @Test("text that is not a JSON object is an invalid event", arguments: [
        "", "not json", "{", "[1,2]", "42", #""text""#, "null"
    ])
    func invalidJSON(_ text: String) {
        #expect(Self.parseFailure(text)?.cause == .invalidEvent)
    }

    @Test("an event without a string type is an invalid event", arguments: [
        "{}", #"{"type":7}"#, #"{"type":null}"#, #"{"type":["session.created"]}"#, #"{"event":"session.created"}"#
    ])
    func missingType(_ text: String) {
        #expect(Self.parseFailure(text)?.cause == .invalidEvent)
    }
}
