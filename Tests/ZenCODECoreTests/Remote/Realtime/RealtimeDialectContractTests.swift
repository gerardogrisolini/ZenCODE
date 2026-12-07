//
//  RealtimeDialectContractTests.swift
//  ZenCODE
//
//  The common contract of the live dialects: tool declarations and calls,
//  the provider-neutral server events, and the dialect and parser protocols.
//

import Foundation
import Testing
import ToolCore
import ZenCODERuntime

@Suite("Realtime dialect contract")
struct RealtimeDialectContractTests {
    // MARK: - Fixtures

    private static let echoSchema = #"""
    {"type":"object","properties":{"text":{"type":"string"},"count":{"type":"integer"}},"required":["text"]}
    """#

    private static func echoBinding(inputSchema: String = echoSchema) throws -> RemoteToolWireCatalog.Binding {
        let catalog = RemoteToolWireCatalog(descriptors: [
            DirectToolDescriptor(
                name: "fixture.echo",
                description: "Echoes the text.",
                inputSchema: inputSchema
            )
        ])
        return try #require(catalog.bindings.first)
    }

    // MARK: - Tool declarations

    @Test("a declaration is built from a wire catalog binding")
    func declarationFromBinding() throws {
        let binding = try Self.echoBinding()

        let declaration = RealtimeToolDeclaration(binding: binding)

        #expect(declaration.wireName == binding.wireName)
        #expect(declaration.description == "Echoes the text.")
        let parameters = try #require(declaration.parametersObject)
        #expect(parameters["type"] as? String == "object")
        #expect((parameters["required"] as? [String]) == ["text"])
        let properties = try #require(parameters["properties"] as? [String: Any])
        #expect(Set(properties.keys) == ["text", "count"])
        #expect(declaration == RealtimeToolDeclaration(binding: binding))
    }

    @Test("a binding with an unreadable schema has no parameters")
    func declarationWithoutSchema() throws {
        let declaration = RealtimeToolDeclaration(binding: try Self.echoBinding(inputSchema: "not json"))

        #expect(declaration.parameters == nil)
        #expect(declaration.parametersObject == nil)
    }

    @Test("parameters are exposed as an object only when the schema is an object")
    func parametersObject() {
        let object = RealtimeToolDeclaration(
            wireName: "t",
            description: "d",
            parameters: .object(["type": .string("object"), "limit": .number(2)])
        )
        #expect(object.parametersObject?["type"] as? String == "object")
        #expect(object.parametersObject?["limit"] as? Double == 2)

        #expect(RealtimeToolDeclaration(wireName: "t", description: "d").parametersObject == nil)
        #expect(
            RealtimeToolDeclaration(wireName: "t", description: "d", parameters: .array([])).parametersObject == nil
        )
        #expect(
            RealtimeToolDeclaration(wireName: "t", description: "d", parameters: .string("x"))
                != RealtimeToolDeclaration(wireName: "t", description: "d")
        )
    }

    // MARK: - Tool calls

    @Test("a call built from JSON text keeps the JSON types of its arguments")
    func callFromJSONText() throws {
        let call = RealtimeToolCall(
            id: "call-1",
            wireName: "fixture_echo",
            argumentsJSON: #"{"text":"a/b","n":1,"zero":0,"flag":true,"ratio":0.5,"nested":{"k":[1,null]}}"#
        )

        #expect(call.argumentsAreValid)
        #expect(call.arguments["text"] == .string("a/b"))
        #expect(call.arguments["n"] == .number(1))
        #expect(call.arguments["zero"] == .number(0))
        #expect(call.arguments["flag"] == .bool(true))
        #expect(call.arguments["ratio"] == .number(0.5))
        #expect(call.arguments["nested"] == .object(["k": .array([.number(1), .null])]))
        #expect(call.argumentsObject["text"] as? String == "a/b")
    }

    @Test("blank arguments mean a call without arguments")
    func callWithBlankArguments() {
        for text in [nil, "", "  \n"] as [String?] {
            let call = RealtimeToolCall(id: "c", wireName: "w", argumentsJSON: text)

            #expect(call.argumentsAreValid)
            #expect(call.arguments.isEmpty)
            #expect(call.directToolCall.argumentsJSON == "{}")
        }
    }

    @Test("arguments that are not a JSON object are invalid and empty", arguments: [
        "not json", "{", #"{"a":"#, "[1]", "null", "42", #""text""#
    ])
    func callWithInvalidArguments(_ text: String) {
        let call = RealtimeToolCall(id: "c", wireName: "w", argumentsJSON: text)

        #expect(!call.argumentsAreValid)
        #expect(call.arguments.isEmpty)
        #expect(call.argumentsObject.isEmpty)
        #expect(call.directToolCall.argumentsJSON == "{}")
    }

    @Test("a call built from a parsed dictionary keeps the JSON types of its arguments")
    func callFromParsedObject() throws {
        let parsed = try RealtimeWireJSON.decodeObject(
            #"{"n":1,"zero":0,"flag":true,"off":false,"text":"x","list":[0,1,true]}"#
        )

        let call = RealtimeToolCall(id: "c", wireName: "w", argumentsObject: parsed)

        #expect(call.argumentsAreValid)
        #expect(call.arguments["n"] == .number(1))
        #expect(call.arguments["zero"] == .number(0))
        #expect(call.arguments["flag"] == .bool(true))
        #expect(call.arguments["off"] == .bool(false))
        #expect(call.arguments["text"] == .string("x"))
        #expect(call.arguments["list"] == .array([.number(0), .number(1), .bool(true)]))
    }

    @Test("a dictionary that is not JSON makes the call invalid")
    func callFromInvalidObject() {
        let call = RealtimeToolCall(id: "c", wireName: "w", argumentsObject: ["when": Date()])

        #expect(!call.argumentsAreValid)
        #expect(call.arguments.isEmpty)
    }

    @Test("the direct tool call carries the wire name and the canonical arguments")
    func directToolCall() {
        let call = RealtimeToolCall(
            id: "call-9",
            wireName: "fixture_echo",
            argumentsJSON: #"{"text":"a/b","n":1,"flag":true,"nested":{"k":[1,null]}}"#
        )

        let direct = call.directToolCall

        #expect(direct.id == "call-9")
        #expect(direct.name == "fixture_echo")
        #expect(direct.argumentsJSON == #"{"flag":true,"n":1,"nested":{"k":[1,null]},"text":"a/b"}"#)
        #expect(direct.argumentsObject["text"] as? String == "a/b")
        #expect(direct.argumentsObject.count == 4)
    }

    @Test("the direct tool call maps back to the local tool through the wire catalog")
    func directToolCallMapsToLocalTool() throws {
        let binding = try Self.echoBinding()
        let catalog = RemoteToolWireCatalog(descriptors: [binding.descriptor])
        let call = RealtimeToolCall(
            id: "call-2",
            wireName: binding.wireName,
            argumentsJSON: #"{"text":"hi"}"#
        )

        let local = catalog.localToolCall(from: call.directToolCall)

        #expect(local.id == "call-2")
        #expect(local.name == "fixture.echo")
        #expect(local.argumentsJSON == #"{"text":"hi"}"#)
    }

    // MARK: - Configuration and events

    @Test("a session configuration defaults to 24 kHz without resumption")
    func configurationDefaults() {
        let configuration = RealtimeSessionConfiguration(modelID: "gpt-realtime", instructions: "Be brief.")

        #expect(configuration.modelID == "gpt-realtime")
        #expect(configuration.instructions == "Be brief.")
        #expect(configuration.tools.isEmpty)
        #expect(configuration.voice == nil)
        #expect(configuration.inputTranscriptionModel == nil)
        #expect(configuration.sampleRate == 24_000)
        #expect(configuration.resumptionHandle == nil)
        #expect(configuration.thinkingLevel == nil)
    }

    @Test("server events compare by value")
    func serverEventEquality() {
        let call = RealtimeToolCall(id: "c", wireName: "w", argumentsJSON: "{}")

        #expect(RealtimeServerEvent.audio(Data([1, 2])) == .audio(Data([1, 2])))
        #expect(RealtimeServerEvent.audio(Data([1, 2])) != .audio(Data([2, 1])))
        #expect(RealtimeServerEvent.toolCalls([call]) == .toolCalls([call]))
        #expect(RealtimeServerEvent.toolCalls([call]) != .toolCallCancellation(["c"]))
        #expect(RealtimeServerEvent.failure(RealtimeFailure(.timeout)) == .failure(RealtimeFailure(.timeout)))
        #expect(RealtimeServerEvent.failure(RealtimeFailure(.timeout)) != .failure(RealtimeFailure(.network)))
        #expect(RealtimeServerEvent.resumptionHandle("h") != .resumptionHandle("g"))
        #expect(RealtimeServerEvent.ready != .ignored)
        #expect(RealtimeServerEvent.thought("a") == .thought("a"))
        #expect(RealtimeServerEvent.thought("a") != .outputTranscription("a"))
        #expect(RealtimeServerEvent.utteranceComplete != .turnComplete)
    }

    // MARK: - Protocols

    private struct CountingParser: RealtimeEventParser {
        private var messages = 0

        mutating func parse(_ text: String) throws -> [RealtimeServerEvent] {
            messages += 1
            guard (try? RealtimeWireJSON.decodeObject(text)) != nil else {
                throw RealtimeFailure(.invalidEvent)
            }
            return messages == 1 ? [.awaitingConfiguration] : [.ignored]
        }
    }

    private struct StubDialect: RealtimeDialect {
        var sendsConfigurationFirst: Bool { true }
        var connectionLifetime: Duration? { .seconds(600) }
        var supportsResumption: Bool { false }
        var continuesAfterToolResults: Bool { true }

        func configurationMessage(_ configuration: RealtimeSessionConfiguration) -> [String: Any] {
            ["model": configuration.modelID]
        }

        func makeParser() -> any RealtimeEventParser { CountingParser() }
        func textInput(_ text: String) -> [[String: Any]] { [["text": text]] }
        func audioInput(pcm16: Data) -> [String: Any] { ["audio": pcm16.base64EncodedString()] }
        func audioStreamEnd() -> [String: Any]? { nil }

        func toolResult(callID: String, wireName: String, output: String) -> [String: Any] {
            ["id": callID, "name": wireName, "output": RealtimeWireJSON.toolOutputValue(output)]
        }

        func continuation() -> [String: Any]? { nil }
        func cancelResponse() -> [String: Any]? { nil }
        func truncation(_ item: RealtimeAudioItem, audioEndMilliseconds: Int) -> [String: Any]? { nil }
    }

    @Test("each connection gets a parser with its own state")
    func parsersKeepPerConnectionState() throws {
        let dialect: any RealtimeDialect = StubDialect()
        var first = dialect.makeParser()
        var second = dialect.makeParser()

        let firstOfFirst = try first.parse("{}")
        let secondOfFirst = try first.parse("{}")
        let firstOfSecond = try second.parse("{}")
        #expect(firstOfFirst == [.awaitingConfiguration])
        #expect(secondOfFirst == [.ignored])
        #expect(firstOfSecond == [.awaitingConfiguration])

        do {
            _ = try second.parse("not json")
            Issue.record("Expected an invalid event.")
        } catch let failure as RealtimeFailure {
            #expect(failure.cause == .invalidEvent)
        }
    }

    @Test("a dialect builds its messages from the shared contract")
    func dialectMessages() throws {
        let dialect: any RealtimeDialect = StubDialect()
        let configuration = RealtimeSessionConfiguration(modelID: "m", instructions: "i")

        #expect(try RealtimeWireJSON.encode(dialect.configurationMessage(configuration)) == #"{"model":"m"}"#)
        #expect(dialect.sendsConfigurationFirst)
        #expect(dialect.connectionLifetime == .seconds(600))
        #expect(
            try RealtimeWireJSON.encode(dialect.toolResult(callID: "1", wireName: "w", output: #"{"a":1}"#))
                == #"{"id":"1","name":"w","output":{"a":1}}"#
        )
        #expect(
            try RealtimeWireJSON.encode(dialect.toolResult(callID: "1", wireName: "w", output: "done"))
                == #"{"id":"1","name":"w","output":"done"}"#
        )
    }

    @Test("a dialect configures no thinking unless it says otherwise")
    func defaultThinkingLevel() {
        let dialects: [any RealtimeDialect] = [
            StubDialect(),
            RealtimeDialects.make(.openAIRealtime(.openAI)),
            RealtimeDialects.make(.openAIRealtime(.xAI))
        ]

        for dialect in dialects {
            #expect(dialect.thinkingLevel(for: nil) == nil)
            for selection in AgentThinkingSelection.allCases {
                #expect(dialect.thinkingLevel(for: selection) == nil, "\(selection)")
            }
        }
        #expect(RealtimeDialects.make(.geminiLive).thinkingLevel(for: .high) == "HIGH")
    }

    @Test("a tool output is bounded, as JSON too")
    func toolOutputIsBounded() throws {
        let limit = RealtimeWireJSON.maximumToolOutputCharacters
        let longJSON = "[" + Array(repeating: "1", count: limit).joined(separator: ",") + "]"
        let exactJSON = #"{"t":"\#(String(repeating: "a", count: limit - 8))"}"#

        #expect(RealtimeWireJSON.toolOutputValue(longJSON) as? String == String(longJSON.prefix(limit)))
        #expect(exactJSON.count == limit)
        #expect((RealtimeWireJSON.toolOutputValue(exactJSON) as? [String: Any])?["t"] as? String
            == String(repeating: "a", count: limit - 8))
        #expect(RealtimeWireJSON.boundedToolOutput(longJSON).count == limit)
    }
}
