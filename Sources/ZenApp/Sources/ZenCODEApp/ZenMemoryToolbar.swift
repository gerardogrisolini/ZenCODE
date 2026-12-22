//
//  ZenMemoryToolbar.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTranscript
import ZenCODECore

/// The texts of a memory entry as the sidebar shows them. An entry is written
/// by agents and tools: every field is made one safe line
/// (`ZenTranscriptText.inline`), and the content is bounded and free of
/// control and bidirectional characters, with its line breaks and tabs kept.
enum ZenMemoryEntryText {
    /// One `Label: value` line of the metadata.
    struct Field: Equatable {
        let label: String
        let value: String
    }

    /// The longest summary the header shows before the view cuts it.
    static let summaryLimit = 1_000

    /// The agent of the header and of the empty state.
    static func author(_ name: String?) -> String {
        name.flatMap { ZenTranscriptText.inline($0, limit: 120) } ?? "the agent"
    }

    /// The counter of the list, for the search it was read with (`search`):
    /// `N entries` (`1 entry`) without text, and `Matches: N of M` with it
    /// (the entries the search finds, of all those of the memory), as the
    /// terminal's `/memory` search says it; `nil` without a `count`.
    static func counter(_ count: ChatMemoryCount?, search: ChatMemorySearchQuery) -> String? {
        guard let count else { return nil }
        guard !search.isEmpty else {
            return count.total == 1 ? "1 entry" : "\(count.total) entries"
        }
        return "Matches: \(count.matching) of \(count.total)"
    }

    /// The summary of the header: the whole title line (`MemoryEntry.fullTitle`).
    static func summary(of entry: MemoryEntry) -> String {
        ZenTranscriptText.inline(entry.fullTitle, limit: summaryLimit) ?? "Memory"
    }

    /// The title of the delete confirmation (`MemoryEntry.title`).
    static func title(of entry: MemoryEntry) -> String {
        ZenTranscriptText.inline(entry.title) ?? "Memory"
    }

    /// The line under the summary: the creation time, the category, and the
    /// tags (left out when there are none), joined by ` · `, as the terminal's
    /// list shows them.
    static func subtitle(of entry: MemoryEntry, timeZone: TimeZone) -> String {
        MemoryEntry.metadataLine(
            time: entry.listCreationTime(timeZone: timeZone),
            category: entry.category.rawValue,
            tags: entry.tags.compactMap { ZenTranscriptText.inline($0, limit: 80) }
        )
    }

    /// The metadata of the terminal's detail, in its order, the empty ones
    /// left out; never the embedding vector.
    static func fields(of entry: MemoryEntry, timeZone: TimeZone) -> [Field] {
        entry.metadataFields(timeZone: timeZone).compactMap { field in
            ZenTranscriptText.inline(field.value).map { Field(label: field.label, value: $0) }
        }
    }

    /// The whole content, bounded (`ZenTranscriptText.longTextLimit`), with
    /// every control, bidirectional, or joining character but the line breaks
    /// and the tabs turned into a space.
    static func content(of entry: MemoryEntry) -> String {
        let bounded = ZenTranscriptText.bounded(entry.content, limit: ZenTranscriptText.longTextLimit)
        var output = ""
        output.reserveCapacity(bounded.utf8.count)
        for character in bounded {
            if character.isNewline {
                output.append("\n")
                continue
            }
            if character == "\t" {
                output.append(character)
                continue
            }
            output.append(TextSafety.hasUnsafeScalar(character) ? " " : character)
        }
        return output
    }
}

/// What the toolbar's Memory button says, apart from the view.
enum ZenMemoryToolbarLogic {
    /// The help of the button: what a click does.
    static func help(isPresented: Bool) -> String {
        isPresented
            ? "Hide the memory sidebar (/memory)"
            : "Show the memory sidebar (/memory)"
    }
}

/// The toolbar button that shows and hides the memory sidebar
/// (``ZenWindowSession/toggleMemorySidebar()``, the bare `/memory`), without a
/// badge. It reads whether the memory shows in its own body, so a toggle does
/// not rebuild the toolbar. Like the Artifacts button it stays enabled while a
/// turn runs and leaves the selected tab as it is.
struct ZenMemoryToolbarButton: View {
    let session: ZenWindowSession

    var body: some View {
        Button {
            session.toggleMemorySidebar()
        } label: {
            Label("Memory", systemImage: "book.closed")
        }
        .help(ZenMemoryToolbarLogic.help(isPresented: session.isMemorySidebarPresented))
    }
}
