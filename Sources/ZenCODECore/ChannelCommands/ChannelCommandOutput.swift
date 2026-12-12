//
//  ChannelCommandOutput.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  What a channel command shows while it runs, and what the channel does
//  once it ended.
//

import Foundation
import ZenCODERuntime

/// One piece of what a channel command shows, in the order it shows it: the
/// terminal's system and failure messages, and the session notices of an
/// operation the command ran on the controller.
///
/// The texts are the terminal's, without their trailing line breaks; an
/// empty text is never sent.
public enum ChannelCommandOutput: Sendable, Equatable {
    /// An outcome, a status, a report, or a usage line.
    case message(String)
    /// A refusal or an error.
    case failure(String)
    /// The closing notices of an operation the command ran on the controller
    /// (a tool selection), for the channel to present as it presents the
    /// notices of the shared commands.
    case notices([ChatSessionNotice])
}

/// Receives what a channel command shows, in order, while it runs.
public typealias ChannelCommandOutputSink = @Sendable (ChannelCommandOutput) async -> Void

/// What the channel does once a channel command ended.
public enum ChannelCommandFollowUp: Sendable, Equatable {
    /// Nothing more.
    case none
    /// Runs this prompt as one the operator typed.
    case runPrompt(String)
    /// Puts this prompt in the operator's draft, to complete and send.
    case prefillPrompt(String)
}

extension ChannelCommandOutput {
    /// `text` without its trailing line breaks.
    static func trimmingTrailingNewlines(_ text: String) -> String {
        var trimmed = Substring(text)
        while let last = trimmed.last, last.isNewline {
            trimmed = trimmed.dropLast()
        }
        return String(trimmed)
    }
}

/// Sends a channel command's texts, in the terminal's words, to its sink:
/// without their trailing line breaks, and never an empty one.
struct ChannelCommandWriter: Sendable {
    let output: ChannelCommandOutputSink

    func message(_ text: String) async {
        let text = ChannelCommandOutput.trimmingTrailingNewlines(text)
        guard !text.isEmpty else { return }
        await output(.message(text))
    }

    func failure(_ text: String) async {
        let text = ChannelCommandOutput.trimmingTrailingNewlines(text)
        guard !text.isEmpty else { return }
        await output(.failure(text))
    }

    func notices(_ notices: [ChatSessionNotice]) async {
        guard !notices.isEmpty else { return }
        await output(.notices(notices))
    }
}
