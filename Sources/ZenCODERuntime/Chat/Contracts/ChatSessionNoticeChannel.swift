//
//  ChatSessionNoticeChannel.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

/// The channel a text presenter writes a notice on. It carries the tone the
/// terminal gives the message (`writeSystemMessage`, `writeFailureMessage`, or
/// `writeMarkdownMessage`); a channel without that distinction treats the
/// first two alike, and one that does not render Markdown writes the text of
/// a ``markdown`` notice as it is.
public enum ChatSessionNoticeChannel: Sendable, Equatable {
    /// An outcome, status, list, or usage line.
    case system
    /// A refusal or an error.
    case failure
    /// Markdown (a table, a plan, a task description) that the terminal
    /// renders with its Markdown formatter.
    case markdown
}
