//
//  TerminalMemoryPanelController+Environment.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import ZenCODERuntime

extension TerminalMemoryPanelController {
    /// A write the panel makes on the entry shown.
    enum Write: Sendable, Equatable {
        case archive, restore, delete

        /// The action of the keys that stands for it.
        var action: Actions {
            switch self {
            case .archive: .archive
            case .restore: .restore
            case .delete: .delete
            }
        }

        var progressText: String {
            switch self {
            case .archive: "Archiving the entry…"
            case .restore: "Restoring the entry…"
            case .delete: "Deleting the entry…"
            }
        }

        var doneText: String {
            switch self {
            case .archive: "Entry archived."
            case .restore: "Entry restored."
            case .delete: "Entry deleted."
            }
        }

        var failureText: String {
            switch self {
            case .archive: "Could not archive the entry"
            case .restore: "Could not restore the entry"
            case .delete: "Could not delete the entry"
            }
        }
    }

    /// The line the panel shows under the place of an entry (or above the
    /// list) about the last write.
    struct Status: Sendable, Equatable {
        enum Kind: Sendable, Equatable { case info, failure }
        let kind: Kind
        let text: String
    }

    /// Why a read of ``load(_:)`` opened nothing.
    enum LoadFailure: Sendable, Equatable {
        /// The graph holds no entry of the author.
        case noEntries
        /// The read threw: the description of its error, on one line and free
        /// of terminal control characters.
        case unreadable(String)
    }

    /// One memory entry as the panel keeps and draws it: every text it draws is
    /// already free of terminal control characters (``safeText(_:)``), and the
    /// embedding vector of the entry is not part of it. Only ``revision`` keeps
    /// the entry's own content, which is never drawn from it.
    struct Record: Sendable, Equatable {
        /// One `Label: value` line of the metadata of a detail.
        struct Field: Sendable, Equatable {
            let label: String
            let value: String
        }

        /// The entry's identifier.
        let id: String
        /// The entry's title (`MemoryEntry.title`), on one line: the header of
        /// its detail and of the delete confirmation.
        let title: String
        /// The line the title is made of, not cut (`MemoryEntry.fullTitle`), on
        /// one line: the entry's row in the list, which the panel cuts at its
        /// own width.
        let summary: String
        /// The entry's tags, each on one line, the blank ones left out.
        let tags: [String]
        /// The entry's category (`fact`, `preference`, `entity`, `correction`).
        let category: String
        let isArchived: Bool
        /// The entry's revision, as the service answered it, not sanitized: what
        /// a delete compares (`MemoryEntryRevision/isSame(as:)`) to know that the
        /// entry is still the one shown.
        let revision: MemoryEntryRevision
        /// When the entry was created, as the journal writes it
        /// (`yyyy-MM-dd HH:mm`) in the environment's zone: the date of the list.
        let time: String
        /// The metadata the detail shows above the content.
        let fields: [Field]
        /// The whole content of the entry, multi-line, sanitized.
        let content: String

        init(_ entry: MemoryEntry, timeZone: TimeZone) {
            let safeTitle = TerminalMemoryPanelController.safeLine(entry.title)
            let safeSummary = TerminalMemoryPanelController.safeLine(entry.fullTitle)
            id = entry.id.uuidString
            title = safeTitle.isEmpty ? "Memory" : safeTitle
            summary = safeSummary.isEmpty ? "Memory" : safeSummary
            tags = entry.tags.map(TerminalMemoryPanelController.safeLine).filter { !$0.isEmpty }
            category = TerminalMemoryPanelController.safeLine(entry.category.rawValue)
            isArchived = entry.isArchived
            revision = MemoryEntryRevision(entry)
            time = entry.listCreationTime(timeZone: timeZone)
            content = TerminalMemoryPanelController.safeText(entry.content)
            fields = entry.metadataFields(timeZone: timeZone).compactMap { field in
                let value = TerminalMemoryPanelController.safeLine(field.value)
                return value.isEmpty ? nil : Field(label: field.label, value: value)
            }
        }
    }

    /// Everything the controller waits for and draws through.
    struct Environment: TerminalPanelEnvironment {
        /// The rows and columns of the panel's frame, read at every frame.
        var viewport: @ChatSessionActor () -> (rows: Int, columns: Int)
        /// Shows a frame: exactly `viewport().rows` lines, each
        /// `viewport().columns` wide.
        var present: @ChatSessionActor (_ lines: [String]) -> Void
        /// Whether the screen fell back to append-only output.
        var isCancelled: @ChatSessionActor () -> Bool
        /// Called once when the controller closes itself (``close(reason:)``).
        var onClosed: @ChatSessionActor (CloseReason) async -> Void
        /// Called when the panel moves between the entry list (`isChoosing`)
        /// and an entry's detail, when a read of ``load(_:)`` opens the
        /// entries, whenever the keys of the detail change (a write starts or
        /// ends, the delete confirmation opens or closes), and whenever the
        /// search of the list starts or stops being typed, or starts or stops
        /// filtering the list (`isChoosing` is `true` then): the terminal
        /// routes the keys of ``readerMode``.
        var modeDidChange: @ChatSessionActor (_ isChoosing: Bool) async -> Void = { _ in }
        /// Called once when a read of ``load(_:)`` ends without entries, or
        /// fails, while the panel still shows ``loadingRow``: the terminal
        /// closes the panel and says why.
        var loadDidFail: @ChatSessionActor (LoadFailure) async -> Void = { _ in }
        /// The shared-chat messages not read yet, read at every frame for the
        /// badge of the bottom border
        /// (``TerminalSubAgentDetailPanel/BorderStatus/unreadSharedChatCount``).
        var sharedChatUnreadCount: @ChatSessionActor () -> Int = { 0 }
        /// The memory actions the session's grant allows, asked once the
        /// entries open and again right before every write. Without it the
        /// panel is read-only.
        var permissions: @ChatSessionActor () async -> Actions = { [] }
        /// What the panel writes through (``memoryOperations(service:workspace:author:graphTarget:)``);
        /// `nil`: the panel is read-only.
        var operations: Operations? = nil
        /// Searches the memory for the query of the list's search: the entries
        /// found, most relevant first, as `ChatMemoryBrowser.search(_:)` finds
        /// them (``memorySearch(service:workspace:author:graphTarget:)``, the
        /// search of `memory.search`). The list shows those the panel read
        /// (``listedRecords``). Called off the session actor,
        /// `ChatMemorySearchQuery.typingDelay` after the last key that changed
        /// the query; its task is cancelled when the query changes again or the
        /// panel closes. By default it finds no entry.
        var search: @Sendable (ChatMemorySearchQuery) async throws -> [MemoryEntry] = { _ in [] }
        /// Whether the rows carry ANSI styling.
        var standardErrorIsTerminal: Bool
        /// The zone the dates of the entries are written in.
        var timeZone: TimeZone = .current
        /// Waits for a duration; throws when its task is cancelled.
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// How often the viewport is compared with the last frame's.
        var viewportPollInterval: Duration = .milliseconds(200)
        /// Subscribes `observer` to the terminal resize signals and returns
        /// the cancellation of the subscription.
        var subscribeResize: (_ observer: @escaping @Sendable () -> Void) -> (@Sendable () -> Void) = TerminalPanelViewportWatch.subscribeToTerminalResize
    }

    /// The label of the panel's top border.
    nonisolated static let title = " 🧠 Memory "
    /// The one-column dot that opens an entry of the list: on a terminal it is
    /// orange (`TerminalStyle.Status.active`) for an active entry and grey
    /// (`TerminalStyle.Text.muted`, the color of an inactive status) for an
    /// archived one.
    nonisolated static let entryMarker = "\u{25CF}"
    /// The body of the detail of an entry whose content is blank.
    nonisolated static let noContentRow = "No content recorded for this entry."
    /// The body of the panel while ``load(_:)`` reads the entries.
    nonisolated static let loadingRow = TerminalToolLogPanelController.loadingRow
    /// The help of the bottom border while ``load(_:)`` reads the entries:
    /// only `Esc` (and `q`) act, closing the panel.
    nonisolated static let loadingHelpText = TerminalToolLogPanelController.loadingHelpText

    // MARK: Static help

    /// The input panel's mode text while the panel is open.
    nonisolated static let modeText = "Memory"

    /// The input panel's mode while the panel lists the entries: the keys of
    /// the list of `/subagent`, `/artifacts` and `/tools logs`.
    nonisolated static let listPanelOverride = TerminalPanelModeOverride(
        modeText: modeText,
        helpText: TerminalChat.subAgentListPanelOverride.helpText
    )

    /// The input panel's mode while the panel shows an entry it opened on
    /// directly (the only one): `Esc` closes the panel.
    nonisolated static let detailPanelOverride = TerminalPanelModeOverride(
        modeText: modeText,
        helpText: TerminalChat.subAgentDetailPanelOverride.helpText
    )

    /// The input panel's mode while the panel shows an entry it opened from
    /// the list: `Esc` goes back to the list instead of closing the panel.
    nonisolated static let listDetailPanelOverride = TerminalPanelModeOverride(
        modeText: modeText,
        helpText: TerminalChat.subAgentListDetailPanelOverride.helpText
    )

    /// The input panel's mode while the panel asks to confirm a delete: only
    /// `Y` confirms.
    nonisolated static let deleteConfirmationOverride = TerminalPanelModeOverride(
        modeText: modeText,
        helpText: "Y delete · N/Esc cancel"
    )

    /// The help of an entry's detail that binds `actions`: the scrolling keys,
    /// then the keys of the actions that apply (in the order `A`, `R`, `D`),
    /// then how `Esc` leaves. Without actions it is the one of
    /// ``detailPanelOverride`` (or ``listDetailPanelOverride`` when
    /// `detailReturnsToList`). The border drops its segments from the left, so
    /// on a narrow terminal the scrolling goes first and `Esc` is the last.
    nonisolated static func detailHelpText(actions: Actions, detailReturnsToList: Bool) -> String {
        var segments = ["↑↓ PgUp PgDn Home End scroll"]
        if actions.contains(.archive) { segments.append("A archive") }
        if actions.contains(.restore) { segments.append("R restore") }
        if actions.contains(.delete) { segments.append("D delete") }
        segments.append(detailReturnsToList ? "Esc back" : "Esc close")
        return segments.joined(separator: " · ")
    }

    /// The help of the entry list, whose keys depend on the search. Without a
    /// search (neither being typed nor filtering the list) `/` starts it and
    /// `Esc` closes the panel; with a filter applied and no typing, `Esc`
    /// clears it first; while the operator types, every character goes to the
    /// search and `Esc` clears it. The border drops its segments from the
    /// left, so on a narrow terminal the last one, how `Esc` leaves, stays.
    nonisolated static func listHelpText(isEditingSearch: Bool, isFiltered: Bool) -> String {
        if isEditingSearch {
            return "Type to search · ↑↓ choose · Enter open · Esc clear search"
        }
        return isFiltered
            ? "↑↓ choose · Enter open · / search · Esc clear search"
            : "↑↓ choose · Enter open · / search · Esc close"
    }

    /// The input panel's mode that goes with each routing of the panel keys to
    /// the panel: ``listPanelOverride`` for the plain entry list (`.list`), the
    /// help of ``listHelpText(isEditingSearch:isFiltered:)`` for the entry
    /// list with a search (`.memoryList`), ``detailPanelOverride`` for an entry
    /// (or ``listDetailPanelOverride``
    /// when `detailReturnsToList`: the entry was opened from the list), the
    /// same with the keys of its actions for an entry that may be changed
    /// (``detailHelpText(actions:detailReturnsToList:)``),
    /// ``deleteConfirmationOverride`` for the delete confirmation, none once
    /// the panel is closed. It is the table of the keys of every mode, drawn in
    /// the bottom border of the panel (``border``) and reusable by whoever
    /// routes the keys of the panel.
    nonisolated static func panelModeOverride(
        for mode: TerminalInteractiveLineReader.SubAgentDetailMode,
        detailReturnsToList: Bool = false
    ) -> TerminalPanelModeOverride? {
        switch mode {
        case .closed: nil
        case .list: listPanelOverride
        case let .memoryList(isEditingSearch, isFiltered):
            TerminalPanelModeOverride(
                modeText: modeText,
                helpText: listHelpText(isEditingSearch: isEditingSearch, isFiltered: isFiltered)
            )
        case .detail: detailReturnsToList ? listDetailPanelOverride : detailPanelOverride
        case let .memoryDetail(actions):
            TerminalPanelModeOverride(
                modeText: modeText,
                helpText: detailHelpText(actions: actions, detailReturnsToList: detailReturnsToList)
            )
        case .memoryDeleteConfirmation: deleteConfirmationOverride
        // The whole file of an `/artifacts` file is that panel's alone.
        case .artifactDetail: nil
        }
    }
}
