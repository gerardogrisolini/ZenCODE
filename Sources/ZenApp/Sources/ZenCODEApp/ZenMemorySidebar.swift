//
//  ZenMemorySidebar.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The memory sidebar of a window, in the place of the artifacts sidebar: the
//  project memory of the session's agent, newest first (by relevance with a
//  search), archived entries included, loaded a page at a time as the list
//  scrolls (a search at once), one collapsed card per entry with its content,
//  its metadata, and the writes the session's grant allows, and the toolbar
//  button that shows and hides it.
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTheme
import ZenAppTranscript
import ZenCODECore

/// The project memory of a window's session (``ZenWindowSession/memorySidebar``),
/// in the style of the artifacts sidebar: a plain list with a sticky
/// `Memory · <agent>` header and one ``ZenMemoryEntryCard`` per entry. While
/// more entries follow, the last row is a footer whose appearance reads the
/// next page; a page that fails shows its error and Retry there.
///
/// A search field sits under the list, in every state (loading, error, empty,
/// list), as the filter of the sessions sidebar does: the text typed searches
/// the memory as the `memory.search` tool does
/// (``ZenMemorySidebarModel/setQuery(_:)``), and the list shows the entries
/// found, by relevance, in one answer with no pages, and keeps following the
/// memory. Its trailing side counts the entries of the memory, or the matches
/// of the search (``ZenMemorySidebarModel/count``).
///
/// The sidebar reads and follows the memory only while it shows
/// (``ZenMemorySidebarLifecycle``): it reads the list again when it appears
/// and when the session changes scope (a new or loaded session, another
/// agent), and follows every change of the memory meanwhile. The text of the
/// search field belongs to the window's model and stays when the sidebar hides
/// and shows again.
struct ZenMemorySidebar: View {
    let session: ZenWindowSession

    var body: some View {
        ZenMemorySidebarList(model: session.memorySidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ZenMemorySearchField(model: session.memorySidebar)
            }
            .modifier(ZenMemorySidebarLifecycle(session: session))
    }
}

/// What the memory sidebar reads for: whether it shows, and the scope of the
/// session it reads (the incarnation's epoch, the agent, the folder). A
/// change of any of them reads the list again.
struct ZenMemorySidebarScope: Hashable {
    let isPresented: Bool
    let epoch: UInt64?
    let agentName: String?
    let workspace: URL
}

/// Runs ``ZenMemorySidebarModel/run()`` while the memory sidebar shows, again
/// for every new scope (``ZenMemorySidebarScope``), and stops it when the
/// sidebar hides or shows the artifacts. A modifier of its own, so the status
/// it reads (the agent's name) is read by its body alone, not by the list's.
private struct ZenMemorySidebarLifecycle: ViewModifier {
    let session: ZenWindowSession

    func body(content: Content) -> some View {
        let scope = ZenMemorySidebarScope(
            isPresented: session.isMemorySidebarPresented,
            epoch: session.epoch,
            agentName: session.status.agentName,
            workspace: session.workspace
        )
        let model = session.memorySidebar
        content.task(id: scope) {
            guard scope.isPresented else { return }
            await model.run()
        }
    }
}

/// The list of the memory sidebar, or its loading, empty, or error state, in
/// the words and colors of the artifacts sidebar. With a search, the empty
/// state says that no entry matches the search the list was read with
/// (``ZenMemorySidebarModel/listedSearch``, not the text just typed). The
/// spinner shows while the first page is read, but not while a search reads
/// (``ZenMemorySidebarModel/isSearching``): an empty result stays on screen
/// until the answer replaces it, instead of flashing a spinner at every pause
/// in the typing.
private struct ZenMemorySidebarList: View {
    let model: ZenMemorySidebarModel

    @Environment(\.zenPalette) private var palette

    /// The insets of the artifacts sidebar's rows.
    private static let rowInsets = EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)

    var body: some View {
        let author = ZenMemoryEntryText.author(model.authorDisplayName)
        if let error = model.loadError {
            placeholder(ZenTranscriptText.inline(error) ?? "The memory could not be read.", color: palette.failureMessage)
        } else if model.entries.isEmpty {
            if !model.hasLoaded || (model.isLoading && !model.isSearching) {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading…")
                        .font(.callout)
                        .foregroundStyle(palette.systemMessage)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                placeholder(
                    model.listedSearch.isEmpty
                        ? "No memory entries for \(author) in this workspace."
                        : "No memory entries match the search.",
                    color: palette.systemMessage
                )
            }
        } else {
            List {
                Section(header: ZenMemorySidebarHeader(author: author).listRowInsets(Self.rowInsets)) {
                    if let status = model.status, status.entryID == nil {
                        ZenMemoryStatusText(status: status)
                            .listRowInsets(Self.rowInsets)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(model.entries) { entry in
                        ZenMemoryEntryCard(entry: entry, model: model)
                            .listRowInsets(Self.rowInsets)
                            .listRowSeparator(.hidden)
                    }
                    if model.hasMore {
                        // A new identity for every page added, so a footer
                        // still on screen appears again and reads the next one.
                        ZenMemoryListFooter(model: model)
                            .id(model.pageSerial)
                            .listRowInsets(Self.rowInsets)
                            .listRowSeparator(.hidden)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    /// A centered message in place of the list, with the status of a write
    /// that read the list again under it.
    private func placeholder(_ text: String, color: Color) -> some View {
        VStack(spacing: 8) {
            Text(text)
                .font(.callout)
                .foregroundStyle(color)
                .multilineTextAlignment(.center)
            if let status = model.status, status.entryID == nil {
                ZenMemoryStatusText(status: status)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The search field under the list of the memory sidebar: a magnifying glass
/// and a plain text field on the surface color, in the style of the filter of
/// the sessions sidebar, and the counter of the list on its trailing side
/// (``ZenMemoryEntryText/counter(_:search:)``), in the style of the transcript
/// search. Every change of its text goes to
/// ``ZenMemorySidebarModel/setQuery(_:)``, which reads the list again after a
/// short pause; the text lives in the model, not here.
private struct ZenMemorySearchField: View {
    let model: ZenMemorySidebarModel

    @Environment(\.zenPalette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.textMuted)
                .accessibilityHidden(true)
            TextField("Search memory...", text: Binding(get: { model.query }, set: { model.setQuery($0) }))
                .textFieldStyle(.plain)
                .accessibilityLabel("Search memory")
            if let counter = ZenMemoryEntryText.counter(model.count, search: model.listedSearch) {
                Text(counter)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.textMuted)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surface)
    }
}

/// The header of the memory sidebar: `Memory · <agent>`.
private struct ZenMemorySidebarHeader: View {
    let author: String

    @Environment(\.zenPalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Memory")
                .fontWeight(.bold)
                .foregroundStyle(palette.fileSummaryHeader)
            Text("· \(author)")
                .foregroundStyle(palette.textMuted)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .font(ZenFonts.monoSmall)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The last row of the list while more entries follow: a spinner that reads
/// the next page as it appears, or the error of the page that failed and
/// Retry.
private struct ZenMemoryListFooter: View {
    let model: ZenMemorySidebarModel

    @Environment(\.zenPalette) private var palette

    var body: some View {
        if let error = model.pageError {
            VStack(alignment: .leading, spacing: 6) {
                Text(ZenTranscriptText.inline(error) ?? "The next entries could not be read.")
                    .font(.caption)
                    .foregroundStyle(palette.failureMessage)
                Button("Retry") {
                    model.retryNextPage()
                }
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Loading more entries")
                .onAppear {
                    model.loadNextPageIfNeeded()
                }
        }
    }
}

/// One memory entry of the sidebar, collapsed at first. The header shows the
/// disclosure chevron, the dot of its state (orange while active, grey once
/// archived, as in the terminal's panel), and its summary on at most two
/// lines, muted when archived, then its creation time, category, and tags.
/// Open, it shows the whole content, selectable, the metadata of the
/// terminal's detail (never the embedding vector), and the writes the
/// session's grant allows: Archive or Restore, and Delete after a
/// confirmation that names the entry. While a write runs every button is
/// disabled; its outcome shows under them.
private struct ZenMemoryEntryCard: View {
    let entry: MemoryEntry
    let model: ZenMemorySidebarModel

    @State private var isExpanded = false
    @State private var isConfirmingDelete = false
    @Environment(\.zenPalette) private var palette

    /// The indent of the lines under the header: past the disclosure
    /// chevron, as in the artifact cards.
    private static let detailIndent: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                header
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(entry.isArchived ? "Archived" : "Active"))

            if isExpanded {
                ZenMemoryEntryDetails(entry: entry, model: model) {
                    isConfirmingDelete = true
                }
                .padding(.leading, Self.detailIndent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .zenContentCard(cornerRadius: 10, padding: 10)
        .confirmationDialog(
            "Delete this memory entry?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                model.delete(entry.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(ZenMemoryEntryText.title(of: entry))\n\nIt is removed from the project memory, with no way back.")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            ZenDisclosureChevron(isExpanded: isExpanded)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("●")
                        .foregroundStyle(entry.isArchived ? palette.textMuted : palette.accent)
                        .accessibilityHidden(true)
                    Text(ZenMemoryEntryText.summary(of: entry))
                        .foregroundStyle(entry.isArchived ? palette.textMuted : palette.textPrimary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(ZenFonts.monoSmall)
                Text(ZenMemoryEntryText.subtitle(of: entry, timeZone: .current))
                    .font(.caption)
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .contentShape(Rectangle())
    }
}

/// The open part of a memory card: the content, the metadata, and the writes.
private struct ZenMemoryEntryDetails: View {
    let entry: MemoryEntry
    let model: ZenMemorySidebarModel
    /// Asks the operator to confirm the delete.
    let confirmDelete: () -> Void

    @Environment(\.zenPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ZenMemoryEntryText.content(of: entry))
                .font(ZenFonts.monoSmall)
                .foregroundStyle(palette.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 2) {
                ForEach(ZenMemoryEntryText.fields(of: entry, timeZone: .current), id: \.label) { field in
                    GridRow {
                        Text(field.label)
                            .foregroundStyle(palette.textMuted)
                        Text(field.value)
                            .foregroundStyle(palette.textSubtle)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .font(.caption)

            writes
        }
    }

    /// The buttons of the writes the grant allows on this entry, and the
    /// outcome of the last write on it.
    @ViewBuilder
    private var writes: some View {
        let allowed = model.actions
        let canArchive = !entry.isArchived && allowed.contains(.archive)
        let canRestore = entry.isArchived && allowed.contains(.restore)
        let canDelete = allowed.contains(.delete)
        if canArchive || canRestore || canDelete {
            HStack(spacing: 8) {
                if canArchive {
                    Button("Archive") {
                        model.archive(entry.id)
                    }
                    .help("Archive the entry: it is no longer recalled")
                }
                if canRestore {
                    Button("Restore") {
                        model.restore(entry.id)
                    }
                    .help("Restore the entry: it is recalled again")
                }
                if canDelete {
                    Button("Delete", role: .destructive) {
                        confirmDelete()
                    }
                    .help("Delete the entry from the project memory")
                }
                if model.write?.entryID == entry.id {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Writing")
                }
            }
            .controlSize(.small)
            .disabled(model.write != nil)
        }
        if let status = model.status, status.entryID == entry.id {
            ZenMemoryStatusText(status: status)
        }
    }
}

/// The outcome of a write: green when it succeeded, red when it did not.
private struct ZenMemoryStatusText: View {
    let status: ZenMemorySidebarModel.Status

    @Environment(\.zenPalette) private var palette

    var body: some View {
        Text(ZenTranscriptText.inline(status.text) ?? "")
            .font(.caption)
            .foregroundStyle(status.isFailure ? palette.failureMessage : palette.statusSuccess)
            .fixedSize(horizontal: false, vertical: true)
    }
}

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
