//
//  RealtimeDialect.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The common contract of the live (realtime) voice dialects: the session
//  configuration, the tool declaration and call models, the provider-neutral
//  server events, the per-connection event parser, and the wire JSON helpers
//  that the concrete dialects share.
//

import Foundation
import ToolCore

// MARK: - Session configuration

/// What a dialect needs to open a live session.
package struct RealtimeSessionConfiguration: Sendable, Equatable {
    /// The model ID as configured (a dialect adds any provider prefix itself).
    package let modelID: String
    package let instructions: String
    package let tools: [RealtimeToolDeclaration]
    package let voice: String?
    package let inputTranscriptionModel: String?
    /// The PCM16 sample rate of the audio exchanged with the provider.
    package let sampleRate: Int
    /// A provider-issued handle to resume a previous session, when the
    /// dialect supports resumption.
    package let resumptionHandle: String?
    /// The wire value of the thinking level, as
    /// ``RealtimeDialect/thinkingLevel(for:)`` returns it; `nil` configures
    /// no thinking.
    package let thinkingLevel: String?

    package init(
        modelID: String,
        instructions: String,
        tools: [RealtimeToolDeclaration] = [],
        voice: String? = nil,
        inputTranscriptionModel: String? = nil,
        sampleRate: Int = 24_000,
        resumptionHandle: String? = nil,
        thinkingLevel: String? = nil
    ) {
        self.modelID = modelID
        self.instructions = instructions
        self.tools = tools
        self.voice = voice
        self.inputTranscriptionModel = inputTranscriptionModel
        self.sampleRate = sampleRate
        self.resumptionHandle = resumptionHandle
        self.thinkingLevel = thinkingLevel
    }
}

// MARK: - Tools

/// A tool offered to the live model under its wire name.
package struct RealtimeToolDeclaration: Sendable, Equatable {
    package let wireName: String
    package let description: String
    /// The JSON schema of the parameters, kept as `JSONValue` so the
    /// declaration stays `Sendable`.
    package let parameters: JSONValue?

    package init(wireName: String, description: String, parameters: JSONValue? = nil) {
        self.wireName = wireName
        self.description = description
        self.parameters = parameters
    }

    /// Declares the tool of a wire catalog binding.
    package init(binding: RemoteToolWireCatalog.Binding) {
        self.init(
            wireName: binding.wireName,
            description: binding.descriptor.description,
            parameters: binding.descriptor.schemaObject.map { JSONValue(jsonObject: $0) }
        )
    }

    /// The parameter schema as a JSON-compatible dictionary, materialized on
    /// demand; `nil` when the tool has no object schema.
    package var parametersObject: [String: Any]? {
        guard case let .object(object)? = parameters else {
            return nil
        }
        return object.mapValues(\.jsonObject)
    }
}

/// A tool call requested by the live model.
package struct RealtimeToolCall: Sendable, Equatable {
    package let id: String
    package let wireName: String
    package let arguments: [String: JSONValue]
    /// `false` when the provider sent arguments that are not a JSON object.
    /// The arguments are then empty and the call must be answered with an
    /// arguments error instead of being executed.
    package let argumentsAreValid: Bool

    package init(
        id: String,
        wireName: String,
        arguments: [String: JSONValue],
        argumentsAreValid: Bool = true
    ) {
        self.id = id
        self.wireName = wireName
        self.arguments = arguments
        self.argumentsAreValid = argumentsAreValid
    }

    /// Builds a call from the arguments as JSON text, as OpenAI-style
    /// providers send them. Blank text means no arguments; text that is not a
    /// JSON object yields empty, invalid arguments.
    package init(id: String, wireName: String, argumentsJSON: String?) {
        let text = argumentsJSON?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty {
            self.init(id: id, wireName: wireName, arguments: [:])
        } else if case let .object(object)? = RealtimeWireJSON.decodeValue(text) {
            self.init(id: id, wireName: wireName, arguments: object)
        } else {
            self.init(id: id, wireName: wireName, arguments: [:], argumentsAreValid: false)
        }
    }

    /// Builds a call from an already parsed arguments dictionary, as Gemini
    /// sends it. A dictionary that cannot be represented as JSON yields empty,
    /// invalid arguments.
    package init(id: String, wireName: String, argumentsObject: [String: Any]) {
        if case let .object(object)? = RealtimeWireJSON.jsonValue(argumentsObject) {
            self.init(id: id, wireName: wireName, arguments: object)
        } else {
            self.init(id: id, wireName: wireName, arguments: [:], argumentsAreValid: false)
        }
    }

    /// The arguments as a JSON-compatible dictionary, materialized on demand.
    package var argumentsObject: [String: Any] {
        arguments.mapValues(\.jsonObject)
    }

    /// The call as a direct tool call named by its wire name, to be mapped
    /// to the local tool with `RemoteToolWireCatalog.localToolCall(from:)`.
    package var directToolCall: DirectAgentToolCall {
        DirectAgentToolCall(
            id: id,
            name: wireName,
            argumentsObject: argumentsObject,
            argumentsJSON: JSONValue.object(arguments).compactString(sortedKeys: true)
        )
    }
}

// MARK: - Output audio

/// The part of an output item of the model that carries audio, as the
/// truncation of an interrupted answer names it.
package struct RealtimeAudioItem: Sendable, Equatable {
    package let id: String
    package let contentIndex: Int

    package init(id: String, contentIndex: Int) {
        self.id = id
        self.contentIndex = contentIndex
    }
}

// MARK: - Server events

/// A provider-neutral event of a live session, produced by a dialect parser.
package enum RealtimeServerEvent: Sendable, Equatable {
    /// The server waits for the session configuration.
    case awaitingConfiguration
    /// The session is configured and accepts input.
    case ready
    /// A new handle to resume the session.
    case resumptionHandle(String)
    /// The server will close the connection soon.
    case goAway
    /// The model started a response.
    case responseStarted
    /// The audio that follows belongs to this output item, until another one
    /// is reported. Only a dialect that can truncate an answer reports it.
    case audioItem(RealtimeAudioItem)
    /// PCM16 audio of the model's response.
    case audio(Data)
    /// A fragment of the transcription of the user's speech.
    case inputTranscription(String)
    /// A fragment of the transcription of the model's speech.
    case outputTranscription(String)
    /// A fragment of the summary of the model's reasoning. It is shown as
    /// thinking and never joins the answer or the history.
    case thought(String)
    /// The server detected that the user started speaking.
    case userSpeechStarted
    /// The response was interrupted by the user.
    case interrupted
    /// The model requests tool calls.
    case toolCalls([RealtimeToolCall])
    /// The model cancelled pending tool calls, by call ID.
    case toolCallCancellation([String])
    /// The model finished a round of tool calls and waits for the results.
    case toolRoundComplete
    /// The model finished an utterance, but the interaction goes on: it keeps
    /// reasoning in the background or runs tools, and speaks again. The turn
    /// ends with a later ``turnComplete``.
    case utteranceComplete
    /// The model finished its turn.
    case turnComplete
    /// The provider refused a screen frame: its model takes no images. The
    /// session goes on; no frame is sent on the connection any more.
    case screenFrameRejected
    /// The provider reported a failure.
    case failure(RealtimeFailure)
    /// An event with no effect on the session.
    case ignored
}

/// Parses the text messages of one connection. A parser is created per
/// connection and may keep state across messages.
package protocol RealtimeEventParser: Sendable {
    /// The events of one text message, in order. Throws a `RealtimeFailure`
    /// with the `.invalidEvent` cause when the message is not valid JSON.
    mutating func parse(_ text: String) throws -> [RealtimeServerEvent]
}

// MARK: - Dialect

/// The wire protocol of a live provider. Every message is a JSON object that
/// the connection serializes with ``RealtimeWireJSON/encode(_:)``.
package protocol RealtimeDialect: Sendable {
    /// `true` when the client sends the configuration as soon as the socket
    /// opens, `false` when it waits for the server to ask for it.
    var sendsConfigurationFirst: Bool { get }
    /// The longest lifetime of a connection, or `nil` when it is unbounded.
    var connectionLifetime: Duration? { get }
    /// Whether a dropped session can be resumed with a resumption handle.
    var supportsResumption: Bool { get }
    /// Whether the model keeps responding after the tool results are sent,
    /// or the client has to ask for a continuation.
    var continuesAfterToolResults: Bool { get }

    /// The wire value of the thinking level that `selection` asks for, sent
    /// in the session configuration, or `nil` to configure no thinking (the
    /// provider's default).
    func thinkingLevel(for selection: AgentThinkingSelection?) -> String?
    /// The message that configures the session.
    func configurationMessage(_ configuration: RealtimeSessionConfiguration) -> [String: Any]
    /// A new parser for one connection.
    func makeParser() -> any RealtimeEventParser

    /// The messages that submit `text` as user input.
    func textInput(_ text: String) -> [[String: Any]]
    /// The message that carries one chunk of PCM16 microphone audio.
    func audioInput(pcm16: Data) -> [String: Any]
    /// The message that closes the audio stream, if the dialect has one.
    func audioStreamEnd() -> [String: Any]?
    /// The message that returns the output of a tool call.
    func toolResult(callID: String, wireName: String, output: String) -> [String: Any]
    /// The message that asks for a response after tool results, when the
    /// dialect does not continue by itself.
    func continuation() -> [String: Any]?
    /// The message that cancels the response in progress, if supported.
    func cancelResponse() -> [String: Any]?
    /// The message that cuts the audio of `item` after the first
    /// `audioEndMilliseconds`, the part the user heard, so that the model's
    /// context holds nothing that was never played. `nil` when the dialect
    /// cannot truncate an answer.
    func truncation(_ item: RealtimeAudioItem, audioEndMilliseconds: Int) -> [String: Any]?
    /// The messages that put one JPEG frame of the screen share in front of
    /// the model, without asking for a response. `itemID` names the frame
    /// where the dialect keeps it as a conversation item, and
    /// `previousItemID` the item of the frame it replaces, which the messages
    /// remove, so that the context holds at most one screen image. Empty when
    /// the provider takes no images.
    func screenFrameMessages(jpeg: Data, itemID: String, replacing previousItemID: String?) -> [[String: Any]]
    /// The message that removes the screen image `itemID` from the context
    /// when the share ends, or `nil` when the dialect keeps no image items.
    func screenFrameRemoval(itemID: String) -> [String: Any]?
}

extension RealtimeDialect {
    /// A dialect configures no thinking unless it says otherwise.
    package func thinkingLevel(for selection: AgentThinkingSelection?) -> String? {
        nil
    }

    /// A dialect takes no screen frames unless it says otherwise.
    package func screenFrameMessages(
        jpeg: Data,
        itemID: String,
        replacing previousItemID: String?
    ) -> [[String: Any]] {
        []
    }

    /// A dialect keeps no screen image items unless it says otherwise.
    package func screenFrameRemoval(itemID: String) -> [String: Any]? {
        nil
    }
}

// MARK: - Screen frames

/// The names of the screen images a live client puts in the context.
package enum RealtimeScreenFrameItemID {
    /// The prefix of every screen image item.
    package static let prefix = "zscr_"
    /// The longest item ID a provider accepts (OpenAI Realtime: 32).
    package static let maximumLength = 32

    /// A new item ID: the prefix and 24 lowercase hexadecimal digits, 29
    /// characters in all.
    package static func make() -> String {
        let digits = UUID().uuidString.lowercased().filter(\.isHexDigit)
        return prefix + String(digits.prefix(24))
    }
}

// MARK: - Wire JSON

/// JSON helpers shared by the dialects.
package enum RealtimeWireJSON {
    /// The longest tool output sent to a live model, as text or as JSON.
    package static let maximumToolOutputCharacters = 16_000

    /// The compact JSON text of `object`, with sorted keys and unescaped
    /// slashes. Throws an `.unknown` failure for an object that is not valid
    /// JSON.
    package static func encode(_ object: [String: Any]) throws -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.sortedKeys, .withoutEscapingSlashes]
              ) else {
            throw RealtimeFailure(.unknown)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The JSON object in `text`. Throws an `.invalidEvent` failure when the
    /// text is not a JSON object.
    package static func decodeObject(_ text: String) throws -> [String: Any] {
        guard let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw RealtimeFailure(.invalidEvent)
        }
        return object
    }

    /// The value to send as the output of a tool: the parsed JSON when
    /// `output` is valid JSON within ``maximumToolOutputCharacters``
    /// characters, otherwise the text cut to that length.
    package static func toolOutputValue(_ output: String) -> Any {
        if output.count <= maximumToolOutputCharacters,
           let data = output.data(using: .utf8),
           let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            return value
        }
        return boundedToolOutput(output)
    }

    /// `output` cut to ``maximumToolOutputCharacters`` characters. JSON is cut
    /// too: a model reads a cut JSON text as well as a cut plain one.
    package static func boundedToolOutput(_ output: String) -> String {
        String(output.prefix(maximumToolOutputCharacters))
    }

    /// The `JSONValue` of JSON text, or `nil` when the text is not valid JSON.
    /// Numbers and booleans keep their JSON type.
    package static func decodeValue(_ text: String) -> JSONValue? {
        guard let data = text.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// The `JSONValue` of a Foundation JSON object (as `JSONSerialization`
    /// produces it), or `nil` when it is not valid JSON. It goes through JSON
    /// text, so that `NSNumber` values keep their JSON type: converting a
    /// parsed `1` directly would yield a boolean.
    package static func jsonValue(_ object: Any) -> JSONValue? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return nil
        }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}
