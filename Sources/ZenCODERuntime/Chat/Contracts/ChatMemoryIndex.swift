//
//  ChatMemoryIndex.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The read-only index of the project memory that `/memory` shows.
//

import Foundation

/// The project memory of the selected agent as `/memory` lists it without an
/// interactive host: the newest entries, archived ones included and marked
/// (``Entry/isArchived``), as the interactive panel lists them; read-only, with
/// the title and the identifying metadata of each, never its full content and
/// never its embedding vector.
///
/// The text of an entry is written by agents and tools, so every text field is
/// made terminal-safe (``SharedChatMentionParser/terminalSafeText(_:)``: no
/// escape sequence, no bidirectional override), reduced to one line, and
/// bounded. The initializers apply it, so the text is safe whoever builds the
/// value.
public struct ChatMemoryIndex: Sendable, Equatable {
    /// One entry of the index.
    public struct Entry: Sendable, Equatable {
        public let id: UUID
        /// The entry's summary line.
        public let title: String
        public let category: MemoryCategory
        public let tags: [String]
        /// The `Timestamp:` line of the entry, if it has one.
        public let timestamp: String?
        /// The `Updated:` line of the entry, if it has one.
        public let updated: String?
        /// The entry is archived: it is no longer recalled, and the text index
        /// marks it with ``ChatMemoryIndex/archivedLabel``.
        public let isArchived: Bool

        package init(
            id: UUID,
            title: String,
            category: MemoryCategory,
            tags: [String] = [],
            timestamp: String? = nil,
            updated: String? = nil,
            isArchived: Bool = false
        ) {
            self.id = id
            self.isArchived = isArchived
            self.title = ChatMemoryIndex.line(title) ?? "Memory"
            self.category = category
            self.tags = tags
                .compactMap { ChatMemoryIndex.line($0) }
                .prefix(ChatMemoryIndex.maximumTagCount)
                .map { $0 }
            self.timestamp = timestamp.flatMap { ChatMemoryIndex.line($0) }
            self.updated = updated.flatMap { ChatMemoryIndex.line($0) }
        }

        /// The index line of `entry`: its title, category, tags, dates, and
        /// whether it is archived.
        package init(_ entry: MemoryEntry) {
            let metadata = entry.metadata
            self.init(
                id: entry.id,
                title: entry.title,
                category: entry.category,
                tags: entry.tags,
                timestamp: metadata.timestamp,
                updated: metadata.updated,
                isArchived: entry.isArchived
            )
        }
    }

    /// The longest line of a field, in characters: the bound of an entry
    /// title (``MemoryEntry/title``).
    static let maximumLineLength = 80
    /// The most tags an index entry lists.
    static let maximumTagCount = 12
    /// The indicator of an archived entry, in the text index and in the
    /// interactive panel (`TerminalMemoryPanelController.archivedLabel`).
    package static let archivedLabel = "Archived"

    /// The agent whose entries these are: the name of the selected profile,
    /// or the author of a session without one (`MemoryAuthorScope`).
    public let author: String
    /// The newest entries, archived ones included, newest first.
    public let entries: [Entry]
    /// The agent has more entries than ``entries`` lists.
    public let hasMore: Bool

    package init(author: String, entries: [Entry], hasMore: Bool = false) {
        self.author = Self.line(author) ?? MemoryAuthorScope.fallbackAuthor
        self.entries = entries
        self.hasMore = hasMore
    }

    /// `text` made terminal-safe, on one line, and cut to
    /// ``maximumLineLength`` characters with an ellipsis; `nil` when nothing
    /// is left.
    static func line(_ text: String) -> String? {
        let line = SharedChatMentionParser.terminalSafeText(text)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !line.isEmpty else {
            return nil
        }
        guard line.count > maximumLineLength else {
            return line
        }
        return String(line.prefix(maximumLineLength - 3))
            .trimmingCharacters(in: .whitespaces) + "..."
    }
}
