//
//  ChatSessionStateReducer+Log.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/11/26.
//

import Foundation
import ToolCore

extension ChatSessionStateReducer {
    // MARK: - Log

    /// Logs the start of `toolCall` once per turn, closing the block before
    /// it. Returns `false` when it was already logged.
    func logToolCallStarted(_ toolCall: DirectAgentToolCall) -> Bool {
        guard startedToolCallIDs.insert(toolCall.id).inserted else { return false }
        closeBlock()
        append(.toolCallStarted(toolCall))
        return true
    }

    /// Moves the streaming block to the log, as the transcript flushes it:
    /// a block that is blank stays where it is. Returns `true` when it logged
    /// the block.
    @discardableResult
    func closeBlock() -> Bool {
        let content = snapshot.turn.liveAssistantText
        let reasoning = snapshot.turn.liveThought
        guard ChatTurnBlockRules.hasBlock(assistantContent: content, reasoningContent: reasoning) else {
            return false
        }
        for kind in ChatTurnEntry.blockKinds(assistantContent: content, reasoningContent: reasoning) {
            append(kind)
        }
        snapshot.turn.liveAssistantText = ""
        snapshot.turn.liveThought = ""
        return true
    }

    /// Appends an entry attributed to the open turn.
    func append(_ kind: ChatTurnEntry.Kind) {
        append(kind, turnID: openTurn?.id)
    }

    /// The one place that assigns a sequence: appends the entry to the log
    /// and to its projection, then bounds the log. Discarding app payloads
    /// here covers both live completions and restored log entries, before
    /// either the log or its projections can keep the payload alive. A
    /// failed call keeps its output, the description of the error; every
    /// other call keeps only its display metadata. The verification evidence
    /// of a result never enters the log.
    func append(_ presentedKind: ChatTurnEntry.Kind, turnID: Int?) {
        let kind: ChatTurnEntry.Kind
        if case let .toolCallCompleted(call, result) = presentedKind {
            kind = .toolCallCompleted(
                call,
                result: defaultOrigin == .app ? result.metadataOnly(for: call) : result.withoutVerification()
            )
        } else {
            kind = presentedKind
        }
        let entry = ChatTurnEntry(sequence: nextSequence, turnID: turnID, kind: kind)
        nextSequence += 1
        let bytes = entry.retainedByteCount
        snapshot.log.append(entry)
        logByteCounts.append(bytes)
        logRetainedBytes = ChatSessionController.saturatingSum(logRetainedBytes, bytes)
        if kind.isTranscript {
            snapshot.transcript.append(entry)
        } else if kind.isActivity {
            snapshot.activity.append(entry)
        } else if kind.isNotice {
            snapshot.notices.append(entry)
            let excess = snapshot.notices.count - Self.maximumNoticeCount
            if excess > 0 {
                snapshot.notices.removeFirst(excess)
            }
        } else if kind.isFileArtifacts {
            snapshot.fileChanges.artifactHistory.append(entry)
        }
        if case let .userPrompt(text, _, _) = kind, !hasFirstPrompt {
            hasFirstPrompt = true
            firstPromptTitle = ChatSessionController.derivedSessionName(fromFirstPrompt: text)
        }
        boundLog()
    }

    /// Drops the oldest entries, whole, while the log exceeds its bound, and
    /// the projections with them.
    private func boundLog() {
        guard logRetainedBytes > maximumLogBytes else { return }
        var dropCount = 0
        var retainedBytes = logRetainedBytes
        while dropCount < logByteCounts.count, retainedBytes > maximumLogBytes {
            retainedBytes -= logByteCounts[dropCount]
            dropCount += 1
        }
        let firstRetainedSequence = snapshot.log[dropCount - 1].sequence + 1
        snapshot.log.removeFirst(dropCount)
        logByteCounts.removeFirst(dropCount)
        logRetainedBytes = retainedBytes
        snapshot.firstRetainedSequence = firstRetainedSequence
        Self.dropEntries(below: firstRetainedSequence, from: &snapshot.transcript)
        Self.dropEntries(below: firstRetainedSequence, from: &snapshot.activity)
        Self.dropEntries(below: firstRetainedSequence, from: &snapshot.notices)
        Self.dropEntries(below: firstRetainedSequence, from: &snapshot.fileChanges.artifactHistory)
    }

    private static func dropEntries(below sequence: Int, from entries: inout [ChatTurnEntry]) {
        let count = entries.prefix { $0.sequence < sequence }.count
        if count > 0 {
            entries.removeFirst(count)
        }
    }

    /// Brings the summary up to date and publishes the snapshot.
    func commit() {
        let previousSummary = snapshot.summary
        snapshot.summary.isGenerating = snapshot.turn.isGenerating
        snapshot.summary.pendingRequestCount = snapshot.pendingRequests.count
        snapshot.summary.activeChannel = snapshot.turn.isGenerating
            ? openTurn?.origin ?? defaultOrigin
            : defaultOrigin
        snapshot.summary.title = snapshot.savedSession.savedSessionName?.nilIfBlank ?? firstPromptTitle
        for continuation in subscribers.values {
            continuation.yield(snapshot)
        }
        if snapshot.summary != previousSummary {
            summaryDidChange?()
        }
    }
}
