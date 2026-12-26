//
//  ACPHistoryReplay.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The updates of `session/load`'s history replay, built from a runtime
//  history without touching the filesystem.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// The history replay of `session/load`
/// (``ZenCODEACPBridge/replaySessionHistory(_:)``): the log entries rebuilt
/// from a runtime history (``ChatTurnEntry/kinds(fromTranscript:)``, the one
/// rebuild every channel shares), oldest first, each rendered as the update
/// the editor received live.
///
/// - A prompt is a message of the user: a `user_message_chunk` of its text
///   (the operator's text, see ``ZenCODEACPBridge/SessionState/promptDisplayTexts``;
///   a blank prompt with attachments asks to analyze them), then one
///   `user_message_chunk` for each image the history really holds
///   (``replayedImage(of:)``), in the order of the prompt's attachments, all
///   with the prompt's `messageId`.
/// - A block is its `agent_thought_chunk`, then its `agent_message_chunk`.
/// - A tool call is the `tool_call` a live turn writes
///   (``ZenCODEACPBridge/toolCallCreateUpdate(for:workingDirectory:delegatedAgentName:)``),
///   its result the completing `tool_call_update`
///   (``ZenCODEACPBridge/toolCallCompletionUpdate(for:result:workingDirectory:delegatedAgentName:)``)
///   with the output and the error flag the history keeps; the rebuild pairs
///   the result with its call, so both carry the same `toolCallId`. The
///   history does not keep a call's descriptor, so both take the title and the
///   presentation of the descriptor with its name when the caller supplies the
///   ones the process already knows
///   (`DirectAgentToolCall.presented(withKnown:)`); a call without a known
///   descriptor has no presentation to take its ``ACPToolKind`` from. A call
///   the history never completed is `failed`, the status ACP v1 has for one that
///   was stopped; of the turn that is running, it stays as its `tool_call`
///   announced it, because it may still end
///   (``interruptedToolCallIDs(in:isLastTurnRunning:)``).
/// - System messages, the session context leading a history
///   (``AgentRuntimeDynamicContext``), and the text a turn appended to its
///   prompt (``AgentRuntimeMessage/turnAddition``) are never replayed.
///
/// The ids are the same at every replay of the same history: a message's
/// `messageId` is ``ZenCODEACPBridge/replayMessageID(sessionID:index:)`` of
/// the position of its entry in the rebuilt log (on ACP v2 it comes from its
/// content instead, see ``ACPReplayMessageIDs``), and a tool call keeps the id
/// it had live (a call without one has the rebuild's `restored-tool-…` id).
/// Only a call that reuses the id of an earlier call of the history (a
/// provider that numbers its calls per turn) gets `<id>#replay-<position>`,
/// so the client never merges two calls.
///
/// Nothing here reads a file: an image is replayed from the bytes the
/// history holds (the runner's session, or the saved session ZenCODE wrote in
/// its own support directory), never from the `fileURL` it may also name, a
/// path that can point anywhere and may be gone. An image without bytes, or
/// larger than one attachment of a prompt may be
/// (``ZenCODEACPBridge/maximumAttachmentBytes``), is not replayed, and nothing
/// stands in for it.
enum ACPHistoryReplay {
    /// An image a replayed prompt carries: the bytes the history holds and
    /// the MIME type it was sent to the model with.
    struct Image: Equatable, Sendable {
        let data: Data
        let mimeType: String
    }

    /// One update of the replay, cheap to hold: an image is encoded only when
    /// its update is built (``update(for:workingDirectory:)``), one at a time.
    enum Entry: Equatable, Sendable {
        case userText(String, messageID: String)
        case userImage(Image, messageID: String)
        case thought(String, messageID: String)
        case assistantText(String, messageID: String)
        case toolCall(DirectAgentToolCall, toolCallID: String)
        case toolCallCompletion(DirectAgentToolCall, result: DirectAgentToolResult, toolCallID: String)
    }

    /// The entries of the replay of `history` for the session `sessionID`,
    /// in wire order. `displayTexts` maps a prompt the model saw (trimmed) to
    /// the text the session presents for it. `descriptorsByName` are the tool
    /// descriptors the process already knows, by name: the history does not
    /// keep them, so a rebuilt call takes their title and presentation (see
    /// `DirectAgentToolCall.presented(withKnown:)`). A call without a known
    /// descriptor stays as the history rebuilt it. `userMessageIDs` are the ids
    /// the client already knows user messages by, by position among the user
    /// messages of `history`; any other message has the id `protocolVersion`
    /// gives it.
    static func entries(
        history: [AgentRuntimeMessage],
        sessionID: String,
        displayTexts: [String: String],
        descriptorsByName: [String: DirectToolDescriptor] = [:],
        userMessageIDs: [Int: String] = [:],
        protocolVersion: ACPProtocolVersion = .v1
    ) -> [Entry] {
        let conversation = AgentRuntimeDynamicContext.separating(from: history).history
        var entries: [Entry] = []
        // Every `toolCallId` the replay wrote, and the one the latest start of
        // each call id was written with: a result completes the call the
        // rebuild paired it with, which is always the latest start of its id.
        var writtenToolCallIDs = Set<String>()
        var toolCallIDs: [String: String] = [:]
        // Every user message of the history is one prompt of the rebuilt log,
        // the ones not replayed included.
        var userPosition = -1
        var contentIDs = ACPReplayMessageIDs()
        for (index, kind) in ChatTurnEntry.kinds(fromTranscript: conversation).enumerated() {
            let messageID = protocolVersion == .v1
                ? ZenCODEACPBridge.replayMessageID(sessionID: sessionID, index: index)
                : contentIDs.id(of: kind)
            switch kind {
            case let .userPrompt(text, attachments, _):
                userPosition += 1
                let messageID = userMessageIDs[userPosition] ?? messageID
                let presented = displayTexts[text.trimmingCharacters(in: .whitespacesAndNewlines)] ?? text
                guard let text = promptText(prompt: presented, attachments: attachments) else {
                    continue
                }
                entries.append(.userText(text, messageID: messageID))
                for attachment in attachments {
                    if let image = replayedImage(of: attachment) {
                        entries.append(.userImage(image, messageID: messageID))
                    }
                }
            case let .thought(thought):
                // Snapshots have no per-message provider provenance. The
                // current model may follow a provider switch, so the replay
                // does not apply the live ChatGPT formatter to possibly
                // foreign text. A thought entry is trimmed and never blank.
                entries.append(.thought(thought, messageID: messageID))
            case let .assistantText(content):
                guard let text = content.nilIfBlank else {
                    continue
                }
                entries.append(.assistantText(text, messageID: messageID))
            case let .toolCallStarted(call):
                let toolCallID = uniqueToolCallID(
                    call.id,
                    replayID: protocolVersion == .v1 ? "replay-\(index)" : messageID,
                    written: writtenToolCallIDs
                )
                writtenToolCallIDs.insert(toolCallID)
                toolCallIDs[call.id] = toolCallID
                entries.append(.toolCall(
                    call.presented(withKnown: descriptorsByName),
                    toolCallID: toolCallID
                ))
            case let .toolCallCompleted(call, result):
                entries.append(.toolCallCompletion(
                    call.presented(withKnown: descriptorsByName),
                    result: result,
                    toolCallID: toolCallIDs[call.id] ?? call.id
                ))
            case .fileArtifacts, .notice, .workflowNotice, .contextCompaction, .turnPhase:
                continue
            }
        }
        return entries
    }

    /// The `session/update` payload of `entry`. `workingDirectory` is the
    /// session's, against which a tool call's relative arguments resolve to
    /// the absolute `locations` ACP requires, as in a live turn, so a replayed
    /// call looks like the live one. `interruptedToolCallIDs` are the calls that
    /// will never have a result.
    static func update(
        for entry: Entry,
        workingDirectory: URL,
        interruptedToolCallIDs: Set<String> = []
    ) -> JSONValue {
        switch entry {
        case let .userText(text, messageID):
            return ZenCODEACPBridge.textChunkJSONUpdate(kind: "user_message_chunk", text: text, messageID: messageID)
        case let .userImage(image, messageID):
            return .object([
                "sessionUpdate": .string("user_message_chunk"),
                "content": .object([
                    "type": .string("image"),
                    "mimeType": .string(image.mimeType),
                    "data": .string(image.data.base64EncodedString()),
                ]),
                "messageId": .string(messageID),
            ])
        case let .thought(text, messageID):
            return ZenCODEACPBridge.textChunkJSONUpdate(kind: "agent_thought_chunk", text: text, messageID: messageID)
        case let .assistantText(text, messageID):
            return ZenCODEACPBridge.textChunkJSONUpdate(kind: "agent_message_chunk", text: text, messageID: messageID)
        case let .toolCall(call, toolCallID):
            var update = ZenCODEACPBridge.toolCallCreateUpdate(
                for: call,
                workingDirectory: workingDirectory
            )
            update["toolCallId"] = toolCallID
            if interruptedToolCallIDs.contains(toolCallID) {
                update["status"] = "failed"
            }
            return JSONValue(jsonObject: update)
        case let .toolCallCompletion(call, result, toolCallID):
            var update = ZenCODEACPBridge.toolCallCompletionUpdate(
                for: call,
                result: result,
                workingDirectory: workingDirectory
            )
            update["toolCallId"] = toolCallID
            return JSONValue(jsonObject: update)
        }
    }

    /// The ids of the calls of `entries` that have no result and will never have
    /// one: v2 tells them `cancelled`, v1 `failed`. `isLastTurnRunning` as in
    /// ``entities(of:isLastTurnRunning:)``.
    static func interruptedToolCallIDs(in entries: [Entry], isLastTurnRunning: Bool) -> Set<String> {
        Set(entities(of: entries, isLastTurnRunning: isLastTurnRunning).compactMap { entity in
            if case let .toolCall(_, toolCallID, .cancelled) = entity { toolCallID } else { nil }
        })
    }

    /// The text a replayed prompt shows: the prompt, or, for a blank prompt
    /// with attachments, a request to analyze them; `nil` for a blank prompt
    /// without attachments, which is not replayed.
    static func promptText(prompt: String, attachments: [AgentRuntimeAttachment]) -> String? {
        if let content = prompt.nilIfBlank {
            return content
        }
        guard !attachments.isEmpty else {
            return nil
        }
        return "Analyze the attached media."
    }

    /// The image `attachment` replays as: its bytes, as the history holds
    /// them, with the MIME type the model received it with
    /// (``RemoteGenerationClient/mimeType(for:)``). `nil` for a video (ACP
    /// has no content block for it), for an attachment whose bytes the
    /// history does not hold (its `fileURL` is never read), for an empty one,
    /// for one larger than ``ZenCODEACPBridge/maximumAttachmentBytes``, and
    /// for a type that is not an image.
    static func replayedImage(of attachment: AgentRuntimeAttachment) -> Image? {
        guard attachment.kind == .image,
              let data = attachment.data,
              !data.isEmpty,
              data.count <= ZenCODEACPBridge.maximumAttachmentBytes else {
            return nil
        }
        let mimeType = RemoteGenerationClient.mimeType(for: attachment)
        guard mimeType.lowercased().hasPrefix("image/") else {
            return nil
        }
        return Image(data: data, mimeType: mimeType)
    }

    /// `id`, unless the replay already wrote a call with it: then
    /// `<id>#<replayID>`, made unique if even that was written.
    private static func uniqueToolCallID(_ id: String, replayID: String, written: Set<String>) -> String {
        guard written.contains(id) else {
            return id
        }
        let base = "\(id)#\(replayID)"
        var candidate = base
        var suffix = 2
        while written.contains(candidate) {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        return candidate
    }
}
