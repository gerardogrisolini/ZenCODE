//
//  DS4HintsNote.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Programming-hints notes in a DS4 context. ZenCODE no longer turns hints
//  on (`/ds4 hints` was removed), so a note can only be in a context restored
//  from a KV checkpoint saved while that command existed: the checkpoint
//  trailer carries it on its user message (`DS4MessageKeys.hintsNote`) and
//  the renderer emits it before that message, so the restored KV still
//  matches. Such a context is told that hints are disabled, once, at the next
//  conversation boundary, and again after a compaction that may have kept an
//  older note in its tail: ds4-agent's `agent_hints` (ds4_agent.c:124-134,
//  1480-1534) with hints off.
//

import Foundation

/// Texts of the hints notes (ds4_agent.c:1508-1510), verbatim.
enum DS4HintsNotes {
    /// Sent when the context may still ask for hints.
    static let disabled = "Programming hints are disabled. Do not produce teaching asides; "
        + "continue the task normally.\n"
}

/// What the hints notes in a session's context last stated.
struct DS4HintsState: Sendable, Equatable {
    enum Applied: Sendable, Equatable {
        /// No note was ever recorded.
        case unset
        /// The last note recorded says hints are disabled.
        case off
        /// The context may hold an old note asking for hints (after a restore
        /// or a compaction).
        case unknown
    }

    var applied: Applied = .unset

    /// `agent_hints_note` with hints off: the note to record at this
    /// boundary, if any. Mutates the state only when it returns a note, so
    /// asking twice is safe.
    mutating func nextNote() -> String? {
        guard applied == .unknown else {
            return nil
        }
        applied = .off
        return DS4HintsNotes.disabled
    }

    /// `agent_hints_compacted`: the context was compacted or replaced; the
    /// retained tail may still contain an old note.
    mutating func contextCompacted() {
        if applied != .unset {
            applied = .unknown
        }
    }

    /// A restored transcript carries hints notes of an earlier run: the next
    /// boundary states that hints are off.
    mutating func contextRestoredWithNotes() {
        applied = .unknown
    }
}
