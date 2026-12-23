//
//  ChatSessionController+TranscriptRetention.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension ChatSessionController {
    // MARK: - Transcript retention

    /// The runtime conversation has its own context-window compaction, but the
    /// presentation/save transcript historically retained every detailed tool and
    /// reasoning block forever. Keep that secondary copy bounded independently.
    nonisolated static let maximumTranscriptBytes = 128 * 1_024 * 1_024

    private nonisolated static let transcriptTruncationNotice =
        "[Earlier detailed transcript omitted to keep session memory bounded.]"

    func replaceTranscript(with messages: [AgentRuntimeMessage]) {
        transcript = Self.boundedTranscript(messages)
        synchronizeTranscriptByteCount()
    }

    func appendTranscript(_ message: AgentRuntimeMessage) {
        appendTranscript(contentsOf: [message])
    }

    func appendTranscript(contentsOf messages: [AgentRuntimeMessage]) {
        guard !messages.isEmpty else { return }
        synchronizeTranscriptByteCountIfNeeded()
        transcript.append(contentsOf: messages)
        transcriptRetainedByteCount = Self.saturatingSum(
            transcriptRetainedByteCount,
            Self.transcriptRetainedByteCount(messages)
        )
        transcriptByteCountIsStale = false

        guard transcriptRetainedByteCount > Self.maximumTranscriptBytes else {
            return
        }
        transcript = Self.boundedTranscript(transcript)
        synchronizeTranscriptByteCount()
    }

    nonisolated static func boundedTranscript(_ messages: [AgentRuntimeMessage]) -> [AgentRuntimeMessage] {
        guard transcriptRetainedByteCount(messages) > maximumTranscriptBytes else {
            return messages
        }

        let notice = AgentRuntimeMessage(
            role: .system,
            content: transcriptTruncationNotice
        )
        let noticeBytes = transcriptRetainedByteCount(notice)
        var remainingBytes = max(0, maximumTranscriptBytes - noticeBytes)
        var retainedNewestFirst: [AgentRuntimeMessage] = []

        for message in messages.reversed() {
            // Rebounding an already-truncated transcript replaces its old marker
            // rather than stacking another marker every time the cap is reached.
            if message.role == .system,
               message.content == transcriptTruncationNotice {
                continue
            }
            let messageBytes = transcriptRetainedByteCount(message)
            guard messageBytes <= remainingBytes else { break }
            retainedNewestFirst.append(message)
            remainingBytes -= messageBytes
        }

        return [notice] + Array(retainedNewestFirst.reversed())
    }

    nonisolated static func transcriptRetainedByteCount(
        _ messages: [AgentRuntimeMessage]
    ) -> Int {
        messages.reduce(0) { partial, message in
            saturatingSum(partial, transcriptRetainedByteCount(message))
        }
    }

    nonisolated static func transcriptRetainedByteCount(
        _ message: AgentRuntimeMessage
    ) -> Int {
        var total = 256 // Value/array storage overhead; deliberately conservative.
        addRetainedBytes(message.content, to: &total)
        addRetainedBytes(message.reasoningContent, to: &total)
        addRetainedBytes(message.reasoningItemsJSON, to: &total)
        addRetainedBytes(message.thinkingBlocksJSON, to: &total)
        addRetainedBytes(message.anthropicContentBlocksJSON, to: &total)
        addRetainedBytes(message.providerResponseID, to: &total)
        addRetainedBytes(message.toolCallID, to: &total)
        addRetainedBytes(message.toolName, to: &total)

        for attachment in message.attachments {
            total = saturatingSum(total, transcriptRetainedByteCount(attachment))
        }
        for toolCall in message.toolCalls {
            total = saturatingSum(
                total,
                transcriptRetainedToolCallByteCount(
                    id: toolCall.id,
                    name: toolCall.name,
                    argumentsJSON: toolCall.argumentsJSON
                )
            )
        }
        return total
    }

    /// The retained bytes of one attachment, counted the same way in the
    /// transcript and in the session log (see ``ChatTurnEntry``).
    nonisolated static func transcriptRetainedByteCount(
        _ attachment: AgentRuntimeAttachment
    ) -> Int {
        var total = 128
        total = saturatingSum(total, attachment.data?.count ?? 0)
        addRetainedBytes(attachment.fileURL?.path, to: &total)
        addRetainedBytes(attachment.contentType, to: &total)
        addRetainedBytes(attachment.originalFilename, to: &total)
        return total
    }

    /// The retained bytes of one tool call, counted the same way in the
    /// transcript and in the session log (see ``ChatTurnEntry``).
    nonisolated static func transcriptRetainedToolCallByteCount(
        id: String?,
        name: String,
        argumentsJSON: String
    ) -> Int {
        var total = 96
        addRetainedBytes(id, to: &total)
        addRetainedBytes(name, to: &total)
        addRetainedBytes(argumentsJSON, to: &total)
        return total
    }

    private func synchronizeTranscriptByteCountIfNeeded() {
        guard transcriptByteCountIsStale else {
            return
        }
        synchronizeTranscriptByteCount()
    }

    private func synchronizeTranscriptByteCount() {
        transcriptRetainedByteCount = Self.transcriptRetainedByteCount(transcript)
        transcriptByteCountIsStale = false
    }

    nonisolated static func addRetainedBytes(_ text: String?, to total: inout Int) {
        total = saturatingSum(total, text?.utf8.count ?? 0)
    }

    nonisolated static func saturatingSum(_ lhs: Int, _ rhs: Int) -> Int {
        guard rhs <= Int.max - lhs else { return Int.max }
        return lhs + rhs
    }
}
