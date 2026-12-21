//
//  ChatMemorySearchQuery.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 17/12/26.
//
//  The text a host searches the project memory with: the query it passes to
//  ``ChatMemoryBrowser/search(_:)``, which runs the search of `memory.search`.
//

import Foundation

/// A search over the entries of the project memory, as the terminal's
/// `/memory` panel and the memory sidebar of a host app type it: the query
/// they pass to ``ChatMemoryBrowser/search(_:)``, which runs the same search
/// as the `memory.search` tool.
///
/// The query holds only the text to search: the first ``maximumLength``
/// characters of what was typed, each run of white space (newlines and tabs
/// included) reduced to one space, with none at either end. Case and
/// diacritics are kept as typed: the keyword ranking and the embedding of
/// `memory.search` work on the original text. A text of white space only
/// gives an empty query (``isEmpty``).
///
/// The query is a plain value: it reads no memory and writes nothing. A host
/// that types waits ``typingDelay`` after the last key before it searches,
/// and lists at most ``resultLimit`` entries of the answer.
public struct ChatMemorySearchQuery: Sendable, Equatable {
    /// The most characters of the typed text the query reads: what follows is
    /// ignored.
    public static let maximumLength = 200

    /// How long a host that types waits after the last key before it
    /// searches, so that a search does not start at each key.
    public static let typingDelay: Duration = .milliseconds(250)

    /// The most entries a search lists: the most `memory.search` returns in
    /// one call.
    public static let resultLimit = MemoryTool.maximumLimit

    /// The text passed to `memory.search`: the first ``maximumLength``
    /// characters of the typed text, each run of white space reduced to one
    /// space, with none at either end. Empty for a text without anything but
    /// white space.
    public let text: String

    /// The query of `text`, the text a host typed: its first
    /// ``maximumLength`` characters, each run of white space (newlines and
    /// tabs included) reduced to one space, with none at either end. Case and
    /// diacritics are kept.
    public init(_ text: String) {
        self.text = text
            .prefix(Self.maximumLength)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// The query has no text: ``ChatMemoryBrowser/search(_:)`` finds no entry
    /// for it.
    public var isEmpty: Bool {
        text.isEmpty
    }
}
