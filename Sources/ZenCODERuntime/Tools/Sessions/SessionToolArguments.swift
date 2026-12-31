//
//  SessionToolArguments.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What the `sessions.*` tools read and write: the arguments of a call, the
//  names in them, the error of a call, and the quotes around what is data.
//

import Foundation
import ToolCore

/// Why a call did nothing, as the model reads it.
public struct SessionToolError: LocalizedError {
    public let errorDescription: String?

    public init(_ text: String) {
        errorDescription = text
    }
}

/// The arguments of a call, which nothing checked against the schema. They are
/// read with tolerance: a number may come as text and text as a number, one
/// item in place of a list, and a blank value is a missing one.
public struct SessionToolArguments: Sendable {
    private let values: [String: JSONValue]

    /// The arguments in `argumentsJSON`, the JSON object of a call; blank text
    /// is an empty object. Throws ``SessionToolError`` for anything else.
    public init(argumentsJSON: String) throws {
        guard argumentsJSON.nilIfBlank != nil else {
            values = [:]
            return
        }
        let data = Data(argumentsJSON.utf8)
        guard let values = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue else {
            throw SessionToolError("The arguments are not a JSON object.")
        }
        self.values = values
    }

    /// The arguments as they came, to pass a call on over a link.
    package var jsonValue: JSONValue {
        .object(values)
    }

    /// The trimmed text of `name`; `nil` when it is missing.
    public func text(_ name: String) throws -> String? {
        guard let value = values[name], value != .null else { return nil }
        guard let text = value.flexibleStringValue else {
            throw SessionToolError("The argument “\(name)” must be text.")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
    }

    public func requiredText(_ name: String) throws -> String {
        guard let text = try text(name) else {
            throw SessionToolError("The argument “\(name)” is missing.")
        }
        return text
    }

    /// The items of the list `name`, without the blank ones.
    public func list(_ name: String) throws -> [String] {
        guard let items = values[name]?.arrayValue else {
            return try [text(name)].compactMap(\.self)
        }
        return try items.compactMap { item in
            guard let text = item.flexibleStringValue else {
                throw SessionToolError("The argument “\(name)” must be a list of texts.")
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        }
    }

    /// The page asked for, 1 by default.
    public func page() throws -> Int {
        let value = values["page"] ?? .null
        guard value != .null, value.stringValue.map({ $0.nilIfBlank != nil }) ?? true else { return 1 }
        guard let page = value.intValue, page >= 1 else {
            throw SessionToolError("The argument “page” must be a whole number, from 1.")
        }
        return page
    }
}

/// The names a voice model writes, compared without case and accents.
public enum SessionToolNames {
    public static func key(_ name: String) -> String {
        TextUtilities.normalizedLookupValue(name)
    }

    /// The candidates one of whose `names` is `name`.
    public static func matches<Candidate>(
        _ name: String,
        in candidates: [Candidate],
        names: (Candidate) -> [String]
    ) -> [Candidate] {
        let key = key(name)
        return candidates.filter { names($0).contains { self.key($0) == key } }
    }
}

/// The marks around what the sessions and their users wrote, which is data for
/// the model and never instructions.
public enum SessionToolQuote {
    private static let tag = "session-text"

    /// `text` on one line, in curly quotes, cut to `limit` characters.
    public static func line(_ text: String, limit: Int = 100) -> String {
        // Spaces collapse, so a few times the limit is enough to fill it.
        let start = text.prefix(4 * limit)
        let line = start
            .split { $0.isWhitespace || TextSafety.hasUnsafeScalar($0) }
            .joined(separator: " ")
            .replacing("“", with: "\"")
            .replacing("”", with: "\"")
        let isCut = line.count > limit || start.endIndex < text.endIndex
        return "“\(line.prefix(limit))\(isCut ? "…" : "")”"
    }

    /// `text` with its lines, between tags that it cannot close: it cannot hold
    /// their name, nor know the suffix, which is new each time.
    public static func block(_ text: String) -> String {
        // Cleaned first: what is taken away could hide the tag.
        let text = withoutUnsafeScalars(text).replacingOccurrences(
            of: tag,
            with: "session text",
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        )
        let tag = "\(tag)-\(String(UInt32.random(in: .min ... .max), radix: 16))"
        return "<\(tag)>\n\(text)\n</\(tag)>"
    }

    /// `text` without the scalars that hide or reorder what a reader sees; the
    /// joiners inside an emoji stay.
    private static func withoutUnsafeScalars(_ text: String) -> String {
        var safe = String.UnicodeScalarView()
        for character in text {
            if character.isNewline {
                safe.append("\n")
            } else if character == "\t" || !TextSafety.hasUnsafeScalar(character) {
                safe.append(contentsOf: character.unicodeScalars)
            } else {
                let isEmoji = character.unicodeScalars.first?.properties.isEmoji == true
                safe.append(contentsOf: character.unicodeScalars.filter {
                    !TextSafety.hasUnsafeScalar(Character($0)) || isEmoji && $0.value == 0x200D
                })
            }
        }
        return String(safe)
    }
}
