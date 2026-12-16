//
//  MemoryEntry+Metadata.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  What a host that lists memory entries shows about each one: the metadata of
//  its detail and the row under its summary. The text is the entry's own; a
//  host makes it safe to show.
//

import Foundation

extension MemoryEntry {
    /// The word that marks an archived entry: the `Status` of its detail, the
    /// indicator of the text index of `/memory`, and the one of the
    /// interactive panel (in the header of an entry's detail and, without
    /// colors, in its row of the list).
    package static let archivedLabel = "Archived"

    /// One `Label: value` line of the metadata of an entry's detail.
    public struct MetadataField: Sendable, Equatable {
        public let label: String
        public let value: String
    }

    /// The metadata of the entry's detail, in the order a host shows it: ID,
    /// status (`Archived` or `Active`), category, author, tags, source, trust,
    /// confidence, access count, the creation and last change in `timeZone`
    /// (``MemoryService/timestampString(_:timeZone:)``), and the embedding
    /// model. The fields without a value are left out; the embedding vector is
    /// never one.
    public func metadataFields(timeZone: TimeZone) -> [MetadataField] {
        var fields: [MetadataField] = []
        func add(_ label: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            fields.append(MetadataField(label: label, value: value))
        }
        add("ID", id.uuidString)
        add("Status", isArchived ? Self.archivedLabel : "Active")
        add("Category", category.rawValue)
        add("Author", author)
        add("Tags", tags.isEmpty ? nil : tags.joined(separator: ", "))
        add("Source", source)
        add("Trust", trust)
        add("Confidence", String(format: "%.2f", Double(confidence)))
        add("Access count", String(accessCount))
        add("Created", MemoryService.timestampString(createdAt, timeZone: timeZone))
        add("Updated", MemoryService.timestampString(updatedAt, timeZone: timeZone))
        add("Embedding model", embeddingModel)
        return fields
    }

    /// The creation time as a list of entries shows it: the journal timestamp
    /// in `timeZone` without the zone's name that follows it.
    public func listCreationTime(timeZone: TimeZone) -> String {
        let stamp = MemoryService.timestampString(createdAt, timeZone: timeZone)
        let suffix = " " + timeZone.identifier
        return stamp.hasSuffix(suffix) ? String(stamp.dropLast(suffix.count)) : stamp
    }

    /// The row under the summary of an entry in a list: its creation time
    /// (``listCreationTime(timeZone:)``), its category, its tags joined by `, `
    /// (left out when there are none), and then `trailing`, each part joined by
    /// ` · `. The parts are the texts a host already made safe to show.
    public static func metadataLine(
        time: String,
        category: String,
        tags: [String],
        trailing: [String] = []
    ) -> String {
        var parts = [time, category]
        if !tags.isEmpty {
            parts.append(tags.joined(separator: ", "))
        }
        parts.append(contentsOf: trailing)
        return parts.joined(separator: " · ")
    }
}
