//
//  ChatMemorySearchQuery.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 17/12/26.
//
//  The words a host searches the project memory with, and the one rule that
//  tells which entries they find (``ChatMemoryBrowser/page(offset:limit:matching:)``).
//

import Foundation

/// A search over the entries of the project memory, as the terminal's
/// `/memory` panel and the memory sidebar of a host app type it: a few words,
/// every one of which an entry must have.
///
/// An entry matches when each word occurs in its content (which holds the
/// title and the `Summary:`), in one of its tags, or in its category. The
/// comparison ignores case and diacritics (`Café` finds `cafe`), and a word
/// matches inside a longer one (`cache` finds `cached`). A query without words
/// matches every entry.
///
/// The query is a plain value: it reads no memory and writes nothing. Whoever
/// searches asks ``ChatMemoryBrowser/page(offset:limit:matching:)``, which
/// applies it to the entries of its author.
public struct ChatMemorySearchQuery: Sendable, Equatable {
    /// The most characters of the typed text the query reads: what follows is
    /// ignored.
    public static let maximumLength = 200

    /// The words of the query, each normalized (trimmed, without case and
    /// diacritics), in the order they were typed. Empty for a text without
    /// words.
    public let terms: [String]

    /// The query of `text`: its first ``maximumLength`` characters,
    /// normalized (`TextUtilities.normalizedLookupValue`) and split at the
    /// white space into the words of ``terms``.
    public init(_ text: String) {
        terms = TextUtilities
            .normalizedLookupValue(String(text.prefix(Self.maximumLength)))
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    /// The query has no words, so it matches every entry.
    public var isEmpty: Bool {
        terms.isEmpty
    }

    /// The text the words are looked up in: the content of `entry`, each of
    /// its tags, and its category, each normalized and joined by a newline (a
    /// word never spans two of them).
    public static func searchableText(of entry: MemoryEntry) -> String {
        ([entry.content] + entry.tags + [entry.category.rawValue])
            .map(TextUtilities.normalizedLookupValue)
            .joined(separator: "\n")
    }

    /// Every word of the query occurs in `searchableText`, a text built by
    /// ``searchableText(of:)``: for a caller that keeps that text of an entry
    /// and does not build it again at each search.
    public func matches(searchableText: String) -> Bool {
        terms.allSatisfy { searchableText.contains($0) }
    }

    /// `entry` matches the query: the query is ``isEmpty``, or every word
    /// occurs in the content, the tags, or the category of the entry.
    public func matches(_ entry: MemoryEntry) -> Bool {
        isEmpty || matches(searchableText: Self.searchableText(of: entry))
    }
}
