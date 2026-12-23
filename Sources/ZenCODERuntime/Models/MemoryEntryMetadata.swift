//
//  MemoryEntryMetadata.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

/// Structured fields derived from a journal entry's human-readable content.
///
/// Metadata remains embedded in `MemoryEntry.content`; graph entries need no
/// separate persisted metadata fields.
///
/// The body is free text, so a line named `timestamp:` or `updated:` can also be
/// a key of a quoted configuration. At the top of the content, above any other
/// line, such a line is the entry's annotation whatever its value; further down
/// only a journal timestamp (`yyyy-MM-dd HH:mm Zone`) counts, for the entries
/// saved with `Summary:` or a title first.
nonisolated struct MemoryEntryMetadata: Sendable {
    let timestamp: String?
    let updated: String?
    let summary: String?
    let state: String?
    let next: String?
    /// The line of the content that carries `timestamp` when it is in the
    /// header, the journal fields at the top of the content; `nil` when the
    /// entry has no timestamp or only one found in its body.
    let headerTimestampIndex: Int?

    init(content: String) {
        let (fields, headerTimestampIndex) = Self.fields(in: content)
        self.headerTimestampIndex = headerTimestampIndex
        timestamp = fields["timestamp"]
        updated = fields["updated"]
        summary = fields["summary"]
        state = fields["state"]
        next = fields["next"]
    }

    private static let recognizedFieldNames: Set<String> = [
        "timestamp",
        "updated",
        "summary",
        "state",
        "next",
    ]

    /// Whether `line` is one of the journal's timestamp annotations
    /// (`Timestamp:` / `Updated:`), which never make a useful title.
    static func isTimestampLine(_ line: String) -> Bool {
        let lowered = line.trimmingCharacters(in: .whitespaces).lowercased()
        return lowered.hasPrefix("timestamp:") || lowered.hasPrefix("updated:")
    }

    /// `Summary:` when present, otherwise the first line that is not a
    /// timestamp annotation; `nil` when the content has no such line.
    static func titleLine(of content: String) -> String? {
        let metadata = MemoryEntryMetadata(content: content)
        if let summary = metadata.summary {
            return summary
        }
        return content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !isTimestampLine($0) }
    }

    private static func fields(
        in content: String
    ) -> (values: [String: String], headerTimestampIndex: Int?) {
        var result: [String: String] = [:]
        var headerTimestampIndex: Int?
        // Whether only annotations, and only journal fields, came before.
        var isTop = true
        var isHeader = true
        for (index, line) in content.components(separatedBy: .newlines).enumerated()
        where !line.allSatisfy(\.isWhitespace) {
            guard let (name, value) = field(in: line), recognizedFieldNames.contains(name) else {
                isTop = false
                isHeader = false
                continue
            }
            let isAnnotation = name == "timestamp" || name == "updated"
            // Legacy notes may start with Summary before the date. State and
            // Next, however, introduce the body even if it contains only keys
            // whose names happen to be journal fields.
            if name == "state" || name == "next" { isHeader = false }
            isTop = isTop && isAnnotation
            guard result[name] == nil,
                  !isAnnotation || isTop || date(fromTimestamp: value) != nil else {
                continue
            }
            result[name] = value
            if name == "timestamp", isHeader {
                headerTimestampIndex = index
            }
        }
        return (result, headerTimestampIndex)
    }

    /// `line` read as `Name: value`, with the name lowercased; `nil` without a
    /// colon or a value.
    private static func field(in line: String) -> (name: String, value: String)? {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separator = line.firstIndex(of: ":") else {
            return nil
        }
        let value = line[line.index(after: separator)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            return nil
        }
        let name = line[..<separator]
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return (name, value)
    }

    /// Whether `line` is an `Updated:` annotation as `memory.update` writes it:
    /// a journal timestamp and nothing after its zone.
    static func isUpdatedAnnotation(_ line: String) -> Bool {
        guard let (name, value) = field(in: line), name == "updated" else { return false }
        return value.split(separator: " ").count <= 3 && date(fromTimestamp: value) != nil
    }
}

extension GraphEntry {
    var metadata: MemoryEntryMetadata {
        MemoryEntryMetadata(content: content)
    }
}

extension MemoryEntryMetadata {
    /// Parses a journal `Timestamp:` value back into a `Date`. Returns `nil`
    /// when it is not in the journal's `yyyy-MM-dd HH:mm ZoneID` shape.
    static func date(fromTimestamp timestamp: String) -> Date? {
        let components = timestamp.split(separator: " ", omittingEmptySubsequences: true)
        guard components.count >= 2 else {
            return nil
        }
        let dateAndTime = components.prefix(2).joined(separator: " ")
        let zoneIdentifier = components.count >= 3 ? String(components[2]) : nil

        let timeZone = zoneIdentifier.flatMap { TimeZone(identifier: $0) }
            ?? TimeZone(abbreviation: zoneIdentifier ?? "")
            ?? .current
        return MemoryTimestampFormatting.date(from: dateAndTime, timeZone: timeZone)
    }
}
