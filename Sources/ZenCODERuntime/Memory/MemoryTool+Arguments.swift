//
//  MemoryTool+Arguments.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Parsing of the arguments the memory tools accept.
//

import Foundation
import ToolCore

extension MemoryTool {
    static func parsedContent(from arguments: [String: JSONValue]) -> String? {
        let content = arguments["content"]?.stringValue
            ?? arguments["text"]?.stringValue
            ?? arguments["note"]?.stringValue
        return MemoryContent.normalized(content ?? "").isEmpty ? nil : content
    }

    /// A `tags` or `category` argument that is present but not what the schema
    /// asks for. The description is written for the model that passed it: an
    /// ignored filter would answer unfiltered, and ignored tags would clear the
    /// ones an entry has.
    enum ArgumentError: LocalizedError, Equatable {
        case invalidTags(tool: String)
        case invalidCategory(tool: String)

        var errorDescription: String? {
            switch self {
            case let .invalidTags(tool):
                return "\(tool): tags must be an array of non-blank strings, for example [\"release\"]; nothing was done. "
                    + "Omit tags to leave them out."
            case let .invalidCategory(tool):
                let names = MemoryCategory.allCases.map(\.rawValue).joined(separator: ", ")
                return "\(tool): category must be one of \(names); nothing was done. Omit category to leave it out."
            }
        }
    }

    /// The `tags` argument, trimmed, lowercased and without repetitions. `nil`
    /// when it is absent or `null`, how a client spells an optional it leaves
    /// out; an explicit empty array stays empty, which `memory.update` reads as
    /// "remove every tag". Anything else that is not an array of non-blank
    /// strings throws.
    static func parsedTags(from arguments: [String: JSONValue], tool: String) throws -> [String]? {
        let rawTags: [JSONValue]
        switch arguments["tags"] {
        case nil, .null?:
            return nil
        case let .array(values)?:
            rawTags = values
        case .some:
            throw ArgumentError.invalidTags(tool: tool)
        }
        var seen = Set<String>()
        return try rawTags.compactMap { value -> String? in
            guard let tag = value.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
                  !tag.isEmpty else {
                throw ArgumentError.invalidTags(tool: tool)
            }
            return seen.insert(tag).inserted ? tag : nil
        }
    }

    /// The `category` argument, compared without regard to case or surrounding
    /// whitespace. `nil` when it is absent, `null` or blank, the ways a client
    /// spells an optional it leaves out; any other value outside the enum
    /// throws.
    static func parsedCategory(from arguments: [String: JSONValue], tool: String) throws -> MemoryCategory? {
        switch arguments["category"] {
        case nil, .null?:
            return nil
        case let .string(value)?:
            let name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !name.isEmpty else { return nil }
            guard let category = MemoryCategory(rawValue: name) else {
                throw ArgumentError.invalidCategory(tool: tool)
            }
            return category
        case .some:
            throw ArgumentError.invalidCategory(tool: tool)
        }
    }

    /// Read/search narrowing: every listed tag is required; `category` is
    /// exact.
    static func parsedFilter(from arguments: [String: JSONValue], tool: String) throws -> MemoryEntryFilter {
        try MemoryEntryFilter(
            tags: parsedTags(from: arguments, tool: tool) ?? [],
            category: parsedCategory(from: arguments, tool: tool)
        )
    }

    static func parsedOffset(from arguments: [String: JSONValue]) -> Int {
        let raw = arguments["offset"]?.numberValue ?? 0
        guard raw.isFinite, raw > 0 else { return 0 }
        return Int(exactly: min(raw, 1_000_000).rounded(.towardZero)) ?? 0
    }

    /// Prepends the journal `Timestamp:` annotation when the author omitted it,
    /// reporting whether it actually generated one. A `timestamp:` line of the
    /// body is not the annotation (see ``MemoryEntryMetadata``).
    static func contentWithTimestampIfNeeded(
        _ content: String,
        context: MemoryToolContext
    ) -> (content: String, generatedTimestamp: Bool) {
        guard !headerContainsTimestamp(content) else {
            return (content, false)
        }

        let stamped = """
        \(MemoryAutoTimestamp.line(for: context.currentDate, timeZone: context.currentTimeZone))
        \(content)
        """
        return (stamped, true)
    }

    private static func headerContainsTimestamp(_ content: String) -> Bool {
        MemoryEntryMetadata(content: content).headerTimestampIndex != nil
    }

    static func parsedIncludeArchived(from arguments: [String: JSONValue]) -> Bool {
        arguments["includeArchived"]?.boolValue
            ?? arguments["include_archived"]?.boolValue
            ?? false
    }

    static func parsedDetail(from arguments: [String: JSONValue]) -> RenderDetail {
        let rawValue = arguments["detail"]?.stringValue
            ?? arguments["mode"]?.stringValue
            ?? RenderDetail.full.rawValue
        return RenderDetail(rawValue: rawValue.lowercased()) ?? .full
    }

    /// The most entries `memory.read` and `memory.search` return in one call:
    /// the `limit` argument is clamped to `1...maximumLimit`.
    static let maximumLimit = 50

    static func parsedLimit(from arguments: [String: JSONValue]) -> Int {
        let rawLimit = arguments["limit"]?.numberValue ?? 8
        guard rawLimit.isFinite else {
            return 8
        }
        let clampedLimit = min(max(rawLimit, 1), Double(maximumLimit))
        return Int(exactly: clampedLimit.rounded(.towardZero)) ?? 8
    }
}
