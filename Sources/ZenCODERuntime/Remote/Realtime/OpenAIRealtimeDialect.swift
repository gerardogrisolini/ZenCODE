//
//  OpenAIRealtimeDialect.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The OpenAI Realtime wire protocol of the live (realtime) voice: OpenAI,
//  xAI, and OpenAI-compatible custom endpoints. The two styles differ only in
//  the session configuration; the input messages and the server events are
//  shared.
//

import Foundation
import ToolCore

/// The dialect of OpenAI Realtime compatible providers.
package struct OpenAIRealtimeDialect: RealtimeDialect {
    package let style: OpenAIRealtimeStyle

    package init(style: OpenAIRealtimeStyle) {
        self.style = style
    }

    // The server opens the session with `session.created` and
    // `conversation.created`, in an order that differs between providers
    // (xAI documents `conversation.created` as the first message), and the
    // client answers the first of them with `session.update`.
    package var sendsConfigurationFirst: Bool { false }
    package var connectionLifetime: Duration? { nil }
    package var supportsResumption: Bool { false }
    package var continuesAfterToolResults: Bool { true }

    // MARK: - Configuration

    package func configurationMessage(_ configuration: RealtimeSessionConfiguration) -> [String: Any] {
        let session: [String: Any]
        switch style {
        case .openAI:
            session = openAISession(configuration)
        case .xAI:
            session = xAISession(configuration)
        }
        return ["type": "session.update", "session": session]
    }

    /// The GA session of OpenAI and of the compatible custom endpoints.
    private func openAISession(_ configuration: RealtimeSessionConfiguration) -> [String: Any] {
        var turnDetection: [String: Any] = ["type": "server_vad", "prefix_padding_ms": 300]
        if let silence = configuration.silenceDurationMilliseconds {
            turnDetection["silence_duration_ms"] = silence
        }
        var input: [String: Any] = [
            "format": Self.audioFormat(sampleRate: configuration.sampleRate),
            "turn_detection": turnDetection
        ]
        if let transcriptionModel = configuration.inputTranscriptionModel?.nilIfBlank {
            input["transcription"] = ["model": transcriptionModel]
        }
        var output: [String: Any] = [
            "format": Self.audioFormat(sampleRate: configuration.sampleRate)
        ]
        if let voice = configuration.voice?.nilIfBlank {
            output["voice"] = voice
        }

        var session: [String: Any] = [
            "type": "realtime",
            "model": configuration.modelID,
            "output_modalities": ["audio"],
            "audio": ["input": input, "output": output] as [String: Any]
        ]
        if configuration.instructions.nilIfBlank != nil {
            session["instructions"] = configuration.instructions
        }
        if !configuration.tools.isEmpty {
            session["tools"] = configuration.tools.map(Self.toolPayload)
            session["tool_choice"] = "auto"
        }
        return session
    }

    /// The session of xAI: no model (it travels in the URL), no transcription
    /// and no tool choice.
    private func xAISession(_ configuration: RealtimeSessionConfiguration) -> [String: Any] {
        let format = Self.audioFormat(sampleRate: configuration.sampleRate)
        var session: [String: Any] = [
            "turn_detection": ["type": "server_vad"],
            "audio": [
                "input": ["format": format],
                "output": ["format": format]
            ] as [String: Any]
        ]
        if configuration.instructions.nilIfBlank != nil {
            session["instructions"] = configuration.instructions
        }
        if let voice = configuration.voice?.nilIfBlank {
            session["voice"] = voice
        }
        if !configuration.tools.isEmpty {
            session["tools"] = configuration.tools.map(Self.toolPayload)
        }
        return session
    }

    private static func audioFormat(sampleRate: Int) -> [String: Any] {
        ["type": "audio/pcm", "rate": sampleRate]
    }

    /// A tool in the flat function form of the Realtime API.
    private static func toolPayload(_ declaration: RealtimeToolDeclaration) -> [String: Any] {
        let parameters: Any = declaration.parametersObject.map {
            RemoteToolSchemaCompatibility.chatCompletionsFunctionParameters(from: $0)
        } ?? ["type": "object", "properties": [String: Any]()] as [String: Any]
        return [
            "type": "function",
            "name": declaration.wireName,
            "description": declaration.description,
            "parameters": parameters
        ]
    }

    // MARK: - Input

    package func makeParser() -> any RealtimeEventParser {
        OpenAIRealtimeEventParser()
    }

    package func textInput(_ text: String) -> [[String: Any]] {
        [Self.userMessageItem(text), ["type": "response.create"]]
    }

    package func userMessage(_ text: String) -> [String: Any]? {
        Self.userMessageItem(text)
    }

    private static func userMessageItem(_ text: String) -> [String: Any] {
        [
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": text]]
            ] as [String: Any]
        ]
    }

    package func audioInput(pcm16: Data) -> [String: Any] {
        ["type": "input_audio_buffer.append", "audio": pcm16.base64EncodedString()]
    }

    package func audioStreamEnd() -> [String: Any]? {
        nil
    }

    /// The output stays a string, as the API requires, cut to
    /// ``RealtimeWireJSON/maximumToolOutputCharacters`` characters even when it
    /// is JSON.
    package func toolResult(callID: String, wireName: String, output: String) -> [String: Any] {
        [
            "type": "conversation.item.create",
            "item": [
                "type": "function_call_output",
                "call_id": callID,
                "output": RealtimeWireJSON.boundedToolOutput(output)
            ] as [String: Any]
        ]
    }

    package func continuation() -> [String: Any]? {
        ["type": "response.create"]
    }

    package func cancelResponse() -> [String: Any]? {
        ["type": "response.cancel"]
    }

    /// The `event_id` of a truncation, so that the error it may cause is
    /// recognized: a truncation is best effort and never ends the session.
    static let truncationEventID = "zencode_truncate"

    package func truncation(_ item: RealtimeAudioItem, audioEndMilliseconds: Int) -> [String: Any]? {
        [
            "type": "conversation.item.truncate",
            "event_id": Self.truncationEventID,
            "item_id": item.id,
            "content_index": item.contentIndex,
            "audio_end_ms": max(0, audioEndMilliseconds)
        ]
    }

    // MARK: - Screen frames

    /// The `event_id` of the message that adds a screen image, so that the
    /// error it causes is recognized: the model takes no images, which ends
    /// the screen frames but never the session.
    static let screenFrameEventID = "zencode_screen_frame"
    /// The `event_id` of the removal of a screen image. Removing is best
    /// effort: its error never ends the session.
    static let screenFrameRemovalEventID = "zencode_screen_frame_delete"

    /// A frame is a user message item with one `input_image` (a JPEG data
    /// URL) named `itemID`, followed by the removal of the item of the frame
    /// it replaces, so that the context holds at most one screen image. No
    /// response is asked for. xAI takes no images: nothing is sent.
    package func screenFrameMessages(
        jpeg: Data,
        guidance: String,
        itemID: String,
        replacing previousItemID: String?
    ) -> [[String: Any]] {
        guard style == .openAI, !jpeg.isEmpty else {
            return []
        }
        let image: [String: Any] = [
            "type": "input_image",
            "image_url": "data:image/jpeg;base64," + jpeg.base64EncodedString()
        ]
        let item: [String: Any] = [
            "id": itemID,
            "type": "message",
            "role": "user",
            // Deleting this item removes the guidance together with the image.
            "content": [image, ["type": "input_text", "text": guidance]]
        ]
        var messages: [[String: Any]] = [
            [
                "type": "conversation.item.create",
                "event_id": Self.screenFrameEventID,
                "item": item
            ]
        ]
        if let previousItemID, let removal = screenFrameRemoval(itemID: previousItemID) {
            messages.append(removal)
        }
        return messages
    }

    package func screenFrameRemoval(itemID: String) -> [String: Any]? {
        guard style == .openAI else {
            return nil
        }
        return [
            "type": "conversation.item.delete",
            "event_id": Self.screenFrameRemovalEventID,
            "item_id": itemID
        ]
    }
}

// MARK: - Parser

/// The parser of one OpenAI Realtime connection. It follows the response in
/// progress, so that an interrupted response closes silently and a response
/// with tool calls ends a tool round instead of a turn, and the output item
/// its audio belongs to, so that an interrupted answer can be truncated.
private struct OpenAIRealtimeEventParser: RealtimeEventParser {
    private var responseIsActive = false
    private var responseWasInterrupted = false
    private var responseToolCallCount = 0
    private var audioItem: RealtimeAudioItem?
    /// Function names by `call_id` and item ID, for the argument events that
    /// do not carry the name.
    private var functionNames: [String: String] = [:]

    /// The error tokens that become a failure cause. Only these tokens reach a
    /// failure: the provider's message never does.
    private static let errorCauses: [String: RealtimeFailure.Cause] = [
        "invalid_api_key": .authRejected,
        "insufficient_quota": .quota,
        "rate_limit_exceeded": .rateLimited,
        "model_not_found": .modelUnavailable,
        "session_expired": .sessionExpired,
        "server_error": .serverError
    ]

    /// The error codes of a control message that crossed a change on the
    /// server: a cancellation that arrived after the response ended.
    private static let benignErrorCodes: Set<String> = ["response_cancel_not_active"]

    mutating func parse(_ text: String) throws -> [RealtimeServerEvent] {
        let object = try RealtimeWireJSON.decodeObject(text)
        guard let type = object["type"] as? String else {
            throw RealtimeFailure(.invalidEvent)
        }

        switch type {
        case "session.created", "conversation.created":
            // Whichever comes first asks for the configuration; the
            // connection sends it once.
            return [.awaitingConfiguration]
        case "session.updated":
            return [.ready]
        case "response.created":
            responseIsActive = true
            responseWasInterrupted = false
            responseToolCallCount = 0
            return [.responseStarted]
        case "response.output_audio.delta", "response.audio.delta":
            return try audioEvents(object)
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta",
             "response.output_text.delta", "response.text.delta":
            return Self.transcriptionEvents(object["delta"], make: RealtimeServerEvent.outputTranscription)
        case "conversation.item.input_audio_transcription.completed":
            return Self.transcriptionEvents(object["transcript"], make: RealtimeServerEvent.inputTranscription)
        case "input_audio_buffer.speech_started":
            return speechStartedEvents()
        case "response.output_item.added", "conversation.item.added":
            rememberFunctionName(object["item"])
            return [.ignored]
        case "response.function_call_arguments.done":
            return try toolCallEvents(object)
        case "response.done":
            return responseDoneEvents(object)
        case "error":
            let error = object["error"] as? [String: Any]
            if Self.eventID(of: error) == OpenAIRealtimeDialect.screenFrameEventID {
                return [.screenFrameRejected]
            }
            if Self.isBenign(error) {
                return [.ignored]
            }
            return [.failure(Self.failure(from: error))]
        default:
            return [.ignored]
        }
    }

    // MARK: - Events

    private mutating func audioEvents(_ object: [String: Any]) throws -> [RealtimeServerEvent] {
        guard let delta = object["delta"] as? String,
              let data = Data(base64Encoded: delta) else {
            throw RealtimeFailure(.invalidEvent)
        }
        guard !data.isEmpty else {
            return [.ignored]
        }
        var events: [RealtimeServerEvent] = []
        if let id = object["item_id"] as? String, !id.isEmpty {
            let contentIndex = (object["content_index"] as? NSNumber)?.intValue ?? 0
            let item = RealtimeAudioItem(id: id, contentIndex: contentIndex)
            if item != audioItem {
                audioItem = item
                events.append(.audioItem(item))
            }
        }
        events.append(.audio(data))
        return events
    }

    /// A transcription fragment; an absent or empty one has no effect.
    private static func transcriptionEvents(
        _ fragment: Any?,
        make: (String) -> RealtimeServerEvent
    ) -> [RealtimeServerEvent] {
        guard let fragment = fragment as? String, !fragment.isEmpty else {
            return [.ignored]
        }
        return [make(fragment)]
    }

    private mutating func speechStartedEvents() -> [RealtimeServerEvent] {
        guard responseIsActive else {
            return [.userSpeechStarted]
        }
        responseIsActive = false
        responseWasInterrupted = true
        return [.userSpeechStarted, .interrupted]
    }

    private mutating func rememberFunctionName(_ item: Any?) {
        guard let item = item as? [String: Any],
              item["type"] as? String == "function_call",
              let name = item["name"] as? String, !name.isEmpty else {
            return
        }
        for key in ["call_id", "id"] {
            if let identifier = item[key] as? String, !identifier.isEmpty {
                functionNames[identifier] = name
            }
        }
    }

    private mutating func toolCallEvents(_ object: [String: Any]) throws -> [RealtimeServerEvent] {
        guard let callID = object["call_id"] as? String, !callID.isEmpty else {
            throw RealtimeFailure(.invalidEvent)
        }
        let itemID = object["item_id"] as? String
        let remembered = functionNames[callID] ?? itemID.flatMap { functionNames[$0] }
        // Without a name the call stays answerable: the runtime replies that
        // the tool is unknown.
        let name = (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? remembered ?? ""
        functionNames[callID] = nil
        if let itemID {
            functionNames[itemID] = nil
        }
        responseToolCallCount += 1
        return [
            .toolCalls([
                RealtimeToolCall(id: callID, wireName: name, argumentsJSON: object["arguments"] as? String)
            ])
        ]
    }

    private mutating func responseDoneEvents(_ object: [String: Any]) -> [RealtimeServerEvent] {
        responseIsActive = false
        if responseWasInterrupted {
            return [.ignored]
        }
        let response = object["response"] as? [String: Any]
        switch response?["status"] as? String {
        case "cancelled":
            return [.interrupted]
        case "failed":
            let details = response?["status_details"] as? [String: Any]
            return [.failure(Self.failure(from: details?["error"] as? [String: Any]))]
        default:
            return [responseToolCallCount > 0 ? .toolRoundComplete : .turnComplete]
        }
    }

    // MARK: - Failures

    /// The `event_id` of the client message that caused `error`.
    private static func eventID(of error: [String: Any]?) -> String? {
        error?["event_id"] as? String
    }

    /// The `event_id`s of the client messages that are best effort: a failed
    /// truncation and a failed removal of a screen image.
    private static let benignEventIDs: Set<String> = [
        OpenAIRealtimeDialect.truncationEventID,
        OpenAIRealtimeDialect.screenFrameRemovalEventID
    ]

    /// A cancellation that arrived after the response ended, a failed
    /// truncation, or a failed removal of a screen image: none ends the
    /// session.
    private static func isBenign(_ error: [String: Any]?) -> Bool {
        if let code = (error?["code"] as? String)?.lowercased(), benignErrorCodes.contains(code) {
            return true
        }
        return eventID(of: error).map(benignEventIDs.contains) == true
    }

    /// The failure of a provider error: the cause comes from the first of
    /// `code` and `type` that is on the allowlist, which is also the only
    /// provider token kept.
    private static func failure(from error: [String: Any]?) -> RealtimeFailure {
        for key in ["code", "type"] {
            if let token = (error?[key] as? String)?.lowercased(),
               let cause = errorCauses[token] {
                return RealtimeFailure(cause, providerStatus: token)
            }
        }
        return RealtimeFailure(.providerError)
    }
}
