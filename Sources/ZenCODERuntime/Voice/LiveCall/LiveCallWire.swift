//
//  LiveCallWire.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  The JSON of a GPT-Live call: the session that creates it, the commands and
//  the events of its control channel. Pure functions, without network.
//

import Foundation
import ToolCore

enum LiveCallWire {
    /// The longest text of one context message, in UTF-8 bytes.
    static let maximumTextBytes = 500

    /// The message that hangs up.
    static let closeMessage = #"{"type":"session.close"}"#

    // MARK: - Call

    /// The body that creates a call.
    static func callBody(
        sdpOffer: String,
        session: LiveCallSessionConfiguration,
        model: String?
    ) throws -> Data {
        var content: [String: Any] = [
            "instructions": session.instructions,
            "delegation": ["type": "client", "ack_filler": false] as [String: Any]
        ]
        content["model"] = model
        if !session.initialItems.isEmpty {
            content["initial_items"] = session.initialItems.map { item in
                [
                    "type": "message",
                    "role": item.role.rawValue,
                    "content": [["type": item.role == .assistant ? "output_text" : "input_text", "text": item.text]]
                ] as [String: Any]
            }
        }
        return Data(try RealtimeWireJSON.encode(["sdp": sdpOffer, "session": content]).utf8)
    }

    /// The ID of the call that the `Location` of its creation names: the last
    /// path segment that starts with `rtc_` or is a UUID.
    static func callID(fromLocation location: String?) -> String? {
        let path = location?.prefix { $0 != "?" && $0 != "#" }
        return path?.split(separator: "/").map(String.init).last { segment in
            (segment.hasPrefix("rtc_") && segment.count > 4) || UUID(uuidString: segment) != nil
        }
    }

    // MARK: - Commands

    /// The messages that add `text` to the context of the session, or to the
    /// answer of the delegation `delegationID`. None for an empty text.
    static func contextMessages(
        _ text: String,
        channel: LiveCallTextChannel,
        delegationID: String?
    ) throws -> [String] {
        try chunks(of: text).map { chunk in
            var message: [String: Any] = [
                "type": delegationID == nil ? "session.context.append" : "delegation.context.append",
                "channel": channel.rawValue,
                "content": [["type": "input_text", "text": chunk]]
            ]
            message["delegation_item_id"] = delegationID
            return try RealtimeWireJSON.encode(message)
        }
    }

    /// `text` in parts of at most ``maximumTextBytes`` UTF-8 bytes, which joined
    /// give it again. A character is never split, unless it alone is longer than
    /// a part (a letter with hundreds of combining marks): then its Unicode
    /// scalars are not.
    static func chunks(of text: String) -> [String] {
        var chunks: [String] = []
        var chunk = ""
        var byteCount = 0
        for character in text {
            let pieces = character.utf8.count <= maximumTextBytes
                ? [String(character)]
                : character.unicodeScalars.map { String($0) }
            for piece in pieces {
                if byteCount + piece.utf8.count > maximumTextBytes {
                    chunks.append(chunk)
                    chunk = ""
                    byteCount = 0
                }
                chunk += piece
                byteCount += piece.utf8.count
            }
        }
        return chunk.isEmpty ? chunks : chunks + [chunk]
    }

    // MARK: - Events

    /// The event in the message `text`; `nil` for one that has no use here, or
    /// is not valid.
    static func event(in text: String, serverText: LiveCallServerText) -> LiveCallSidebandEvent? {
        guard let message = RealtimeWireJSON.decodeValue(text)?.objectValue else {
            return nil
        }
        let item = message["item"]?.objectValue
        switch message["type"]?.stringValue {
        case "session.started":
            return .sessionStarted(model: message["session"]?.objectValue?["model"]?.stringValue)
        case "session.updated":
            return .sessionUpdated(model: message["session"]?.objectValue?["model"]?.stringValue)
        case "input_transcript.added":
            return item?["text"]?.stringValue.map { .transcriptAdded(.user, text: $0) }
        case "output_transcript.added":
            return item?["text"]?.stringValue.map { .transcriptAdded(.assistant, text: $0) }
        case "turn.done":
            let turn = message["turn"]?.objectValue
            guard let speaker = turn?["role"]?.stringValue.flatMap(LiveCallSpeaker.init),
                  let transcript = turn?["transcript"]?.stringValue else {
                return nil
            }
            return .turnDone(speaker, transcript: transcript)
        case "delegation.created":
            guard item?["target"]?.stringValue == "client",
                  let id = item?["id"]?.stringValue,
                  let content = item?["content"]?.arrayValue else {
                return nil
            }
            let parts = content.compactMap(\.objectValue)
                .filter { $0["type"]?.stringValue == "input_text" }
                .compactMap { $0["text"]?.stringValue }
            return .delegationCreated(id: id, text: parts.joined())
        case "error":
            let error = message["error"]?.objectValue
            let description = message["message"]?.stringValue ?? error?["message"]?.stringValue
                ?? message["error"]?.stringValue
            let code = message["code"]?.flexibleStringValue ?? error?["code"]?.flexibleStringValue
            return .error(
                message: description.flatMap(serverText.cleaned),
                code: code.flatMap(serverText.cleaned)
            )
        default:
            return nil
        }
    }
}
