//
//  AgentSpokenContext.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/01/27.
//

import Foundation

/// What a model is told about a request that was made by voice, the words of the
/// conversation that led to it included.
///
/// It travels with the prompt, or with the live message, that it is about
/// (`AgentRuntimeMessage.turnAddition`), so the model reads it again with every
/// later request of the session: without it the provider would have to read the
/// conversation anew. The words of a call are never written to disk, though, so
/// the text is marked, and a saved session is built without it
/// (``AgentRuntimeMessage/withoutSpokenContext``).
enum AgentSpokenContext {
    private static let opening = "<spoken-context>"
    private static let closing = "</spoken-context>"

    static func marked(_ text: String) -> String {
        "\(opening)\n\(text)\n\(closing)"
    }

    /// `text` without what ``marked(_:)`` made, which ends at the last mark: the
    /// words of a call may hold one too.
    static func removed(from text: String) -> String {
        guard let start = text.range(of: opening) else {
            return text
        }
        let rest = text[start.upperBound...]
        let end = rest.range(of: closing, options: .backwards)?.upperBound ?? rest.endIndex
        let parts = [text[..<start.lowerBound], rest[end...]]
        return parts
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}
