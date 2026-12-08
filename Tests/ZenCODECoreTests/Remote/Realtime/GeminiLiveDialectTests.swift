//
//  GeminiLiveDialectTests.swift
//  ZenCODE
//
//  The Gemini Live dialect: the deterministic setup message and its schema
//  reduction, the outgoing messages, and the parser of the server messages,
//  including the allowlisted failures that never carry provider text.
//

import Foundation
import Testing
import ToolCore
import ZenCODERuntime

@Suite("Gemini Live dialect")
struct GeminiLiveDialectTests {
    // MARK: - Fixtures

    private static let echoSchema = #"""
    {"type":"object","properties":{"text":{"type":"string"},"count":{"type":"integer"}},"required":["text"]}
    """#

    private static let minimalSetup = #"""
    {"setup":{"contextWindowCompression":{"slidingWindow":{}},"generationConfig":{"responseModalities":["AUDIO"]},\#
    "inputAudioTranscription":{},"model":"models/gemini-live","outputAudioTranscription":{},\#
    "realtimeInputConfig":{"automaticActivityDetection":{"prefixPaddingMs":120,"silenceDurationMs":700}},\#
    "sessionResumption":{}}}
    """#

    private static func configurationJSON(_ configuration: RealtimeSessionConfiguration) throws -> String {
        try RealtimeWireJSON.encode(GeminiLiveDialect().configurationMessage(configuration))
    }

    /// The `parameters` of the only declaration of a configuration built from
    /// `schema`, as JSON text; `nil` when the declaration has none.
    private static func reducedParameters(_ schema: String?) throws -> String? {
        var parameters: JSONValue?
        if let schema {
            let value: JSONValue = try #require(RealtimeWireJSON.decodeValue(schema))
            parameters = value
        }
        let tool = RealtimeToolDeclaration(wireName: "t", description: "d", parameters: parameters)
        let configuration = RealtimeSessionConfiguration(modelID: "m", instructions: "", tools: [tool])
        let message = GeminiLiveDialect().configurationMessage(configuration)
        let setup = try #require(message["setup"] as? [String: Any])
        let tools = try #require(setup["tools"] as? [[String: Any]])
        let declarations = try #require(tools.first?["functionDeclarations"] as? [[String: Any]])
        let declaration = try #require(declarations.first)
        guard let reduced = declaration["parameters"] as? [String: Any] else {
            return nil
        }
        return try RealtimeWireJSON.encode(reduced)
    }

    private static func parse(_ text: String) throws -> [RealtimeServerEvent] {
        var parser = GeminiLiveDialect().makeParser()
        return try parser.parse(text)
    }

    /// The failure that parsing `text` throws, or `nil` when it parses.
    private static func thrownFailure(_ text: String) -> RealtimeFailure? {
        var parser = GeminiLiveDialect().makeParser()
        do {
            _ = try parser.parse(text)
            return nil
        } catch {
            return error as? RealtimeFailure
        }
    }

    private static func audioMessage(_ bytes: [UInt8]) -> String {
        let data = Data(bytes).base64EncodedString()
        return #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"data":"\#(data)","mimeType":"audio/pcm;rate=24000"}}]}}}"#
    }

    // MARK: - Properties

    @Test("the dialect sends its setup first and resumes a dropped session")
    func dialectProperties() {
        let dialect = GeminiLiveDialect()

        #expect(dialect.sendsConfigurationFirst)
        #expect(dialect.connectionLifetime == .seconds(600))
        #expect(dialect.supportsResumption)
        #expect(!dialect.continuesAfterToolResults)
        #expect(dialect.continuation() == nil)
        #expect(dialect.cancelResponse() == nil)
        // The server keeps only what it sent when interrupted: nothing to cut.
        #expect(dialect.truncation(RealtimeAudioItem(id: "i", contentIndex: 0), audioEndMilliseconds: 10) == nil)
    }

    // MARK: - Setup

    @Test("the minimal setup is deterministic")
    func minimalConfiguration() throws {
        let configuration = RealtimeSessionConfiguration(modelID: "gemini-live", instructions: "")

        #expect(try Self.configurationJSON(configuration) == Self.minimalSetup)
        #expect(try Self.configurationJSON(configuration) == Self.configurationJSON(configuration))
    }

    @Test("the full setup carries the voice, instructions, tools, and resumption handle")
    func fullConfiguration() throws {
        let tool = RealtimeToolDeclaration(
            wireName: "fixture_echo",
            description: "Echoes the text.",
            parameters: try #require(RealtimeWireJSON.decodeValue(Self.echoSchema)) as JSONValue
        )
        let configuration = RealtimeSessionConfiguration(
            modelID: "gemini-live",
            instructions: "Be brief.",
            tools: [tool],
            voice: "Charon",
            inputTranscriptionModel: "ignored",
            sampleRate: 16_000,
            resumptionHandle: "h-1"
        )

        let expected = #"""
        {"setup":{"contextWindowCompression":{"slidingWindow":{}},"generationConfig":{"responseModalities":["AUDIO"],\#
        "speechConfig":{"voiceConfig":{"prebuiltVoiceConfig":{"voiceName":"Charon"}}}},\#
        "inputAudioTranscription":{},"model":"models/gemini-live","outputAudioTranscription":{},\#
        "realtimeInputConfig":{"automaticActivityDetection":{"prefixPaddingMs":120,"silenceDurationMs":700}},\#
        "sessionResumption":{"handle":"h-1"},"systemInstruction":{"parts":[{"text":"Be brief."}]},\#
        "tools":[{"functionDeclarations":[{"behavior":"BLOCKING","description":"Echoes the text.","name":"fixture_echo",\#
        "parameters":{"properties":{"count":{"type":"integer"},"text":{"type":"string"}},\#
        "required":["text"],"type":"object"}}]}]}}
        """#
        #expect(try Self.configurationJSON(configuration) == expected)
    }

    @Test("blank voice, instructions, and resumption handle are omitted")
    func blankFieldsAreOmitted() throws {
        let configuration = RealtimeSessionConfiguration(
            modelID: "gemini-live",
            instructions: " \n ",
            voice: "  ",
            resumptionHandle: ""
        )

        #expect(try Self.configurationJSON(configuration) == Self.minimalSetup)
    }

    @Test("the models/ prefix is added once", arguments: [
        ("gemini-live", "models/gemini-live"),
        ("models/gemini-live", "models/gemini-live"),
        (" gemini-live ", "models/gemini-live")
    ])
    func modelPrefix(_ modelID: String, _ expected: String) throws {
        let configuration = RealtimeSessionConfiguration(modelID: modelID, instructions: "")
        let message = GeminiLiveDialect().configurationMessage(configuration)

        let setup = try #require(message["setup"] as? [String: Any])
        #expect(setup["model"] as? String == expected)
    }

    @Test("a tool without parameters is declared by name, description, and behavior only")
    func declarationWithoutParameters() throws {
        let tool = RealtimeToolDeclaration(wireName: "ping", description: "")
        let configuration = RealtimeSessionConfiguration(modelID: "m", instructions: "", tools: [tool])

        let message = GeminiLiveDialect().configurationMessage(configuration)

        let setup = try #require(message["setup"] as? [String: Any])
        let tools = try #require(setup["tools"] as? [[String: Any]])
        #expect(tools.count == 1)
        let declarations = try #require(tools.first?["functionDeclarations"] as? [[String: Any]])
        let declaration = try #require(declarations.first)
        #expect(try RealtimeWireJSON.encode(declaration) == #"{"behavior":"BLOCKING","description":"","name":"ping"}"#)
    }

    // MARK: - Thinking

    @Test("every thinking selection maps to a Live API level, MINIMAL and below to none")
    func thinkingLevels() {
        let expected: [AgentThinkingSelection: String?] = [
            .off: nil, .enabled: nil, .minimal: nil,
            .low: "LOW", .medium: "MEDIUM", .high: "HIGH",
            .xhigh: "HIGH", .max: "HIGH", .ultra: "HIGH"
        ]
        let dialect = GeminiLiveDialect()

        #expect(Set(expected.keys) == Set(AgentThinkingSelection.allCases))
        for (selection, level) in expected {
            #expect(dialect.thinkingLevel(for: selection) == level, "\(selection)")
        }
        #expect(dialect.thinkingLevel(for: nil) == nil)
    }

    @Test("a thinking level asks for the thoughts and declares every function non-blocking")
    func thinkingConfiguration() throws {
        let echo = RealtimeToolDeclaration(
            wireName: "fixture_echo",
            description: "Echoes the text.",
            parameters: try #require(RealtimeWireJSON.decodeValue(Self.echoSchema)) as JSONValue
        )
        let ping = RealtimeToolDeclaration(wireName: "ping", description: "")
        let configuration = RealtimeSessionConfiguration(
            modelID: "gemini-live", instructions: "", tools: [echo, ping], thinkingLevel: "LOW"
        )

        let expected = #"""
        {"setup":{"contextWindowCompression":{"slidingWindow":{}},"generationConfig":{"responseModalities":["AUDIO"],\#
        "thinkingConfig":{"includeThoughts":true,"thinkingLevel":"LOW"}},\#
        "inputAudioTranscription":{},"model":"models/gemini-live","outputAudioTranscription":{},\#
        "realtimeInputConfig":{"automaticActivityDetection":{"prefixPaddingMs":120,"silenceDurationMs":700}},\#
        "sessionResumption":{},"tools":[{"functionDeclarations":[{"behavior":"NON_BLOCKING",\#
        "description":"Echoes the text.","name":"fixture_echo",\#
        "parameters":{"properties":{"count":{"type":"integer"},"text":{"type":"string"}},\#
        "required":["text"],"type":"object"}},{"behavior":"NON_BLOCKING","description":"","name":"ping"}]}]}}
        """#
        #expect(try Self.configurationJSON(configuration) == expected)
    }

    @Test("without a thinking level the setup has no thinking config and declares every function blocking")
    func configurationWithoutThinking() throws {
        let tool = RealtimeToolDeclaration(wireName: "ping", description: "")
        let none = RealtimeSessionConfiguration(modelID: "gemini-live", instructions: "", tools: [tool])
        let blank = RealtimeSessionConfiguration(modelID: "gemini-live", instructions: "", tools: [tool], thinkingLevel: " ")

        // `gemini-4-live` takes a function without a behavior as non-blocking
        // and would close the turn before the tool result arrives.
        let expected = #"""
        {"setup":{"contextWindowCompression":{"slidingWindow":{}},"generationConfig":{"responseModalities":["AUDIO"]},\#
        "inputAudioTranscription":{},"model":"models/gemini-live","outputAudioTranscription":{},\#
        "realtimeInputConfig":{"automaticActivityDetection":{"prefixPaddingMs":120,"silenceDurationMs":700}},\#
        "sessionResumption":{},"tools":[{"functionDeclarations":[{"behavior":"BLOCKING","description":"","name":"ping"}]}]}}
        """#
        #expect(try Self.configurationJSON(none) == expected)
        #expect(try Self.configurationJSON(blank) == expected)
    }

    // MARK: - Schema reduction

    @Test("a type list becomes its first non-null type and nullable")
    func typeListBecomesNullable() throws {
        let schema = #"""
        {"type":"object","properties":{
        "a":{"type":["string","null"]},
        "b":{"type":["null","integer"],"minimum":1,"maximum":9},
        "c":{"type":["null"]},
        "d":{"type":"string","nullable":true}}}
        """#

        let expected = #"""
        {"properties":{"a":{"nullable":true,"type":"string"},\#
        "b":{"maximum":9,"minimum":1,"nullable":true,"type":"integer"},\#
        "c":{"nullable":true},"d":{"nullable":true,"type":"string"}},"type":"object"}
        """#
        #expect(try Self.reducedParameters(schema) == expected)
    }

    @Test("keywords outside the OpenAPI subset are dropped")
    func unsupportedKeywordsAreDropped() throws {
        let schema = #"""
        {"$schema":"http://json-schema.org/draft-07/schema#","type":"object","title":"T","additionalProperties":false,
        "allOf":[{"type":"object"}],"not":{"type":"string"},"default":{},"description":"Tool input.",
        "properties":{"a":{"type":"string","default":"x","pattern":"^a","minLength":1,"format":"uri",
        "description":"The address.","additionalProperties":true,"$ref":"#/x"}}}
        """#

        let expected = #"""
        {"description":"Tool input.","properties":{"a":{"description":"The address.","format":"uri","type":"string"}},\#
        "type":"object"}
        """#
        #expect(try Self.reducedParameters(schema) == expected)
    }

    @Test("an enum is kept only when every value is a string")
    func enumKeepsOnlyStrings() throws {
        let schema = #"""
        {"type":"object","properties":{
        "mode":{"type":"string","enum":["a","b"],"description":"Mode"},
        "level":{"type":"integer","enum":[1,2]},
        "mixed":{"type":"string","enum":["a",1]},
        "empty":{"type":"string","enum":[]}}}
        """#

        let expected = #"""
        {"properties":{"empty":{"type":"string"},"level":{"type":"integer"},"mixed":{"type":"string"},\#
        "mode":{"description":"Mode","enum":["a","b"],"type":"string"}},"type":"object"}
        """#
        #expect(try Self.reducedParameters(schema) == expected)
    }

    @Test("required keeps only the names that are properties")
    func requiredIsFiltered() throws {
        let filtered = #"""
        {"type":"object","properties":{"text":{"type":"string"},"count":{"type":"integer"}},
        "required":["text","ghost","count","text"]}
        """#
        let expected = #"""
        {"properties":{"count":{"type":"integer"},"text":{"type":"string"}},"required":["text","count"],"type":"object"}
        """#
        #expect(try Self.reducedParameters(filtered) == expected)

        let none = #"""
        {"type":"object","properties":{"text":{"type":"string"}},"required":["ghost"]}
        """#
        #expect(try Self.reducedParameters(none) == #"{"properties":{"text":{"type":"string"}},"type":"object"}"#)
    }

    @Test("a property named like a keyword stays a property")
    func propertiesNamedLikeKeywords() throws {
        let schema = #"""
        {"type":"object","properties":{"description":{"type":"string"},"type":{"type":"string"},
        "required":{"type":"boolean"}},"required":["type"]}
        """#

        let expected = #"""
        {"properties":{"description":{"type":"string"},"required":{"type":"boolean"},"type":{"type":"string"}},\#
        "required":["type"],"type":"object"}
        """#
        #expect(try Self.reducedParameters(schema) == expected)
    }

    @Test("parameters are omitted when no property is left", arguments: [
        nil,
        #"{"type":"object"}"#,
        #"{"type":"object","properties":{}}"#,
        #"{"type":"object","properties":{"a":true}}"#,
        #"{"type":"object","properties":null}"#,
        "[1]",
        #""object""#
    ] as [String?])
    func parametersAreOmitted(_ schema: String?) throws {
        #expect(try Self.reducedParameters(schema) == nil)
    }

    @Test("the reduction recurses into properties, items, and anyOf")
    func reductionRecurses() throws {
        let schema = #"""
        {"type":"object","additionalProperties":false,"properties":{
        "tags":{"type":"array","items":{"type":"string","pattern":"^a","enum":["x"]},"minItems":1,"maxItems":3,"uniqueItems":true},
        "target":{"anyOf":[{"type":"string","format":"uri"},
        {"type":"object","additionalProperties":true,"properties":{"id":{"type":"integer","default":0}},
        "required":["id","zzz"]},true]},
        "nested":{"type":"object","properties":{"deep":{"type":"array",
        "items":{"type":["number","null"],"not":{"type":"string"}}}}}}}
        """#

        let expected = #"""
        {"properties":{"nested":{"properties":{"deep":{"items":{"nullable":true,"type":"number"},"type":"array"}},\#
        "type":"object"},"tags":{"items":{"enum":["x"],"type":"string"},"maxItems":3,"minItems":1,"type":"array"},\#
        "target":{"anyOf":[{"format":"uri","type":"string"},\#
        {"properties":{"id":{"type":"integer"}},"required":["id"],"type":"object"}]}},"type":"object"}
        """#
        #expect(try Self.reducedParameters(schema) == expected)
    }

    // MARK: - Outgoing messages

    @Test("text input is a realtime input text")
    func textInput() throws {
        let messages = GeminiLiveDialect().textInput("Ciao \"Zen\"")

        #expect(messages.count == 1)
        let encoded = try messages.map(RealtimeWireJSON.encode)
        #expect(encoded == [#"{"realtimeInput":{"text":"Ciao \"Zen\""}}"#])
    }

    @Test("audio input is base64 PCM at 24 kHz")
    func audioInput() throws {
        let message = GeminiLiveDialect().audioInput(pcm16: Data([0, 1, 2, 255]))

        let expected = #"{"realtimeInput":{"audio":{"data":"AAEC/w==","mimeType":"audio/pcm;rate=24000"}}}"#
        #expect(try RealtimeWireJSON.encode(message) == expected)
    }

    @Test("audio input declares the configured sample rate")
    func audioInputSampleRate() throws {
        let direct = GeminiLiveDialect(sampleRate: 16_000).audioInput(pcm16: Data([0, 1]))
        let made = RealtimeDialects.make(.geminiLive, sampleRate: 16_000).audioInput(pcm16: Data([0, 1]))

        let expected = #"{"realtimeInput":{"audio":{"data":"AAE=","mimeType":"audio/pcm;rate=16000"}}}"#
        #expect(try RealtimeWireJSON.encode(direct) == expected)
        #expect(try RealtimeWireJSON.encode(made) == expected)
    }

    @Test("the audio stream ends with a realtime input flag")
    func audioStreamEnd() throws {
        let message = try #require(GeminiLiveDialect().audioStreamEnd())

        #expect(try RealtimeWireJSON.encode(message) == #"{"realtimeInput":{"audioStreamEnd":true}}"#)
    }

    @Test("a JSON tool output is sent as a structured result")
    func toolResultJSON() throws {
        let message = GeminiLiveDialect().toolResult(
            callID: "call-1",
            wireName: "fixture_echo",
            output: #"{"count":2,"items":["a","b/c"]}"#
        )

        let expected = #"""
        {"toolResponse":{"functionResponses":[{"id":"call-1","name":"fixture_echo",\#
        "response":{"result":{"count":2,"items":["a","b/c"]}}}]}}
        """#
        #expect(try RealtimeWireJSON.encode(message) == expected)
    }

    @Test("a text tool output is sent as a string result")
    func toolResultText() throws {
        let message = GeminiLiveDialect().toolResult(callID: "c", wireName: "w", output: "done")

        let expected = #"{"toolResponse":{"functionResponses":[{"id":"c","name":"w","response":{"result":"done"}}]}}"#
        #expect(try RealtimeWireJSON.encode(message) == expected)
    }

    @Test("a long text tool output is cut")
    func toolResultTruncatedText() throws {
        let output = "x" + String(repeating: "y", count: RealtimeWireJSON.maximumToolOutputCharacters + 500)

        let message = GeminiLiveDialect().toolResult(callID: "c", wireName: "w", output: output)

        let response = try #require(message["toolResponse"] as? [String: Any])
        let functionResponses = try #require(response["functionResponses"] as? [[String: Any]])
        let result = try #require((functionResponses.first?["response"] as? [String: Any])?["result"] as? String)
        #expect(result.count == RealtimeWireJSON.maximumToolOutputCharacters)
        #expect(result.hasPrefix("xyy"))
    }

    @Test("a long JSON tool output is cut to text as well")
    func toolResultTruncatedJSON() throws {
        let limit = RealtimeWireJSON.maximumToolOutputCharacters
        let output = #"{"text":"\#(String(repeating: "y", count: limit + 500))"}"#

        let message = GeminiLiveDialect().toolResult(callID: "c", wireName: "w", output: output)

        let response = try #require(message["toolResponse"] as? [String: Any])
        let functionResponses = try #require(response["functionResponses"] as? [[String: Any]])
        let result = try #require((functionResponses.first?["response"] as? [String: Any])?["result"] as? String)
        #expect(result == String(output.prefix(limit)))
    }

    // MARK: - Parsing: session

    @Test("setupComplete makes the session ready")
    func setupComplete() throws {
        #expect(try Self.parse(#"{"setupComplete":{}}"#) == [.ready])
    }

    @Test("a resumable update carries the new handle")
    func resumptionHandle() throws {
        let message = #"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"h-2"}}"#

        #expect(try Self.parse(message) == [.resumptionHandle("h-2")])
    }

    @Test("an update without a usable handle is ignored", arguments: [
        #"{"sessionResumptionUpdate":{"resumable":false,"newHandle":"h"}}"#,
        #"{"sessionResumptionUpdate":{"resumable":true,"newHandle":""}}"#,
        #"{"sessionResumptionUpdate":{"resumable":true}}"#,
        #"{"sessionResumptionUpdate":{"resumable":true,"newHandle":7}}"#,
        #"{"sessionResumptionUpdate":{"resumable":1,"newHandle":"h"}}"#,
        #"{"sessionResumptionUpdate":{"newHandle":"h"}}"#,
        #"{"sessionResumptionUpdate":{}}"#,
        #"{"sessionResumptionUpdate":null}"#
    ])
    func unusableResumptionUpdate(_ message: String) throws {
        #expect(try Self.parse(message) == [.ignored])
    }

    @Test("goAway announces the end of the connection")
    func goAway() throws {
        #expect(try Self.parse(#"{"goAway":{"timeLeft":"50s"}}"#) == [.goAway])
        #expect(try Self.parse(#"{"goAway":{}}"#) == [.goAway])
    }

    @Test("usage metadata and unknown keys have no effect", arguments: [
        "{}",
        #"{"usageMetadata":{"totalTokenCount":3}}"#,
        #"{"somethingNew":{"a":1}}"#,
        #"{"setupComplete":null}"#,
        #"{"serverContent":{"generationComplete":true}}"#,
        #"{"serverContent":{"turnComplete":false,"interrupted":false}}"#,
        #"{"serverContent":"text"}"#
    ])
    func ignoredMessages(_ message: String) throws {
        #expect(try Self.parse(message) == [.ignored])
    }

    // MARK: - Parsing: server content

    @Test("the first audio of a response starts it, later audio does not")
    func responseStartsOncePerResponse() throws {
        var parser = GeminiLiveDialect().makeParser()

        let first = try parser.parse(Self.audioMessage([1, 2, 3]))
        let second = try parser.parse(Self.audioMessage([4, 5]))
        let done = try parser.parse(#"{"serverContent":{"turnComplete":true}}"#)
        let next = try parser.parse(Self.audioMessage([6]))

        #expect(first == [.responseStarted, .audio(Data([1, 2, 3]))])
        #expect(second == [.audio(Data([4, 5]))])
        #expect(done == [.turnComplete])
        #expect(next == [.responseStarted, .audio(Data([6]))])
    }

    @Test("every audio part of a message is an audio event and text parts are ignored")
    func audioParts() throws {
        let one = Data([1]).base64EncodedString()
        let two = Data([2, 2]).base64EncodedString()
        let message = #"""
        {"serverContent":{"modelTurn":{"role":"model","parts":[{"text":"hello"},\#
        {"inlineData":{"data":"\#(one)","mimeType":"audio/pcm;rate=24000"}},{"inlineData":{"mimeType":"x"}},\#
        {"inlineData":{"data":"\#(two)"}}]}}}
        """#

        #expect(try Self.parse(message) == [.responseStarted, .audio(Data([1])), .audio(Data([2, 2]))])
        #expect(try Self.parse(#"{"serverContent":{"modelTurn":{"parts":[{"text":"hello"}]}}}"#) == [.ignored])
        #expect(try Self.parse(#"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"data":""}}]}}}"#) == [.ignored])
    }

    @Test("audio that is not base64 is an invalid event")
    func invalidBase64() {
        let message = #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"data":"!!not base64!!"}}]}}}"#

        #expect(Self.thrownFailure(message)?.cause == .invalidEvent)
    }

    @Test("the user's speech is transcribed without starting a response")
    func inputTranscription() throws {
        var parser = GeminiLiveDialect().makeParser()

        let first = try parser.parse(#"{"serverContent":{"inputTranscription":{"text":"ciao"}}}"#)
        let audio = try parser.parse(Self.audioMessage([1]))

        #expect(first == [.inputTranscription("ciao")])
        #expect(audio == [.responseStarted, .audio(Data([1]))])
    }

    @Test("the first output transcription starts the response")
    func outputTranscription() throws {
        var parser = GeminiLiveDialect().makeParser()

        let first = try parser.parse(#"{"serverContent":{"outputTranscription":{"text":"Hi"}}}"#)
        let second = try parser.parse(#"{"serverContent":{"outputTranscription":{"text":" there"}}}"#)
        let audio = try parser.parse(Self.audioMessage([1]))

        #expect(first == [.responseStarted, .outputTranscription("Hi")])
        #expect(second == [.outputTranscription(" there")])
        #expect(audio == [.audio(Data([1]))])
    }

    @Test("empty transcriptions are ignored", arguments: [
        #"{"serverContent":{"inputTranscription":{"text":""}}}"#,
        #"{"serverContent":{"outputTranscription":{"text":""}}}"#,
        #"{"serverContent":{"outputTranscription":{}}}"#,
        #"{"serverContent":{"outputTranscription":{"text":3}}}"#
    ])
    func emptyTranscription(_ message: String) throws {
        #expect(try Self.parse(message) == [.ignored])
    }

    @Test("an interruption ends the response in progress")
    func interruption() throws {
        var parser = GeminiLiveDialect().makeParser()

        let first = try parser.parse(Self.audioMessage([1]))
        let interrupted = try parser.parse(#"{"serverContent":{"interrupted":true}}"#)
        let next = try parser.parse(Self.audioMessage([2]))
        let idle = try Self.parse(#"{"serverContent":{"interrupted":true}}"#)

        #expect(first == [.responseStarted, .audio(Data([1]))])
        #expect(interrupted == [.interrupted])
        #expect(next == [.responseStarted, .audio(Data([2]))])
        #expect(idle == [.interrupted])
    }

    @Test("one server content message yields its events in order")
    func serverContentOrder() throws {
        var parser = GeminiLiveDialect().makeParser()
        let data = Data([9, 8]).base64EncodedString()
        let message = #"""
        {"serverContent":{"turnComplete":true,"interrupted":true,"outputTranscription":{"text":"out"},\#
        "inputTranscription":{"text":"in"},"modelTurn":{"parts":[{"inlineData":{"data":"\#(data)"}}]}}}
        """#

        let events = try parser.parse(message)
        let next = try parser.parse(Self.audioMessage([1]))

        #expect(events == [
            .responseStarted,
            .inputTranscription("in"),
            .audio(Data([9, 8])),
            .outputTranscription("out"),
            .interrupted,
            .turnComplete
        ])
        #expect(next == [.responseStarted, .audio(Data([1]))])
    }

    // MARK: - Parsing: thinking

    @Test("turnComplete ends only an utterance while the interaction is in progress", arguments: [
        (#"{"serverContent":{"turnComplete":true,"interactionStatus":"IN_PROGRESS"}}"#, RealtimeServerEvent.utteranceComplete),
        (#"{"serverContent":{"turnComplete":true,"interactionStatus":"IDLE"}}"#, RealtimeServerEvent.turnComplete),
        (#"{"serverContent":{"turnComplete":true}}"#, RealtimeServerEvent.turnComplete),
        (#"{"serverContent":{"turnComplete":true,"interactionStatus":"SOMETHING_NEW"}}"#, RealtimeServerEvent.turnComplete),
        (#"{"serverContent":{"turnComplete":true,"interactionStatus":7}}"#, RealtimeServerEvent.turnComplete)
    ])
    func interactionStatus(_ message: String, _ expected: RealtimeServerEvent) throws {
        #expect(try Self.parse(message) == [expected])
    }

    @Test("an interaction status without turnComplete is ignored", arguments: [
        #"{"serverContent":{"interactionStatus":"IN_PROGRESS"}}"#,
        #"{"serverContent":{"interactionStatus":"IDLE"}}"#,
        #"{"serverContent":{"turnComplete":false,"interactionStatus":"IDLE"}}"#
    ])
    func interactionStatusAlone(_ message: String) throws {
        #expect(try Self.parse(message) == [.ignored])
    }

    @Test("the end of an utterance ends the response, so the next utterance starts one")
    func utteranceEndsTheResponse() throws {
        var parser = GeminiLiveDialect().makeParser()

        let first = try parser.parse(Self.audioMessage([1]))
        let utterance = try parser.parse(#"{"serverContent":{"turnComplete":true,"interactionStatus":"IN_PROGRESS"}}"#)
        let next = try parser.parse(Self.audioMessage([2]))
        let idle = try parser.parse(#"{"serverContent":{"turnComplete":true,"interactionStatus":"IDLE"}}"#)

        #expect(first == [.responseStarted, .audio(Data([1]))])
        #expect(utterance == [.utteranceComplete])
        #expect(next == [.responseStarted, .audio(Data([2]))])
        #expect(idle == [.turnComplete])
    }

    @Test("reasoning parts are thoughts in their order, other text parts are ignored")
    func thoughtParts() throws {
        let audio = Data([1]).base64EncodedString()
        let message = #"""
        {"serverContent":{"modelTurn":{"parts":[{"text":"First, ","thought":true},{"text":"plain text"},\#
        {"inlineData":{"data":"\#(audio)"}},{"text":"then.","thought":true},{"text":"","thought":true},\#
        {"text":"not a thought","thought":false},{"thought":true}]},"outputTranscription":{"text":"Hi"}}}
        """#

        #expect(try Self.parse(message) == [
            .responseStarted, .thought("First, "), .thought("then."), .audio(Data([1])), .outputTranscription("Hi")
        ])
        #expect(try Self.parse(#"{"serverContent":{"modelTurn":{"parts":[{"text":"hi","thought":false}]}}}"#) == [.ignored])
        #expect(try Self.parse(#"{"serverContent":{"modelTurn":{"parts":[{"text":"","thought":true}]}}}"#) == [.ignored])
    }

    @Test("a reasoning part alone starts the response")
    func thoughtStartsTheResponse() throws {
        var parser = GeminiLiveDialect().makeParser()

        let first = try parser.parse(#"{"serverContent":{"modelTurn":{"parts":[{"text":"Hmm","thought":true}]}}}"#)
        let second = try parser.parse(#"{"serverContent":{"modelTurn":{"parts":[{"text":" right","thought":true}]}}}"#)

        #expect(first == [.responseStarted, .thought("Hmm")])
        #expect(second == [.thought(" right")])
    }

    @Test("a thinking server content message yields its events in order")
    func thinkingServerContentOrder() throws {
        let data = Data([9, 8]).base64EncodedString()
        let message = #"""
        {"serverContent":{"interactionStatus":"IN_PROGRESS","turnComplete":true,"interrupted":true,\#
        "outputTranscription":{"text":"out"},"inputTranscription":{"text":"in"},\#
        "modelTurn":{"parts":[{"inlineData":{"data":"\#(data)"}},{"text":"why","thought":true}]}}}
        """#

        #expect(try Self.parse(message) == [
            .responseStarted,
            .inputTranscription("in"),
            .thought("why"),
            .audio(Data([9, 8])),
            .outputTranscription("out"),
            .interrupted,
            .utteranceComplete
        ])
    }

    // MARK: - Parsing: tools and activity

    @Test("tool calls start the response and drop calls without an ID or a name")
    func toolCalls() throws {
        var parser = GeminiLiveDialect().makeParser()
        let message = #"""
        {"toolCall":{"functionCalls":[{"id":"c1","name":"fixture_echo","args":{"text":"hi","n":2,"ok":true}},
        {"id":"c2","name":"noargs"},{"id":"c3","name":"nullargs","args":null},{"name":"noid"},{"id":"c4"},
        {"id":"","name":"emptyid"},{"id":"c5","name":"bad","args":[1]}]}}
        """#

        let events = try parser.parse(message)
        let again = try parser.parse(#"{"toolCall":{"functionCalls":[{"id":"c6","name":"later"}]}}"#)

        #expect(events == [
            .responseStarted,
            .toolCalls([
                RealtimeToolCall(
                    id: "c1",
                    wireName: "fixture_echo",
                    arguments: ["text": .string("hi"), "n": .number(2), "ok": .bool(true)]
                ),
                RealtimeToolCall(id: "c2", wireName: "noargs", arguments: [:]),
                RealtimeToolCall(id: "c3", wireName: "nullargs", arguments: [:]),
                RealtimeToolCall(id: "c5", wireName: "bad", arguments: [:], argumentsAreValid: false)
            ])
        ])
        #expect(again == [.toolCalls([RealtimeToolCall(id: "c6", wireName: "later", arguments: [:])])])
    }

    @Test("tool calls that are all unusable are ignored", arguments: [
        #"{"toolCall":{"functionCalls":[]}}"#,
        #"{"toolCall":{"functionCalls":[{"name":"noid"},{"id":"c"}]}}"#,
        #"{"toolCall":{}}"#
    ])
    func unusableToolCalls(_ message: String) throws {
        #expect(try Self.parse(message) == [.ignored])
    }

    @Test("a tool call cancellation lists the call IDs")
    func toolCallCancellation() throws {
        #expect(
            try Self.parse(#"{"toolCallCancellation":{"ids":["c1","c2"]}}"#) == [.toolCallCancellation(["c1", "c2"])]
        )
        #expect(try Self.parse(#"{"toolCallCancellation":{"ids":[]}}"#) == [.ignored])
        #expect(try Self.parse(#"{"toolCallCancellation":{}}"#) == [.ignored])
    }

    @Test("only the start of voice activity is reported")
    func voiceActivity() throws {
        // The wire names the signal `type`; the SDK name is accepted too.
        #expect(try Self.parse(#"{"voiceActivity":{"type":"ACTIVITY_START","audioOffset":"1.2s"}}"#) == [.userSpeechStarted])
        #expect(try Self.parse(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#) == [.ignored])
        #expect(try Self.parse(#"{"voiceActivity":{"voiceActivityType":"ACTIVITY_START"}}"#) == [.userSpeechStarted])
        #expect(try Self.parse(#"{"voiceActivity":{"voiceActivityType":"ACTIVITY_END"}}"#) == [.ignored])
        #expect(try Self.parse(#"{"voiceActivity":{}}"#) == [.ignored])
    }

    @Test("a message with several keys yields all its events in order")
    func severalKeysInOneMessage() throws {
        let session = #"""
        {"usageMetadata":{"totalTokenCount":3},"goAway":{"timeLeft":"5s"},"setupComplete":{},
        "sessionResumptionUpdate":{"resumable":true,"newHandle":"h"}}
        """#
        #expect(try Self.parse(session) == [.ready, .resumptionHandle("h"), .goAway])

        var parser = GeminiLiveDialect().makeParser()
        let data = Data([7]).base64EncodedString()
        let mixed = #"""
        {"voiceActivity":{"type":"ACTIVITY_START"},"toolCallCancellation":{"ids":["old"]},
        "toolCall":{"functionCalls":[{"id":"c1","name":"w","args":{}}]},
        "serverContent":{"modelTurn":{"parts":[{"inlineData":{"data":"\#(data)"}}]}}}
        """#
        let events = try parser.parse(mixed)
        #expect(events == [
            .responseStarted,
            .audio(Data([7])),
            .toolCalls([RealtimeToolCall(id: "c1", wireName: "w", arguments: [:])]),
            .toolCallCancellation(["old"]),
            .userSpeechStarted
        ])
    }

    @Test("each connection parser keeps its own response state")
    func parsersAreIndependent() throws {
        let dialect = GeminiLiveDialect()
        var first = dialect.makeParser()
        var second = dialect.makeParser()

        let firstAudio = try first.parse(Self.audioMessage([1]))
        let secondAudio = try second.parse(Self.audioMessage([1]))
        let firstAgain = try first.parse(Self.audioMessage([1]))

        #expect(firstAudio == [.responseStarted, .audio(Data([1]))])
        #expect(secondAudio == [.responseStarted, .audio(Data([1]))])
        #expect(firstAgain == [.audio(Data([1]))])
    }

    // MARK: - Parsing: failures

    struct FailureCase: CustomTestStringConvertible, Sendable {
        let status: String?
        let code: String?
        let expected: RealtimeFailure

        var testDescription: String { "\(status ?? "no status") / \(code ?? "no code")" }

        var message: String {
            var fields = [#""message":"Quota exceeded for key AIzaSyFAKE at https://secret.example/v1""#]
            if let status {
                fields.append(#""status":\#(status)"#)
            }
            if let code {
                fields.append(#""code":\#(code)"#)
            }
            return #"{"error":{\#(fields.joined(separator: ","))}}"#
        }
    }

    static let failureCases: [FailureCase] = [
        FailureCase(
            status: #""UNAUTHENTICATED""#,
            code: "401",
            expected: RealtimeFailure(.authRejected, providerCode: 401, providerStatus: "UNAUTHENTICATED")
        ),
        FailureCase(
            status: #""PERMISSION_DENIED""#,
            code: "403",
            expected: RealtimeFailure(.accessDenied, providerCode: 403, providerStatus: "PERMISSION_DENIED")
        ),
        FailureCase(
            status: #""RESOURCE_EXHAUSTED""#,
            code: "429",
            expected: RealtimeFailure(.rateLimited, providerCode: 429, providerStatus: "RESOURCE_EXHAUSTED")
        ),
        FailureCase(
            status: #""RESOURCE_EXHAUSTED""#,
            code: "403",
            expected: RealtimeFailure(.quota, providerCode: 403, providerStatus: "RESOURCE_EXHAUSTED")
        ),
        FailureCase(
            status: #""RESOURCE_EXHAUSTED""#,
            code: nil,
            expected: RealtimeFailure(.quota, providerStatus: "RESOURCE_EXHAUSTED")
        ),
        FailureCase(
            status: #""NOT_FOUND""#,
            code: "404",
            expected: RealtimeFailure(.modelUnavailable, providerCode: 404, providerStatus: "NOT_FOUND")
        ),
        FailureCase(
            status: #""DEADLINE_EXCEEDED""#,
            code: "504",
            expected: RealtimeFailure(.timeout, providerCode: 504, providerStatus: "DEADLINE_EXCEEDED")
        ),
        FailureCase(
            status: #""UNAVAILABLE""#,
            code: "503",
            expected: RealtimeFailure(.serverError, providerCode: 503, providerStatus: "UNAVAILABLE")
        ),
        FailureCase(
            status: #""INTERNAL""#,
            code: "500",
            expected: RealtimeFailure(.serverError, providerCode: 500, providerStatus: "INTERNAL")
        ),
        FailureCase(
            status: #""INVALID_ARGUMENT""#,
            code: "400",
            expected: RealtimeFailure(.providerError, providerCode: 400, providerStatus: "INVALID_ARGUMENT")
        ),
        FailureCase(
            status: #""FAILED_PRECONDITION""#,
            code: "400",
            expected: RealtimeFailure(.providerError, providerCode: 400, providerStatus: "FAILED_PRECONDITION")
        ),
        FailureCase(
            status: #""SOMETHING_ELSE""#,
            code: "418",
            expected: RealtimeFailure(.providerError, providerCode: 418, providerStatus: "unknown")
        ),
        FailureCase(
            status: nil,
            code: "400",
            expected: RealtimeFailure(.providerError, providerCode: 400, providerStatus: "missing")
        ),
        FailureCase(
            status: "null",
            code: nil,
            expected: RealtimeFailure(.providerError, providerStatus: "missing")
        ),
        FailureCase(
            status: "5",
            code: "400",
            expected: RealtimeFailure(.providerError, providerCode: 400, providerStatus: "malformed")
        ),
        FailureCase(
            status: #""UNAVAILABLE""#,
            code: #""503""#,
            expected: RealtimeFailure(.serverError, providerStatus: "UNAVAILABLE")
        ),
        FailureCase(
            status: #""UNAVAILABLE""#,
            code: "503.5",
            expected: RealtimeFailure(.serverError, providerStatus: "UNAVAILABLE")
        )
    ]

    @Test("an error maps to an allowlisted failure without the provider text", arguments: failureCases)
    func providerErrors(_ failureCase: FailureCase) throws {
        let events = try Self.parse(failureCase.message)

        #expect(events == [.failure(failureCase.expected)])
        guard case let .failure(failure)? = events.first else {
            Issue.record("Expected a failure event.")
            return
        }
        let visible = [String(describing: failure), failure.errorDescription ?? ""].joined(separator: " ")
        #expect(!visible.contains("AIzaSyFAKE"))
        #expect(!visible.contains("secret.example"))
        #expect(!visible.contains("Quota exceeded"))
    }

    @Test("an error that is not an object is a malformed provider error")
    func malformedError() throws {
        #expect(
            try Self.parse(#"{"error":"boom"}"#)
                == [.failure(RealtimeFailure(.providerError, providerStatus: "malformed"))]
        )
        #expect(try Self.parse(#"{"error":null}"#) == [.ignored])
    }

    @Test("an error follows the other events of its message")
    func errorAfterOtherEvents() throws {
        let message = #"{"error":{"status":"INTERNAL","code":500},"goAway":{}}"#

        #expect(
            try Self.parse(message) == [
                .goAway,
                .failure(RealtimeFailure(.serverError, providerCode: 500, providerStatus: "INTERNAL"))
            ]
        )
    }

    // MARK: - Parsing: invalid messages

    @Test("a message that is not a JSON object is an invalid event", arguments: [
        "", "not json", "{", #"{"setupComplete":"#, "[1]", "null", "42", #""text""#, "true"
    ])
    func invalidMessages(_ text: String) {
        #expect(Self.thrownFailure(text)?.cause == .invalidEvent)
    }
}
