//
//  TerminalVoiceReadingFocus.swift
//  ZenCODE
//
//  What `/voice` reads aloud on a model without live voice: the main chat, or
//  the sub-agent whose detail is open.
//

import Foundation
import ZenCODERuntime

/// The source of the blocks the terminal hands to
/// ``VoiceModeSession/readAnswerAloud(_:)``: the main chat, or, while the
/// `/subagent` panel shows an agent's detail, that agent instead. The agent
/// list is not an agent: it reads the main chat. Nothing skipped is read
/// later, and live voice, which reads nothing through here, is never touched.
@ChatSessionActor
final class TerminalVoiceReadingFocus {
    private let session: VoiceModeSession
    /// The agent whose blocks are read instead of the main chat's; `nil`
    /// while the main chat is read.
    private(set) var agentID: String?

    init(session: VoiceModeSession) {
        self.session = session
    }

    /// Reads `agentID`'s blocks from now on (`nil`: the main chat's). A
    /// change stops what the reader still reads or has queued
    /// (``VoiceModeSession/interruptReading()``, never live voice). The
    /// source changes before the interruption is awaited, with no suspension
    /// in between: a block of the old source is no longer queued, and one of
    /// the new source is queued behind the interruption.
    func focus(on agentID: String?) async {
        guard agentID != self.agentID else { return }
        self.agentID = agentID
        await session.interruptReading()
    }

    /// Queues a completed block of the main chat, unless an agent's detail
    /// is read instead.
    func readMainChatBlock(_ text: String) async {
        guard agentID == nil else { return }
        await session.readAnswerAloud(text)
    }

    /// Queues a completed block of the sub-agent `agentID`, only while its
    /// detail is the one read.
    func readSubAgentBlock(_ text: String, agentID: String) async {
        guard self.agentID == agentID else { return }
        await session.readAnswerAloud(text)
    }
}
