//
//  GeminiLiveDialect.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The Gemini Live (BidiGenerateContent) wire protocol: the `setup` message,
//  the realtime input and tool response messages, and the parser that turns
//  the server messages into provider-neutral events. The server owns turn
//  detection, so the client never asks for a response, and a session outlives
//  a socket through a resumption handle.
//

import Foundation
import ToolCore

/// The Gemini Live dialect. It is stateless: the per-connection state lives in
/// the parser.
package struct GeminiLiveDialect: RealtimeDialect {
    /// The MIME type of the PCM16 microphone audio sent to the server, at the
    /// configured sample rate.
    private let inputAudioMIMEType: String

    package init(sampleRate: Int = 24_000) {
        inputAudioMIMEType = "audio/pcm;rate=\(sampleRate)"
    }

    package var sendsConfigurationFirst: Bool { true }
    package var connectionLifetime: Duration? { .seconds(600) }
    package var supportsResumption: Bool { true }
    package var continuesAfterToolResults: Bool { false }

    /// `setup.generationConfig.thinkingConfig.thinkingLevel`: MINIMAL, the
    /// fast mode, is the default and is never sent; the Live API has no level
    /// above HIGH.
    package func thinkingLevel(for selection: AgentThinkingSelection?) -> String? {
        switch selection {
        case nil, .off?, .enabled?, .minimal?:
            nil
        case .low?:
            "LOW"
        case .medium?:
            "MEDIUM"
        case .high?, .xhigh?, .max?, .ultra?:
            "HIGH"
        }
    }

    // MARK: - Messages

    package func configurationMessage(_ configuration: RealtimeSessionConfiguration) -> [String: Any] {
        var generationConfig: [String: Any] = ["responseModalities": ["AUDIO"]]
        if let voice = configuration.voice?.nilIfBlank {
            let prebuiltVoice: [String: Any] = ["voiceName": voice]
            generationConfig["speechConfig"] = ["voiceConfig": ["prebuiltVoiceConfig": prebuiltVoice]]
        }
        // From LOW up the model reasons in the background while it speaks:
        // its reasoning summaries are asked for, and only non-blocking
        // functions are accepted.
        let thinkingLevel = configuration.thinkingLevel?.nilIfBlank
        if let thinkingLevel {
            let thinkingConfig: [String: Any] = ["thinkingLevel": thinkingLevel, "includeThoughts": true]
            generationConfig["thinkingConfig"] = thinkingConfig
        }

        var automaticActivityDetection: [String: Any] = [
            "endOfSpeechSensitivity": "END_SENSITIVITY_LOW",
            "prefixPaddingMs": 120
        ]
        if let silence = configuration.silenceDurationMilliseconds {
            automaticActivityDetection["silenceDurationMs"] = silence
        }
        var resumption: [String: Any] = [:]
        if let handle = configuration.resumptionHandle?.nilIfBlank {
            resumption["handle"] = handle
        }

        var setup: [String: Any] = [
            "model": Self.modelName(configuration.modelID),
            "generationConfig": generationConfig,
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            // Automatic server VAD: a low end-of-speech sensitivity and the silence window
            // (1 s unless the model's settings choose another) keep the model from
            // answering during pauses in the middle of a sentence.
            "realtimeInputConfig": ["automaticActivityDetection": automaticActivityDetection],
            "sessionResumption": resumption,
            // Without compression an audio-only session ends after 15 minutes.
            "contextWindowCompression": ["slidingWindow": [String: Any]()]
        ]
        if configuration.instructions.nilIfBlank != nil {
            setup["systemInstruction"] = ["parts": [["text": configuration.instructions]]]
        }
        if !configuration.tools.isEmpty {
            // In the fast mode the client waits for each tool result before the
            // turn goes on, so every function is declared blocking: on
            // `gemini-4-live` a function without a behavior is non-blocking,
            // and the model would close the turn before receiving the result.
            let nonBlocking = thinkingLevel != nil
            let declarations = configuration.tools.map { Self.declaration($0, nonBlocking: nonBlocking) }
            setup["tools"] = [["functionDeclarations": declarations]]
        }
        return ["setup": setup]
    }

    package func makeParser() -> any RealtimeEventParser {
        GeminiLiveEventParser()
    }

    package func textInput(_ text: String) -> [[String: Any]] {
        [["realtimeInput": ["text": text]]]
    }

    package func audioInput(pcm16: Data) -> [String: Any] {
        let audio: [String: Any] = [
            "data": pcm16.base64EncodedString(),
            "mimeType": inputAudioMIMEType
        ]
        return ["realtimeInput": ["audio": audio]]
    }

    package func audioStreamEnd() -> [String: Any]? {
        ["realtimeInput": ["audioStreamEnd": true]]
    }

    package func toolResult(callID: String, wireName: String, output: String) -> [String: Any] {
        // Tool results are JSON text locally: forward them as a structured value so the
        // model can read the fields. Non-JSON payloads stay truncated text.
        let response: [String: Any] = ["result": RealtimeWireJSON.toolOutputValue(output)]
        let functionResponse: [String: Any] = ["id": callID, "name": wireName, "response": response]
        return ["toolResponse": ["functionResponses": [functionResponse]]]
    }

    package func continuation() -> [String: Any]? {
        nil
    }

    package func cancelResponse() -> [String: Any]? {
        nil
    }

    /// The server keeps only what it already sent when the user interrupts,
    /// and has no message to cut an answer further.
    package func truncation(_ item: RealtimeAudioItem, audioEndMilliseconds: Int) -> [String: Any]? {
        nil
    }

    /// A frame is one image of the realtime video stream, which the server
    /// takes at one frame per second at most; it keeps no item to remove, so
    /// the item IDs are ignored and there is no removal message. The guidance
    /// is in the instructions of the connection or in the result of the tool.
    package func screenFrameMessages(
        jpeg: Data,
        guidance: String,
        itemID: String,
        replacing previousItemID: String?
    ) -> [[String: Any]] {
        guard !jpeg.isEmpty else {
            return []
        }
        let video: [String: Any] = [
            "data": jpeg.base64EncodedString(),
            "mimeType": Self.screenFrameMIMEType
        ]
        return [["realtimeInput": ["video": video]]]
    }

    private static let screenFrameMIMEType = "image/jpeg"

    // MARK: - Configuration helpers

    /// The model resource name: the configured ID with the `models/` prefix,
    /// which is not doubled when the ID already has it.
    private static func modelName(_ modelID: String) -> String {
        let id = modelID.nilIfBlank ?? ""
        return id.hasPrefix("models/") ? id : "models/\(id)"
    }

    /// A function declaration. `nonBlocking` marks it `NON_BLOCKING`, the
    /// only behavior a session that thinks accepts; otherwise it is marked
    /// `BLOCKING`, which the fast mode accepts and which the Live API does not
    /// assume for every model.
    private static func declaration(_ tool: RealtimeToolDeclaration, nonBlocking: Bool) -> [String: Any] {
        var declaration: [String: Any] = ["name": tool.wireName, "description": tool.description]
        // The Live API rejects an object without properties, so a tool with no
        // parameter left is declared without `parameters`.
        if let schema = tool.parameters.flatMap(reducedSchema), schema["properties"] != nil {
            declaration["parameters"] = schema.mapValues(\.jsonObject)
        }
        declaration["behavior"] = nonBlocking ? "NON_BLOCKING" : "BLOCKING"
        return declaration
    }

    /// The Live API accepts a narrower OpenAPI subset than the local tool
    /// contract: `additionalProperties`, `allOf`, `not`, `$schema`, `default`
    /// and the like are dropped. Local argument validation stays
    /// authoritative. Returns `nil` for a schema that is not an object.
    private static func reducedSchema(_ schema: JSONValue) -> [String: JSONValue]? {
        guard case let .object(object) = schema else {
            return nil
        }
        var result: [String: JSONValue] = [:]

        // A type list becomes its first type other than `null`, plus `nullable`.
        var typeNames: [String] = []
        switch object["type"] {
        case let .string(name)?:
            typeNames = [name]
        case let .array(names)?:
            typeNames = names.compactMap(\.stringValue)
        default:
            break
        }
        if let type = typeNames.first(where: { $0 != "null" }) {
            result["type"] = .string(type)
        }
        var nullable = object["nullable"]?.boolValue
        if typeNames.contains("null") {
            nullable = true
        }
        if let nullable {
            result["nullable"] = .bool(nullable)
        }

        for key in ["description", "format"] {
            if let text = object[key]?.stringValue {
                result[key] = .string(text)
            }
        }
        for key in ["minimum", "maximum", "minItems", "maxItems"] {
            if let number = object[key]?.numberValue {
                result[key] = .number(number)
            }
        }
        if case let .array(values)? = object["enum"], !values.isEmpty, values.allSatisfy({ $0.stringValue != nil }) {
            result["enum"] = .array(values)
        }

        if case let .object(properties)? = object["properties"] {
            let reduced = properties.compactMapValues { reducedSchema($0).map(JSONValue.object) }
            if !reduced.isEmpty {
                result["properties"] = .object(reduced)
            }
        }
        if case let .array(names)? = object["required"], case let .object(properties)? = result["properties"] {
            var seen = Set<String>()
            let required = names.compactMap(\.stringValue).filter { properties[$0] != nil && seen.insert($0).inserted }
            if !required.isEmpty {
                result["required"] = .array(required.map(JSONValue.string))
            }
        }
        if let items = object["items"].flatMap(reducedSchema) {
            result["items"] = .object(items)
        }
        if case let .array(options)? = object["anyOf"] {
            let reduced = options.compactMap(reducedSchema)
            if !reduced.isEmpty {
                result["anyOf"] = .array(reduced.map(JSONValue.object))
            }
        }
        return result
    }
}

// MARK: - Parser

/// Parses the server messages of one Gemini Live connection. Its only state is
/// whether a response is in progress, which decides when `responseStarted` is
/// emitted.
private struct GeminiLiveEventParser: RealtimeEventParser {
    /// The `error.status` tokens that reach a failure; any other token is
    /// reported as `unknown`.
    private static let allowedStatuses: Set<String> = [
        "INVALID_ARGUMENT", "FAILED_PRECONDITION", "PERMISSION_DENIED", "UNAUTHENTICATED",
        "RESOURCE_EXHAUSTED", "NOT_FOUND", "DEADLINE_EXCEEDED", "UNAVAILABLE", "INTERNAL"
    ]

    private var responding = false

    mutating func parse(_ text: String) throws -> [RealtimeServerEvent] {
        guard case let .object(message)? = RealtimeWireJSON.decodeValue(text) else {
            throw RealtimeFailure(.invalidEvent)
        }
        var events: [RealtimeServerEvent] = []

        if Self.isPresent(message["setupComplete"]) {
            events.append(.ready)
        }
        if case let .object(update)? = message["sessionResumptionUpdate"],
           update["resumable"] == .bool(true),
           let handle = update["newHandle"]?.stringValue,
           !handle.isEmpty {
            events.append(.resumptionHandle(handle))
        }
        if Self.isPresent(message["goAway"]) {
            events.append(.goAway)
        }
        if case let .object(content)? = message["serverContent"] {
            try appendServerContent(content, to: &events)
        }
        if case let .object(toolCall)? = message["toolCall"], case let .array(rawCalls)? = toolCall["functionCalls"] {
            let calls = rawCalls.compactMap(Self.toolCall)
            if !calls.isEmpty {
                startResponseIfNeeded(&events)
                events.append(.toolCalls(calls))
            }
        }
        if case let .object(cancellation)? = message["toolCallCancellation"],
           case let .array(rawIDs)? = cancellation["ids"] {
            let ids = rawIDs.compactMap(\.stringValue).filter { !$0.isEmpty }
            if !ids.isEmpty {
                events.append(.toolCallCancellation(ids))
            }
        }
        // The wire names the signal `type`; the SDKs expose it as
        // `voiceActivityType`, accepted as well.
        if case let .object(activity)? = message["voiceActivity"],
           (activity["type"] ?? activity["voiceActivityType"])?.stringValue == "ACTIVITY_START" {
            events.append(.userSpeechStarted)
        }
        if let error = message["error"], error != .null {
            events.append(.failure(Self.failure(error)))
        }

        // `usageMetadata` and unknown keys have no effect on the session.
        return events.isEmpty ? [.ignored] : events
    }

    // MARK: - Server content

    /// The events of a `serverContent` message, in order: the start of the
    /// response, the user transcription, the reasoning summaries, audio, the
    /// output transcription, then the end of the utterance or of the turn.
    private mutating func appendServerContent(
        _ content: [String: JSONValue],
        to events: inout [RealtimeServerEvent]
    ) throws {
        var thoughts: [String] = []
        var chunks: [Data] = []
        if case let .object(modelTurn)? = content["modelTurn"], case let .array(parts)? = modelTurn["parts"] {
            for part in parts {
                guard case let .object(fields) = part else {
                    continue
                }
                // A reasoning summary is a text part marked as a thought.
                if fields["thought"] == .bool(true), let text = fields["text"]?.stringValue, !text.isEmpty {
                    thoughts.append(text)
                    continue
                }
                // Other text parts carry no audio and are ignored.
                guard case let .object(inlineData)? = fields["inlineData"],
                      case let .string(encoded)? = inlineData["data"] else {
                    continue
                }
                guard let data = Data(base64Encoded: encoded) else {
                    throw RealtimeFailure(.invalidEvent)
                }
                if !data.isEmpty {
                    chunks.append(data)
                }
            }
        }
        let inputText = Self.transcription(content["inputTranscription"])
        let outputText = Self.transcription(content["outputTranscription"])

        if !thoughts.isEmpty || !chunks.isEmpty || outputText != nil {
            startResponseIfNeeded(&events)
        }
        if let inputText {
            events.append(.inputTranscription(inputText))
        }
        events += thoughts.map(RealtimeServerEvent.thought)
        events += chunks.map(RealtimeServerEvent.audio)
        if let outputText {
            events.append(.outputTranscription(outputText))
        }
        if content["interrupted"] == .bool(true) {
            events.append(.interrupted)
            responding = false
        }
        // A thinking model ends each utterance with `turnComplete`; the
        // interaction status, sent with it, says whether it goes on.
        if content["turnComplete"] == .bool(true) {
            let continues = content["interactionStatus"]?.stringValue == "IN_PROGRESS"
            events.append(continues ? .utteranceComplete : .turnComplete)
            responding = false
        }
    }

    private mutating func startResponseIfNeeded(_ events: inout [RealtimeServerEvent]) {
        guard !responding else {
            return
        }
        responding = true
        events.append(.responseStarted)
    }

    /// The non-empty text of a transcription object.
    private static func transcription(_ value: JSONValue?) -> String? {
        guard case let .object(fields)? = value,
              let text = fields["text"]?.stringValue,
              !text.isEmpty else {
            return nil
        }
        return text
    }

    // MARK: - Tool calls

    /// A function call, or `nil` when it has no ID or name. Missing arguments
    /// mean no arguments; arguments that are not an object make the call
    /// invalid so that it is answered with an arguments error.
    private static func toolCall(_ value: JSONValue) -> RealtimeToolCall? {
        guard case let .object(call) = value,
              let id = call["id"]?.stringValue, !id.isEmpty,
              let name = call["name"]?.stringValue, !name.isEmpty else {
            return nil
        }
        switch call["args"] {
        case nil, .null?:
            return RealtimeToolCall(id: id, wireName: name, arguments: [:])
        case let .object(arguments)?:
            return RealtimeToolCall(id: id, wireName: name, arguments: arguments)
        default:
            return RealtimeToolCall(id: id, wireName: name, arguments: [:], argumentsAreValid: false)
        }
    }

    // MARK: - Failures

    /// The failure of an `error` message. Only the numeric code and an
    /// allowlisted status token are kept: the provider's message never is.
    private static func failure(_ error: JSONValue) -> RealtimeFailure {
        guard case let .object(fields) = error else {
            return RealtimeFailure(.providerError, providerStatus: "malformed")
        }
        var code: Int?
        if case let .number(value)? = fields["code"] {
            code = Int(exactly: value)
        }
        let status: String
        switch fields["status"] {
        case nil, .null?:
            status = "missing"
        case let .string(token)?:
            status = allowedStatuses.contains(token) ? token : "unknown"
        default:
            status = "malformed"
        }
        let cause: RealtimeFailure.Cause
        switch status {
        case "UNAUTHENTICATED":
            cause = .authRejected
        case "PERMISSION_DENIED":
            cause = .accessDenied
        case "RESOURCE_EXHAUSTED":
            cause = code == 429 ? .rateLimited : .quota
        case "NOT_FOUND":
            cause = .modelUnavailable
        case "DEADLINE_EXCEEDED":
            cause = .timeout
        case "UNAVAILABLE", "INTERNAL":
            cause = .serverError
        default:
            cause = .providerError
        }
        return RealtimeFailure(cause, providerCode: code, providerStatus: status)
    }

    // MARK: - Helpers

    /// Whether a top-level key carries a value (a JSON `null` does not).
    private static func isPresent(_ value: JSONValue?) -> Bool {
        guard let value else {
            return false
        }
        return value != .null
    }
}
