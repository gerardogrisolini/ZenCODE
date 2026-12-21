//
//  TerminalMemoryPanelController.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import ZenCODERuntime

/// Drives the memory panel on the layout of the `/subagent` detail
/// (``TerminalSubAgentDetailPanel``, titled ``title``): it lists the entries of
/// the project memory of the workspace and of the current author, lets the
/// operator pick one, shows its whole content and its metadata wrapped to the
/// panel, presents the framed panel through its ``Environment``, and, where the
/// session's tools allow it, archives, restores and deletes the entry shown
/// (Writes, below). Without ``Environment/operations`` and a grant
/// (``Environment/permissions``) it is read-only: no key changes an entry.
///
/// The panel behaves as the `/tools logs` panel does
/// (``TerminalToolLogPanelController``). It opens at once on ``loadingRow``
/// (``load(_:)``) and reads the entries in the background, and meanwhile only
/// `Esc` and `q`, which close the panel and cancel the read, act. The entries
/// are a snapshot taken when the read ends: the controller polls nothing, and
/// the operator reads the memory again by opening the panel again. A single
/// entry opens its detail directly, where `Esc` closes the panel; with more
/// entries the list opens focused on the newest entry, which is its first row
/// (the list keeps the order of the read, the newest entry first, as the memory
/// journal does), an entry's detail opened from it goes back to it with `Esc`,
/// focused on that entry, and `Esc` or `q` close the list.
///
/// The read is the one of ``memoryRead(service:workspace:author:graphTarget:)``: every
/// entry of the graph of the workspace the author owns, archived ones
/// included, through `MemoryService.readEntries`. The caller may give
/// ``load(_:)`` any other read of ``MemoryEntry`` values. A read that throws is
/// reported through ``Environment/loadDidFail`` as
/// ``LoadFailure/unreadable(_:)``, one that finds no entry as
/// ``LoadFailure/noEntries``.
///
/// Writes. In the detail of an entry, `A` archives an active entry, `R`
/// restores an archived one and `D` asks to delete it, in either case, and the
/// bottom border shows only the keys that apply: the entry's state and the
/// grant (``Environment/permissions``: `memory.archive` for `A`,
/// `memory.restore` for `R`, both `memory.archive` and `memory.write` for `D`,
/// which has no tool of its own) decide, so a profile without the grant sees
/// no key and writes nothing. `D` opens a confirmation on the panel with the
/// entry's title, which only `Y` confirms: `N` and `Esc` go back to the
/// detail, and every other key is ignored. The entry is always addressed by
/// its UUID through ``Environment/operations``, which work on the workspace
/// and the author the panel opened with, never by the index of the list.
///
/// A write runs in the background: the keys go on working, only one write is
/// in flight at a time (a second request is ignored), and an answer that
/// comes after the panel closed is dropped. The grant is read again right
/// before the write. After `A` or `R` the detail stays open with the entry as
/// the service answered it (status, metadata, keys) and the list redrawn. A
/// delete re-reads the entry first and refuses to delete one that changed
/// since the detail showed it (the detail is refreshed instead); one that is
/// gone makes the panel read the entries again. After a delete the focus goes
/// to the adjacent entry of the list (the next one, else the previous), and
/// the panel closes when it was the last. A failure is shown in the panel.
///
/// Search. In the list `/` starts typing a search (``isEditingSearch``):
/// every character typed or pasted then goes to it (``searchText``, newlines
/// and tabs as spaces, at most `ChatMemorySearchQuery.maximumLength`
/// characters), and `Backspace` removes the last one. The search is the one
/// of the `memory.search` tool, through `ChatMemoryBrowser.search(_:)`
/// (``Environment/search``, ``memorySearch(service:workspace:author:graphTarget:)``):
/// the keyword ranking, fused with the semantic one when an embedder is
/// configured, archived entries included, at most
/// `ChatMemorySearchQuery.resultLimit` entries, the most relevant first. It
/// runs in the background `ChatMemorySearchQuery.typingDelay` after the last
/// key that changed its query, and a new query cancels the search still
/// waiting or running; meanwhile the list stays as it was and the header says
/// that the search is running. The list shows the entries the panel read
/// when it opened that the search found (``listedRecords``), in its order of
/// relevance: an entry the search finds but the panel did not read is not
/// listed. When the answer comes the list is drawn again focused on its first
/// entry, the most relevant; a detail open meanwhile stays as it is, and
/// `Esc` goes back to the new list. A search that fails lists no entry and
/// says why, until one succeeds. The header shows the search and how many
/// entries the list shows. `Enter` opens the focused entry and ends the
/// typing but keeps the search, and a search still running goes on, so `Esc`
/// in the detail goes back to the searched list, focused on that entry; in
/// the list `Esc` first clears the search, cancelling the one in flight and
/// showing every entry focused on the same one, and then closes the panel.
/// Out of the typing `q` closes the list as before. The search never changes
/// the entries read, and a write keeps it: the adjacent entry of a delete is
/// the one of the list as the search shows it, the detail shown stays open
/// even if the search no longer finds its entry, a searched list left empty
/// stays open (only a panel without any entry closes), and the entries read
/// again when one turns out to be gone are listed by the same answer.
///
/// The list draws each entry as a block: ``entryMarker``, orange for an active
/// entry and grey for an archived one (whose summary is muted too), and the
/// entry's summary as wide as the panel, then a muted row with its creation
/// time, category and tags (``choiceEntries(_:standardErrorIsTerminal:)``).
/// The header of an archived entry's detail carries ``MemoryEntry/archivedLabel``.
/// An entry's detail is the entry alone: its content in full and its metadata
/// (``Record/fields``), and never its embedding vector, which the controller
/// does not even keep (``Record``). Every text that comes from an entry goes
/// through `SharedChatMentionParser.terminalSafeText`, in blocks of the size of
/// the messages that sanitizer accepts (``safeText(_:)``), so that the whole
/// content of a long entry is kept and no control character reaches the
/// terminal; only the panel's own styling is ANSI.
///
/// Every frame is drawn for the viewport of the moment
/// (``Environment/viewport``), checked every
/// ``Environment/viewportPollInterval`` and at every resize signal; the check
/// closes the controller with ``CloseReason/layoutUnavailable`` once the screen
/// fell back to append-only output (``Environment/isCancelled``), as the
/// `/subagent` detail, the `/artifacts` panel and `/tools logs` do.
///
/// After ``stop()`` the controller never calls ``Environment/present``,
/// ``Environment/onClosed``, ``Environment/modeDidChange`` or
/// ``Environment/loadDidFail`` again, not even from a read still in flight.
@ChatSessionActor
final class TerminalMemoryPanelController {
    /// Why the panel closed: the reasons of the `/subagent` detail, since the
    /// terminal closes every panel in one teardown.
    typealias CloseReason = TerminalSubAgentDetailController.CloseReason
    /// The actions on an entry (``TerminalInteractiveLineReader/MemoryEntryActions``).
    typealias Actions = TerminalInteractiveLineReader.MemoryEntryActions
    /// A key of the actions of an entry's detail.
    typealias EntryAction = TerminalSubAgentDetailAction.MemoryEntryAction

    /// What the panel does to an entry of the graph it shows, always addressed
    /// by its UUID (the entry's ``Record/id``), never by its place in the
    /// list. The closures run off the session actor.
    struct Operations: Sendable {
        /// Archives (`true`) or restores (`false`) the entry; answers it as it
        /// is afterwards. Throws ``MemoryServiceError/entryNotFound(_:)`` for
        /// an entry that is gone.
        var setArchived: @Sendable (_ isArchived: Bool, _ id: UUID) async throws -> MemoryEntry
        /// The entry as it is now, `nil` if it does not exist (any more).
        var entry: @Sendable (_ id: UUID) async throws -> MemoryEntry?
        /// Deletes the entry. Throws ``MemoryServiceError/entryNotFound(_:)``
        /// for an entry that is gone.
        var delete: @Sendable (_ id: UUID) async throws -> Void
    }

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
    struct Environment {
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
        var modeDidChange: @ChatSessionActor (_ isChoosing: Bool) async -> Void
        /// Called once when a read of ``load(_:)`` ends without entries, or
        /// fails, while the panel still shows ``loadingRow``: the terminal
        /// closes the panel and says why.
        var loadDidFail: @ChatSessionActor (LoadFailure) async -> Void
        /// The shared-chat messages not read yet, read at every frame for the
        /// badge of the bottom border
        /// (``TerminalSubAgentDetailPanel/BorderStatus/unreadSharedChatCount``).
        var sharedChatUnreadCount: @ChatSessionActor () -> Int
        /// The memory actions the session's grant allows, asked once the
        /// entries open and again right before every write. Without it the
        /// panel is read-only.
        var permissions: @ChatSessionActor () async -> Actions
        /// What the panel writes through (``memoryOperations(service:workspace:author:graphTarget:)``);
        /// `nil`: the panel is read-only.
        var operations: Operations?
        /// Searches the memory for the query of the list's search: the entries
        /// found, most relevant first, as `ChatMemoryBrowser.search(_:)` finds
        /// them (``memorySearch(service:workspace:author:graphTarget:)``, the
        /// search of `memory.search`). The list shows those the panel read
        /// (``listedRecords``). Called off the session actor,
        /// `ChatMemorySearchQuery.typingDelay` after the last key that changed
        /// the query; its task is cancelled when the query changes again or the
        /// panel closes. By default it finds no entry.
        var search: @Sendable (ChatMemorySearchQuery) async throws -> [MemoryEntry]
        /// Whether the rows carry ANSI styling.
        var standardErrorIsTerminal: Bool
        /// The zone the dates of the entries are written in.
        var timeZone: TimeZone
        /// Waits for a duration; throws when its task is cancelled.
        var sleep: @Sendable (Duration) async throws -> Void
        /// How often the viewport is compared with the last frame's.
        var viewportPollInterval: Duration
        /// Subscribes `observer` to the terminal resize signals and returns
        /// the cancellation of the subscription.
        var subscribeResize: (_ observer: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)

        init(
            viewport: @escaping @ChatSessionActor () -> (rows: Int, columns: Int),
            present: @escaping @ChatSessionActor (_ lines: [String]) -> Void,
            isCancelled: @escaping @ChatSessionActor () -> Bool,
            onClosed: @escaping @ChatSessionActor (CloseReason) async -> Void,
            modeDidChange: @escaping @ChatSessionActor (_ isChoosing: Bool) async -> Void = { _ in },
            loadDidFail: @escaping @ChatSessionActor (LoadFailure) async -> Void = { _ in },
            sharedChatUnreadCount: @escaping @ChatSessionActor () -> Int = { 0 },
            permissions: @escaping @ChatSessionActor () async -> Actions = { [] },
            operations: Operations? = nil,
            search: @escaping @Sendable (ChatMemorySearchQuery) async throws -> [MemoryEntry] = { _ in [] },
            standardErrorIsTerminal: Bool,
            timeZone: TimeZone = .current,
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            viewportPollInterval: Duration = .milliseconds(200),
            subscribeResize: @escaping (_ observer: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)
                = TerminalPanelViewportWatch.subscribeToTerminalResize
        ) {
            self.viewport = viewport
            self.present = present
            self.isCancelled = isCancelled
            self.onClosed = onClosed
            self.modeDidChange = modeDidChange
            self.loadDidFail = loadDidFail
            self.sharedChatUnreadCount = sharedChatUnreadCount
            self.permissions = permissions
            self.operations = operations
            self.search = search
            self.standardErrorIsTerminal = standardErrorIsTerminal
            self.timeZone = timeZone
            self.sleep = sleep
            self.viewportPollInterval = viewportPollInterval
            self.subscribeResize = subscribeResize
        }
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
    nonisolated static let loadingRow = "Loading… please wait."
    /// The help of the bottom border while ``load(_:)`` reads the entries:
    /// only `Esc` (and `q`) act, closing the panel.
    nonisolated static let loadingHelpText = "Esc close"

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

    // MARK: State

    private let environment: Environment
    /// The panel as the last frame drew it.
    private(set) var panel = TerminalSubAgentDetailPanel(title: TerminalMemoryPanelController.title)
    /// The entries in display order: the order of the read, the newest first.
    private(set) var records: [Record] = []
    /// The search the operator typed in the list, as typed (newlines and tabs
    /// as spaces, at most `ChatMemorySearchQuery.maximumLength` characters).
    private(set) var searchText = "" {
        didSet { searchQuery = ChatMemorySearchQuery(searchText) }
    }
    /// The query of ``searchText`` (white space runs reduced to one space,
    /// none at either end), computed again at every change of it: the text
    /// the search runs with. Empty: no search, the list shows every entry.
    private(set) var searchQuery = ChatMemorySearchQuery("")
    /// Whether the operator is typing the search: every character typed in
    /// the list goes to it.
    private(set) var isEditingSearch = false
    /// The ids (UUIDs) of the entries the last answer of the search found,
    /// most relevant first: none for a search that failed. `nil` while no
    /// answer came since the search was last empty.
    private(set) var searchHits: [String]?
    /// Why the last answer of the search lists no entry: the search failed.
    /// The list shows it under the search until an answer of the search
    /// succeeds or the search is cleared.
    private(set) var searchStatus: Status?
    /// The search in flight (waiting for the typing delay or running), if
    /// any: the list shows ``searchingRow`` meanwhile. Kept for tests to
    /// await its end.
    private(set) var searchTask: Task<Void, Never>?
    /// Counts the searches started and cancelled: an answer is applied only
    /// while its search is the current one.
    private var searchGeneration = 0
    /// The entries the list shows. Without a search (``searchQuery`` empty)
    /// every entry of ``records``; with one, the entries of ``records`` the
    /// last answer of the search found (``searchHits``), in its order of
    /// relevance, the found entries the panel did not read left out. Until an
    /// answer comes for the search typed, the list stays as it was: the
    /// entries of the answer before, or every entry if none came.
    var listedRecords: [Record] {
        guard !searchQuery.isEmpty, let searchHits else { return records }
        var byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Each entry is listed once, at the place of its first hit.
        return searchHits.compactMap { byID.removeValue(forKey: $0) }
    }
    /// Whether the panel opened on the list (``open(_:)`` with several
    /// entries), so that `Esc` in an entry's detail goes back to it. `false`
    /// for a panel that opened directly on the only entry, which `Esc` closes.
    private(set) var returnsToList = false
    /// The id (UUID) of the entry shown; `nil` while the operator chooses one.
    /// The entry is identified by it, never by its place in ``records``, which
    /// moves when an entry is deleted or the entries are read again.
    private(set) var shownID: String?
    /// The index in ``records`` of the entry shown; `nil` while the operator
    /// chooses one.
    var shownIndex: Int? {
        shownID.flatMap { id in records.firstIndex { $0.id == id } }
    }
    /// ``stop()`` ran: the controller calls nothing from now on.
    private(set) var isStopped = false
    /// The panel shows ``loadingRow`` while ``load(_:)`` reads the entries.
    private(set) var isLoading = false
    /// The renderings of a detail (the cache missed), for tests.
    private(set) var detailRenderCount = 0
    /// The actions the session's grant allowed when the entries opened or the
    /// last write started (``Environment/permissions``).
    private(set) var permitted: Actions = []
    /// The write in flight, if any: only one at a time.
    private(set) var pending: PendingWrite?
    /// The entry whose delete the panel asks to confirm.
    private(set) var confirmingID: String?
    /// What the last write came to, until the operator moves to another view.
    private(set) var status: Status?

    /// A write in flight: what it does, and to which entry (its UUID).
    struct PendingWrite: Sendable, Equatable {
        let write: Write
        let id: String
    }

    /// The viewport checks: the poll, the resize subscription, and the
    /// viewport of the last frame presented.
    private let viewportWatch: TerminalPanelViewportWatch
    /// The rows of the detail last rendered, kept for its entry and its width.
    private var detailRows: DetailRows?
    /// The read of ``load(_:)`` in flight, kept for tests to await its end.
    private(set) var loadTask: Task<Void, Never>?
    /// The read of ``load(_:)``, kept to read the entries again when an entry
    /// turns out to be gone.
    private var reader: (@Sendable () async throws -> [MemoryEntry])?
    /// The write in flight, kept for tests to await its end.
    private(set) var writeTask: Task<Void, Never>?

    init(environment: Environment) {
        self.environment = environment
        viewportWatch = TerminalPanelViewportWatch(
            viewport: environment.viewport,
            isCancelled: environment.isCancelled,
            sleep: environment.sleep,
            pollInterval: environment.viewportPollInterval,
            subscribeResize: environment.subscribeResize
        )
    }

    // MARK: - Reading and writing

    /// The read the panel is meant for: every entry the `author` owns in the
    /// memory graph `graphTarget` (`nil`: the workspace graph of `workspace`),
    /// archived ones included, newest first
    /// (`MemoryService.readEntries(includeArchived: true, limit: .max)`). The
    /// `author` is the name of the current agent profile; without one the
    /// service reads as its fallback author. Nothing is written, and the read
    /// throws what the service throws.
    nonisolated static func memoryRead(
        service: MemoryService = MemoryService(),
        workspace: URL,
        author: String?,
        graphTarget: MemoryGraphTarget? = nil
    ) -> @Sendable () async throws -> [MemoryEntry] {
        let target = graphTarget ?? .workspace(workspace.standardizedFileURL)
        return {
            try await service.readEntries(
                target: target,
                author: author,
                includeArchived: true,
                limit: .max
            )
        }
    }

    /// What the panel writes through: the existing `MemoryService` methods on
    /// the memory graph `graphTarget` (`nil`: the workspace graph of
    /// `workspace`) and as the `author`, the same ones the read
    /// (``memoryRead(service:workspace:author:graphTarget:)``) uses, which the
    /// caller captures once, when the panel opens. Every entry is addressed by
    /// its UUID.
    nonisolated static func memoryOperations(
        service: MemoryService = MemoryService(),
        workspace: URL,
        author: String?,
        graphTarget: MemoryGraphTarget? = nil
    ) -> Operations {
        let target = graphTarget ?? .workspace(workspace.standardizedFileURL)
        return Operations(
            setArchived: { isArchived, id in
                try await service.setArchived(isArchived, id: id.uuidString, target: target, author: author)
            },
            entry: { id in
                try await service.entry(id: id.uuidString, target: target, author: author)
            },
            delete: { id in
                try await service.deleteEntry(id: id.uuidString, target: target, author: author)
            }
        )
    }

    /// The search the panel's list runs (``Environment/search``): the search
    /// of `memory.search` through `ChatMemoryBrowser.search(_:)`, on the memory
    /// graph `graphTarget` (`nil`: the workspace graph of `workspace`) and as
    /// the `author`, the same ones the read
    /// (``memoryRead(service:workspace:author:graphTarget:)``) uses. It answers
    /// the entries found, most relevant first, archived ones included, at most
    /// `ChatMemorySearchQuery.resultLimit`; none for an empty query. It writes
    /// nothing, and throws what the service throws.
    nonisolated static func memorySearch(
        service: MemoryService = MemoryService(),
        workspace: URL,
        author: String?,
        graphTarget: MemoryGraphTarget? = nil
    ) -> @Sendable (ChatMemorySearchQuery) async throws -> [MemoryEntry] {
        let browser = ChatMemoryBrowser(
            workspace: workspace,
            author: author,
            actions: [],
            graphTarget: graphTarget,
            service: service
        )
        return { query in
            try await browser.search(query).entries
        }
    }

    // MARK: - Opening and closing

    /// Draws the panel at once on ``loadingRow``, then runs `read` in the
    /// background. Its newest-first entries open as ``open(_:)`` opens them,
    /// and ``Environment/modeDidChange`` tells whether the list or the only
    /// entry's detail is shown. A read without entries, or that throws, is
    /// reported through ``Environment/loadDidFail``. While the read runs only
    /// `Esc` and `q` act: they close the panel, and ``stop()`` cancels the
    /// read, whose entries are then dropped. The entries are sanitized in the
    /// background as well. Does nothing after ``stop()``, or while a read runs.
    func load(_ read: @escaping @Sendable () async throws -> [MemoryEntry]) {
        guard !isStopped, loadTask == nil else { return }
        isLoading = true
        reader = read
        records = []
        clearSearch()
        returnsToList = false
        shownID = nil
        pending = nil
        confirmingID = nil
        status = nil
        detailRows = nil
        panel = TerminalSubAgentDetailPanel(mode: .showing, availability: .loading, title: Self.title)
        panel.isFollowing = false
        render()
        watchViewport()
        let timeZone = environment.timeZone
        loadTask = Task { [weak self] in
            let outcome = await Self.readOutcome(read, timeZone: timeZone)
            guard !Task.isCancelled else { return }
            await self?.finishLoading(outcome)
        }
    }

    /// What a read of ``load(_:)`` came to.
    private enum LoadOutcome: Sendable {
        case records([Record])
        case failed(String)
    }

    /// Runs `read` and turns its newest-first entries into records, off the
    /// session actor.
    private nonisolated static func readOutcome(
        _ read: @Sendable () async throws -> [MemoryEntry],
        timeZone: TimeZone
    ) async -> LoadOutcome {
        do {
            return .records(try await read().map { Record($0, timeZone: timeZone) })
        } catch {
            return .failed(safeLine(error.localizedDescription))
        }
    }

    /// Applies what the read of ``load(_:)`` came to, unless the controller
    /// stopped meanwhile. The grant is read before the entries open, so the
    /// first frame of a detail already shows the keys that apply.
    private func finishLoading(_ outcome: LoadOutcome) async {
        guard !isStopped, isLoading else { return }
        if case let .records(entries) = outcome, !entries.isEmpty {
            let granted = await environment.permissions()
            guard !isStopped, isLoading else { return }
            permitted = environment.operations == nil ? [] : granted
        }
        isLoading = false
        loadTask = nil
        switch outcome {
        case let .failed(description):
            await environment.loadDidFail(.unreadable(description))
        case let .records(newestFirst):
            guard !newestFirst.isEmpty else {
                await environment.loadDidFail(.noEntries)
                return
            }
            open(records: newestFirst)
            await environment.modeDidChange(newestFirst.count > 1)
        }
    }

    /// Takes the newest-first entries and opens the list, in that order and
    /// focused on the newest entry (the first), or its detail directly if it is
    /// the only entry, without a search. Does nothing after ``stop()``, or
    /// without entries.
    func open(_ newestFirst: [MemoryEntry]) {
        open(records: newestFirst.map { Record($0, timeZone: environment.timeZone) })
    }

    private func open(records newestFirst: [Record]) {
        guard !isStopped, !newestFirst.isEmpty else { return }
        endLoading()
        records = newestFirst
        clearSearch()
        if records.count == 1 {
            returnsToList = false
            show(id: records[0].id)
        } else {
            returnsToList = true
            showList(focusing: nil)
        }
        watchViewport()
    }

    /// Applies a key of the panel. In the entry list ↑/↓ move the focus and
    /// stop at the first and the last entry (they never wrap around), Enter
    /// shows the focused entry and Esc/`q` close; in an entry's detail the
    /// scrolling keys scroll and Esc goes back to the list when the panel
    /// opened on it (``returnsToList``, with the focus on that entry, and
    /// ``Environment/modeDidChange`` told), otherwise it closes (the panel is
    /// modal: `q` and Enter never reach the prompt there, the routing swallows
    /// them); the keys of an entry's actions (``TerminalSubAgentDetailAction/memoryEntry(_:)``)
    /// act only if they apply (``availableActions``, ``confirmingID``), and
    /// `Esc` that reaches the delete confirmation cancels it. The list's `q`
    /// (``TerminalSubAgentDetailAction/closeList``) that reaches an entry's
    /// detail was typed ahead of the switch to it and is ignored.
    ///
    /// The keys of the list's search (``TerminalSubAgentDetailAction/memorySearch(_:)``)
    /// act in the list alone (``handleSearch(_:)``): while the operator types
    /// the search (``isEditingSearch``) every text is added to it and
    /// `Backspace` removes its last character; otherwise `/` starts typing it,
    /// `q` and `Q` close the panel, and the rest is ignored. While the search
    /// is typed `Enter` also ends the typing (the search stays, and one still
    /// waiting or running goes on), and with an empty list it does nothing;
    /// `Esc` clears a search being typed or applied to the list, cancelling
    /// the one in flight, before it closes the panel; the list's `q`
    /// (``TerminalSubAgentDetailAction/closeList``) is ignored. While loading
    /// and in a detail the keys of the search are ignored, so a letter typed
    /// ahead of the switch to a detail never acts there. Every other key is
    /// ignored, and so is every key after ``stop()``.
    func handle(_ action: TerminalSubAgentDetailAction) async {
        guard !isStopped else { return }
        if isLoading {
            // Nothing to choose or scroll yet: only closing acts.
            switch action {
            case .close, .closeList:
                await close(reason: .dismissed)
            case .scrollUp, .scrollDown, .pageUp, .pageDown, .top, .bottom,
                 .focusPrevious, .focusNext, .confirm, .memoryEntry, .memorySearch, .toggleWholeFile:
                return
            }
            return
        }
        switch panel.mode {
        case let .choosing(choices, focusedIndex):
            switch action {
            case .scrollUp, .focusPrevious:
                let previousMode = panel.mode
                panel.apply(.focusPrevious, frameRows: environment.viewport().rows)
                guard panel.mode != previousMode else { return }
                render()
            case .scrollDown, .focusNext:
                let previousMode = panel.mode
                panel.apply(.focusNext, frameRows: environment.viewport().rows)
                guard panel.mode != previousMode else { return }
                render()
            case .confirm:
                guard !choices.isEmpty else { return }
                let focused = min(max(0, focusedIndex), choices.count - 1)
                let id = choices[focused].id
                guard records.contains(where: { $0.id == id }) else { return }
                isEditingSearch = false
                status = nil
                show(id: id)
                await environment.modeDidChange(false)
            case .close:
                guard isEditingSearch || !searchQuery.isEmpty else {
                    await close(reason: .dismissed)
                    return
                }
                await applySearch("", isEditing: false)
            case .closeList:
                guard !isEditingSearch else { return }
                await close(reason: .dismissed)
            case let .memorySearch(search):
                await handleSearch(search)
            case .pageUp, .pageDown, .top, .bottom, .memoryEntry, .toggleWholeFile:
                return
            }
        case .showing:
            switch action {
            case .scrollUp, .scrollDown, .pageUp, .pageDown, .top, .bottom:
                panel.apply(action, frameRows: environment.viewport().rows)
                // A detail keeps its position: it never follows its end.
                panel.isFollowing = false
                render()
            case .close:
                guard confirmingID == nil else {
                    await cancelDeleteConfirmation()
                    return
                }
                guard returnsToList, !records.isEmpty else {
                    await close(reason: .dismissed)
                    return
                }
                status = nil
                let shown = shownID
                showList(focusing: listedRecords.firstIndex { $0.id == shown })
                await environment.modeDidChange(true)
            case let .memoryEntry(entryAction):
                await handleEntryAction(entryAction)
            case .focusPrevious, .focusNext, .confirm, .closeList, .memorySearch, .toggleWholeFile:
                return
            }
        }
    }

    /// Stops the controller: cancels the read of ``load(_:)`` in flight, the
    /// search in flight and the write in flight (an answer of either is
    /// dropped; a write the service already started is not undone), the
    /// viewport checks and the resize subscription, and drops the rows of the
    /// detail that was open. The controller calls nothing from now on.
    /// Idempotent.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        endLoading()
        cancelSearch()
        writeTask?.cancel()
        writeTask = nil
        detailRows = nil
        viewportWatch.stop()
    }

    /// Leaves the loading state, cancelling the read still in flight.
    private func endLoading() {
        isLoading = false
        loadTask?.cancel()
        loadTask = nil
    }

    /// Stops the controller, then reports `reason` through
    /// ``Environment/onClosed``. Only the first call after the controller
    /// opened reports; a call after ``stop()`` does nothing.
    func close(reason: CloseReason) async {
        guard !isStopped else { return }
        stop()
        await environment.onClosed(reason)
    }

    // MARK: - Search

    /// Applies a key of the list's search; the caller made sure the list is
    /// shown. While the operator types the search, `input` adds its text
    /// (``searchInput(_:)``) up to `ChatMemorySearchQuery.maximumLength`
    /// characters in all, and `deleteBackward` removes the last character.
    /// Otherwise `/` starts typing the search, which keeps what it held, `q`
    /// and `Q` close the panel, and every other key is ignored.
    private func handleSearch(_ action: TerminalSubAgentDetailAction.MemorySearchAction) async {
        switch action {
        case let .input(text):
            if isEditingSearch {
                let typed = Self.searchInput(text)
                guard !typed.isEmpty else { return }
                let updated = String((searchText + typed).prefix(ChatMemorySearchQuery.maximumLength))
                guard updated != searchText else { return }
                await applySearch(updated, isEditing: true)
            } else if text == "/" {
                await applySearch(searchText, isEditing: true)
            } else if text == "q" || text == "Q" {
                await close(reason: .dismissed)
            }
        case .deleteBackward:
            guard isEditingSearch, !searchText.isEmpty else { return }
            await applySearch(String(searchText.dropLast()), isEditing: true)
        }
    }

    /// Sets the search to `text`, typed (`isEditing`) or not, and draws the
    /// list again over ``listedRecords``: the focus stays on the entry it was
    /// on if that entry is still listed, otherwise it goes to the first one.
    /// A text whose query differs from the one before starts a new search
    /// (``updateSearch(from:)``), and the list stays as it was until its
    /// answer comes; an empty one shows every entry at once.
    /// ``Environment/modeDidChange`` is told when ``readerMode`` changed, so
    /// the terminal shows the help that goes with the search.
    private func applySearch(_ text: String, isEditing: Bool) async {
        let previousMode = readerMode
        let previousQuery = searchQuery
        let focused = focusedID
        searchText = text
        isEditingSearch = isEditing
        updateSearch(from: previousQuery)
        showList(focusing: focused.flatMap { id in listedRecords.firstIndex { $0.id == id } })
        guard readerMode != previousMode else { return }
        await environment.modeDidChange(true)
    }

    /// Follows a change of ``searchQuery`` from `previousQuery`. An empty
    /// query cancels the search in flight and drops the answer of the last
    /// one and its failure, so the list shows every entry; a query that
    /// differs from `previousQuery` starts a new search (``startSearch()``);
    /// the same query changes nothing, and its search goes on.
    private func updateSearch(from previousQuery: ChatMemorySearchQuery) {
        if searchQuery.isEmpty {
            cancelSearch()
            searchHits = nil
            searchStatus = nil
        } else if searchQuery != previousQuery {
            startSearch()
        }
    }

    /// Empties the search, cancelling the one in flight, and ends its typing:
    /// the list shows every entry.
    private func clearSearch() {
        let previousQuery = searchQuery
        searchText = ""
        isEditingSearch = false
        updateSearch(from: previousQuery)
    }

    /// Cancels the search in flight, waiting or running, if any: whatever it
    /// answers is dropped.
    private func cancelSearch() {
        searchGeneration &+= 1
        searchTask?.cancel()
        searchTask = nil
    }

    /// Cancels the search in flight and starts the one of ``searchQuery`` in
    /// the background: it waits ``ChatMemorySearchQuery/typingDelay`` through
    /// ``Environment/sleep``, then runs ``Environment/search`` off the session
    /// actor (``searchOutcome(_:sleep:search:)``), and its answer is applied
    /// (``finishSearch(_:generation:)``) only while it is the current search
    /// and the controller has not stopped. Does nothing after ``stop()``.
    private func startSearch() {
        cancelSearch()
        guard !isStopped else { return }
        let generation = searchGeneration
        let query = searchQuery
        let sleep = environment.sleep
        let search = environment.search
        searchTask = Task { [weak self] in
            guard let outcome = await Self.searchOutcome(query, sleep: sleep, search: search) else { return }
            await self?.finishSearch(outcome, generation: generation)
        }
    }

    /// What a search of the list came to.
    private enum SearchOutcome: Sendable {
        /// The ids (UUIDs) of the entries found, most relevant first.
        case found([String])
        /// The search threw: the description of its error, on one line and
        /// free of terminal control characters.
        case failed(String)
    }

    /// Waits ``ChatMemorySearchQuery/typingDelay`` through `sleep`, then runs
    /// `search` for `query`, off the session actor. `nil` once the task is
    /// cancelled, before or after the search: a cancelled search answers
    /// nothing, not even a failure.
    private nonisolated static func searchOutcome(
        _ query: ChatMemorySearchQuery,
        sleep: @Sendable (Duration) async throws -> Void,
        search: @Sendable (ChatMemorySearchQuery) async throws -> [MemoryEntry]
    ) async -> SearchOutcome? {
        // A sleep that throws without a cancellation only cuts the wait short.
        try? await sleep(ChatMemorySearchQuery.typingDelay)
        guard !Task.isCancelled else { return nil }
        do {
            let entries = try await search(query)
            return Task.isCancelled ? nil : .found(entries.map(\.id.uuidString))
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return nil }
            return .failed(safeLine(error.localizedDescription))
        }
    }

    /// Applies the answer of the search `generation`, unless the controller
    /// stopped or another search replaced it meanwhile: the entries found
    /// become ``searchHits``, and a failure lists none and says why
    /// (``searchStatus``), until an answer succeeds. The list shown is drawn
    /// again focused on its first entry, the most relevant; a detail shown
    /// stays as it is, and `Esc` goes back to the new list.
    private func finishSearch(_ outcome: SearchOutcome, generation: Int) async {
        guard !isStopped, generation == searchGeneration else { return }
        searchTask = nil
        switch outcome {
        case let .found(ids):
            searchHits = ids
            searchStatus = nil
        case let .failed(description):
            searchHits = []
            searchStatus = Status(kind: .failure, text: "Could not search the memory: \(description)")
        }
        guard case .choosing = panel.mode else { return }
        showList(focusing: nil)
    }

    /// The text a key or a paste adds to the search: every newline and tab
    /// becomes a space, so the search stays on one line.
    nonisolated static func searchInput(_ text: String) -> String {
        String(text.map { $0.isNewline || $0 == "\t" ? " " : $0 })
    }

    // MARK: - Modes

    /// Draws the list of the entries the search leaves (``listedRecords``),
    /// focused on the entry `focusedIndex` of it (the first when `nil`), and
    /// leaves an entry's detail, dropping its rows. A search that leaves no
    /// entry draws an empty list.
    private func showList(focusing focusedIndex: Int?) {
        detailRows = nil
        shownID = nil
        let listed = listedRecords
        let lastIndex = max(0, listed.count - 1)
        panel = TerminalSubAgentDetailPanel(
            mode: .choosing(
                entries: Self.choiceEntries(listed, standardErrorIsTerminal: environment.standardErrorIsTerminal),
                focusedIndex: min(max(0, focusedIndex ?? 0), lastIndex)
            ),
            availability: .available,
            title: Self.title
        )
        render()
    }

    /// Shows the detail of the entry `id`, from its first rows.
    private func show(id: String) {
        detailRows = nil
        shownID = id
        panel = TerminalSubAgentDetailPanel(mode: .showing, availability: .available, title: Self.title)
        // A detail opens at its first rows.
        panel.isFollowing = false
        render()
    }

    // MARK: - Writes

    /// The record of the entry shown, `nil` while the operator chooses one.
    private var shownRecord: Record? {
        shownID.flatMap { id in records.first { $0.id == id } }
    }

    /// The id of the entry the list focuses, `nil` outside the list.
    private var focusedID: String? {
        guard case let .choosing(entries, focusedIndex) = panel.mode, !entries.isEmpty else { return nil }
        return entries[min(max(0, focusedIndex), entries.count - 1)].id
    }

    /// The actions that apply to the entry shown right now: the ones the grant
    /// allows (``permitted``) of archiving it (an active one) or restoring it
    /// (an archived one), and deleting it. None while a write is in flight,
    /// while the delete is being confirmed, in the list and while loading.
    var availableActions: Actions {
        guard !isStopped, !isLoading, pending == nil, confirmingID == nil,
              let record = shownRecord else { return [] }
        return permitted.intersection([record.isArchived ? .restore : .archive, .delete])
    }

    /// How the terminal routes the keys of the panel now, and so which keys
    /// its bottom border shows (``border``): the plain list while loading, the
    /// entry list with its search (whether it is typed, and whether it filters
    /// the list), the delete confirmation, an entry's detail with the actions
    /// that apply (``availableActions``), or the plain detail without any.
    var readerMode: TerminalInteractiveLineReader.SubAgentDetailMode {
        if confirmingID != nil { return .memoryDeleteConfirmation }
        if isLoading { return .list }
        switch panel.mode {
        case .choosing:
            return .memoryList(isEditingSearch: isEditingSearch, isFiltered: !searchQuery.isEmpty)
        case .showing:
            let actions = availableActions
            return actions.isEmpty ? .detail : .memoryDetail(actions)
        }
    }

    /// Applies a key of the actions of the entry shown: only the ones that
    /// apply now do anything, whatever the routing let through.
    private func handleEntryAction(_ action: EntryAction) async {
        guard let record = shownRecord else { return }
        switch action {
        case .archive where availableActions.contains(.archive):
            await start(.archive, on: record)
        case .restore where availableActions.contains(.restore):
            await start(.restore, on: record)
        case .delete where availableActions.contains(.delete):
            confirmingID = record.id
            status = nil
            render()
            await environment.modeDidChange(false)
        case .confirmDelete where confirmingID == record.id:
            confirmingID = nil
            await start(.delete, on: record)
        case .cancelDelete where confirmingID != nil:
            await cancelDeleteConfirmation()
        default:
            return
        }
    }

    /// Leaves the delete confirmation for the detail it came from.
    private func cancelDeleteConfirmation() async {
        confirmingID = nil
        render()
        await environment.modeDidChange(false)
    }

    /// Starts `write` on the entry `record`, unless one is in flight or the
    /// grant does not allow it. The write is marked in flight before anything
    /// suspends, so a second request finds it and does nothing; the terminal is
    /// told that the keys changed, and the write runs in the background.
    private func start(_ write: Write, on record: Record) async {
        guard pending == nil, confirmingID == nil, permitted.contains(write.action),
              let operations = environment.operations,
              let uuid = UUID(uuidString: record.id) else { return }
        let job = PendingWrite(write: write, id: record.id)
        pending = job
        status = nil
        render()
        await environment.modeDidChange(false)
        // The panel may have closed while the terminal was told: nothing is written then.
        guard !isStopped, pending == job else { return }
        writeTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.perform(write, on: record, uuid: uuid, operations: operations)
            await self.finishWrite(job, outcome)
        }
    }

    /// What a write came to.
    private enum WriteOutcome: Sendable {
        /// The panel closed before the write started.
        case cancelled
        /// `archive` or `restore`: the entry as the service answered it.
        case updated(Record)
        case deleted
        /// A delete that found the entry changed since the detail showed it:
        /// the entry as it is now, nothing deleted.
        case changed(Record)
        /// The grant read right before the write does not allow it.
        case denied(Actions)
        /// The entry is gone, with the entries read again (`nil` without a read).
        case vanished(LoadOutcome?)
        case failed(String)
    }

    /// Reads the grant again, then writes.
    private func perform(
        _ write: Write,
        on record: Record,
        uuid: UUID,
        operations: Operations
    ) async -> WriteOutcome {
        let granted = await environment.permissions()
        guard !isStopped, !Task.isCancelled else { return .cancelled }
        guard granted.contains(write.action) else { return .denied(granted) }
        return await Self.run(
            write,
            expected: record,
            uuid: uuid,
            operations: operations,
            reader: reader,
            timeZone: environment.timeZone
        )
    }

    /// Runs `write` through `operations`, off the session actor. A delete
    /// reads the entry first and deletes it only if it is still the one the
    /// detail showed (`expected`: same last change, state and content). An
    /// entry the service does not find is reported as gone, with the entries
    /// read again through `reader`.
    private nonisolated static func run(
        _ write: Write,
        expected: Record,
        uuid: UUID,
        operations: Operations,
        reader: (@Sendable () async throws -> [MemoryEntry])?,
        timeZone: TimeZone
    ) async -> WriteOutcome {
        func vanished() async -> WriteOutcome {
            guard let reader else { return .vanished(nil) }
            return .vanished(await readOutcome(reader, timeZone: timeZone))
        }
        do {
            switch write {
            case .archive, .restore:
                let entry = try await operations.setArchived(write == .archive, uuid)
                return .updated(Record(entry, timeZone: timeZone))
            case .delete:
                let outcome = try await expected.revision.deleteIfCurrent(
                    read: { try await operations.entry(uuid) },
                    delete: { try await operations.delete(uuid) },
                    // The panel may have closed while the entry was read: nothing is deleted then.
                    proceed: { !Task.isCancelled }
                )
                switch outcome {
                case .deleted: return .deleted
                case let .changed(entry): return .changed(Record(entry, timeZone: timeZone))
                case .gone: return await vanished()
                case .interrupted: return .cancelled
                }
            }
        } catch MemoryServiceError.entryNotFound(_) {
            return await vanished()
        } catch {
            return .failed(safeLine(error.localizedDescription))
        }
    }

    /// Applies what the write in flight came to: the entry as the service
    /// answered it, the entry removed, or the status line that says why
    /// nothing changed. An answer that arrives once the panel closed, or that
    /// is not the one of the write in flight, is dropped.
    private func finishWrite(_ job: PendingWrite, _ outcome: WriteOutcome) async {
        guard !isStopped, pending == job else { return }
        pending = nil
        writeTask = nil
        let index = records.firstIndex { $0.id == job.id }
        // The adjacent entry of a delete is the one of the list as the search shows it.
        let listedIndex = listedRecords.firstIndex { $0.id == job.id }
        func replace(with record: Record) {
            if let index { records[index] = record }
        }
        func remove() {
            if let index { records.remove(at: index) }
        }
        switch outcome {
        case .cancelled:
            break
        case let .updated(record):
            replace(with: record)
            status = Status(kind: .info, text: job.write.doneText)
        case .deleted:
            remove()
            status = Status(kind: .info, text: job.write.doneText)
        case let .changed(record):
            replace(with: record)
            status = Status(
                kind: .failure,
                text: "The entry changed since it was shown, so nothing was deleted. Check it, then press D again."
            )
        case let .denied(granted):
            permitted = granted
            status = Status(kind: .failure, text: "\(job.write.failureText): the tools of this agent do not allow it.")
        case let .failed(description):
            status = Status(kind: .failure, text: "\(job.write.failureText): \(description)")
        case let .vanished(reread):
            switch reread {
            case let .records(fresh)? where !fresh.isEmpty:
                records = fresh
                status = Status(kind: .failure, text: "The entry no longer exists: the entries were read again.")
            case .records?:
                // The author has no entry left: the panel has nothing to show.
                await environment.loadDidFail(.noEntries)
                return
            case let .failed(description)?:
                remove()
                status = Status(
                    kind: .failure,
                    text: "The entry no longer exists, and reading the entries again failed: \(description)"
                )
            case nil:
                remove()
                status = Status(kind: .failure, text: "The entry no longer exists.")
            }
        }
        await settleView(adjacentTo: listedIndex ?? 0)
    }

    /// Draws the view that goes with ``records`` once a write changed them, and
    /// tells the terminal the keys. The detail shown stays open while its entry
    /// is in ``records``, even if the search no longer finds it; the entry the
    /// list focuses keeps the focus while it is listed. Otherwise the view
    /// goes to the adjacent entry of ``listedRecords``, the one now at
    /// `removedIndex` (the next one, else the previous): in the list when the
    /// panel is one, even an empty list of a search, in the detail of the only
    /// entry otherwise. The search is kept. Only with no entry left in
    /// ``records`` does the panel close.
    private func settleView(adjacentTo removedIndex: Int) async {
        guard !records.isEmpty else {
            await close(reason: .dismissed)
            return
        }
        detailRows = nil
        let listed = listedRecords
        if let shownID, records.contains(where: { $0.id == shownID }) {
            render()
        } else if shownID == nil, let focusedID, let index = listed.firstIndex(where: { $0.id == focusedID }) {
            showList(focusing: index)
        } else if returnsToList || records.count > 1 {
            returnsToList = true
            showList(focusing: min(max(0, removedIndex), max(0, listed.count - 1)))
        } else {
            show(id: records[0].id)
        }
        await environment.modeDidChange(shownID == nil)
    }

    // MARK: - Viewport

    /// Starts the viewport checks: a poll every
    /// ``Environment/viewportPollInterval`` and one at every resize signal.
    private func watchViewport() {
        guard !isStopped else { return }
        viewportWatch.start(
            isActive: { [weak self] in self.map { !$0.isStopped } ?? false },
            layoutUnavailable: { [weak self] in await self?.close(reason: .layoutUnavailable) },
            redraw: { [weak self] in self?.render() }
        )
    }

    // MARK: - Rendering

    /// Draws the panel again for the current viewport: what changed is outside
    /// the panel's own data, the shared-chat badge of the bottom border. Does
    /// nothing after ``stop()``.
    func redraw() {
        render()
    }

    /// Draws the panel for the current viewport and presents it, with
    /// ``border`` in its bottom border.
    private func render() {
        guard !isStopped else { return }
        let viewport = viewportWatch.frameViewport()
        // The interior width of `TerminalSubAgentDetailPanel.frameLines`.
        let width = max(1, viewport.columns - 4)
        let isTerminal = environment.standardErrorIsTerminal
        let statusRows = (pending.map { Status(kind: .info, text: $0.write.progressText) } ?? status)
            .map { Self.statusRows($0, width: width, standardErrorIsTerminal: isTerminal) } ?? []
        var headerRows: [String] = []
        var bodyRows: [String] = []
        if isLoading {
            bodyRows = [Self.loadingBodyRow(standardErrorIsTerminal: isTerminal)]
        } else if case .showing = panel.mode, let shownIndex {
            let record = records[shownIndex]
            if confirmingID == record.id {
                headerRows = Self.deleteConfirmationHeaderRows(standardErrorIsTerminal: isTerminal)
                bodyRows = Self.deleteConfirmationBodyRows(record, width: width)
            } else {
                headerRows = Self.headerRows(
                    record,
                    position: shownIndex + 1,
                    count: records.count,
                    width: width,
                    standardErrorIsTerminal: isTerminal
                ) + statusRows
                bodyRows = renderedDetail(record, width: width)
            }
        } else if case .choosing = panel.mode {
            headerRows = searchRows(width: width) + statusRows
        }
        panel.replace(headerRows: headerRows, bodyRows: bodyRows, frameRows: viewport.rows)
        environment.present(panel.frameLines(rows: viewport.rows, columns: viewport.columns, border: border))
    }

    /// What the bottom border says now: the unread shared-chat messages and
    /// the help of the mode the panel shows (``panelModeOverride(for:detailReturnsToList:)``
    /// for ``readerMode``: the list, an entry's detail that goes back to it or
    /// closes the panel, with the keys of the actions that apply, or the delete
    /// confirmation).
    var border: TerminalSubAgentDetailPanel.BorderStatus {
        TerminalSubAgentDetailPanel.BorderStatus(
            unreadSharedChatCount: environment.sharedChatUnreadCount(),
            help: isLoading
                ? Self.loadingHelpText
                : Self.panelModeOverride(for: readerMode, detailReturnsToList: returnsToList)?.helpText
        )
    }

    /// The rows of the detail of `record` at `width`, rendered again only when
    /// the entry or the width changed.
    private func renderedDetail(_ record: Record, width: Int) -> [String] {
        if let detailRows, detailRows.id == record.id, detailRows.width == width {
            return detailRows.rows
        }
        detailRenderCount += 1
        let rows = Self.bodyRows(record, width: width, standardErrorIsTerminal: environment.standardErrorIsTerminal)
        detailRows = DetailRows(id: record.id, width: width, rows: rows)
        return rows
    }

    // MARK: - Rows

    /// ``loadingRow``, muted on a terminal.
    nonisolated static func loadingBodyRow(standardErrorIsTerminal: Bool) -> String {
        muted(loadingRow, standardErrorIsTerminal: standardErrorIsTerminal)
    }

    /// The rows of the list's search (``searchRows(_:isEditing:isSearching:listedCount:totalCount:width:standardErrorIsTerminal:)``),
    /// then the failure of its last answer (``searchStatus``), if any; none
    /// while the search is neither typed nor applied to the list.
    private func searchRows(width: Int) -> [String] {
        guard isEditingSearch || !searchQuery.isEmpty else { return [] }
        let isTerminal = environment.standardErrorIsTerminal
        let rows = Self.searchRows(
            searchText,
            isEditing: isEditingSearch,
            isSearching: searchTask != nil,
            listedCount: listedRecords.count,
            totalCount: records.count,
            width: width,
            standardErrorIsTerminal: isTerminal
        )
        return rows + (searchStatus.map { Self.statusRows($0, width: width, standardErrorIsTerminal: isTerminal) } ?? [])
    }

    /// The rows of the list's search `text`:
    ///
    /// - `Search: ` and the text (``safeText(_:)``), which ends with
    ///   ``searchCursor`` while it is typed (`isEditing`). A row wider than
    ///   `width` shows ``searchCutMarker`` and the end of the text, so the
    ///   characters just typed stay in sight.
    /// - Muted, ``searchingRow`` while the search waits for the typing delay
    ///   or runs (`isSearching`); otherwise `Matches: N of M` (`listedCount`,
    ///   the entries the list shows, of `totalCount`, the entries the panel
    ///   read), or ``noMatchesRow`` when the list shows no entry.
    nonisolated static func searchRows(
        _ text: String,
        isEditing: Bool,
        isSearching: Bool,
        listedCount: Int,
        totalCount: Int,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let width = max(1, width)
        let prefix = "Search: "
        let cursor = isEditing ? searchCursor : ""
        let query = safeText(text)
        var row = prefix + query + cursor
        if TerminalANSIText.visibleWidth(row) > width {
            // The end of the text that fits after the prefix, the marker and the cursor.
            var room = width - TerminalANSIText.visibleWidth(prefix + searchCutMarker + cursor)
            var tail: [Character] = []
            for character in query.reversed() {
                let characterWidth = TerminalANSIText.visibleWidth(of: character)
                guard characterWidth <= room else { break }
                room -= characterWidth
                tail.append(character)
            }
            row = prefix + searchCutMarker + String(tail.reversed()) + cursor
        }
        let matches = if isSearching {
            searchingRow
        } else if listedCount == 0 {
            noMatchesRow
        } else {
            "Matches: \(listedCount) of \(totalCount)"
        }
        return [row, muted(matches, standardErrorIsTerminal: standardErrorIsTerminal)]
    }

    /// The cursor that ends the search row while the search is typed.
    nonisolated static let searchCursor = "\u{258F}"
    /// What stands for the beginning of a search too wide for its row.
    nonisolated static let searchCutMarker = "..."
    /// The second row of the search when it lists no entry.
    nonisolated static let noMatchesRow = "No entry matches the search."
    /// The second row of the search while it waits for the typing delay or
    /// runs.
    nonisolated static let searchingRow = "Searching…"

    /// The list's entries, in the order of `records`: a block of two rows per
    /// entry, whose id is the id (UUID) of its record.
    ///
    /// - The title row is ``entryMarker`` and the entry's ``Record/summary``,
    ///   whole: the panel cuts it only at its own width, so a wide terminal
    ///   shows more of it.
    /// - The detail row, which the panel indents under the summary, is the
    ///   creation time, the category and the tags, joined by ` · `
    ///   (``choiceDetail(_:standardErrorIsTerminal:)``).
    ///
    /// On a terminal the title row opens with a reset: the panel draws the
    /// focused entry in its accent, which so colors its `▸` alone. The dot is
    /// orange for an active entry and grey for an archived one, whose summary
    /// is muted too; the detail row is muted for every entry, so an archived
    /// entry stays quieter than the others whether it is focused or not.
    /// Without colors the dot cannot tell the states apart, and the detail row
    /// of an archived entry ends with ``MemoryEntry/archivedLabel`` instead.
    nonisolated static func choiceEntries(
        _ records: [Record],
        standardErrorIsTerminal: Bool
    ) -> [TerminalSubAgentDetailPanel.ChoiceEntry] {
        records.map { record in
            let detail = choiceDetail(record, standardErrorIsTerminal: standardErrorIsTerminal)
            guard standardErrorIsTerminal else {
                return TerminalSubAgentDetailPanel.ChoiceEntry(
                    id: record.id,
                    title: entryMarker + " " + record.summary,
                    details: [detail]
                )
            }
            let dotColor = record.isArchived ? TerminalStyle.Text.muted : TerminalStyle.Status.active
            let summary = record.isArchived ? muted(record.summary, standardErrorIsTerminal: true) : record.summary
            return TerminalSubAgentDetailPanel.ChoiceEntry(
                id: record.id,
                title: TerminalStyle.reset + dotColor + entryMarker + TerminalStyle.reset + " " + summary,
                details: [muted(detail, standardErrorIsTerminal: true)]
            )
        }
    }

    /// The detail row of an entry of the list, unstyled: its creation time,
    /// its category and its tags (left out when it has none), joined by
    /// ` · `; without colors (`standardErrorIsTerminal` false),
    /// ``MemoryEntry/archivedLabel`` ends the row of an archived entry.
    nonisolated static func choiceDetail(_ record: Record, standardErrorIsTerminal: Bool) -> String {
        MemoryEntry.metadataLine(
            time: record.time,
            category: record.category,
            tags: record.tags,
            trailing: record.isArchived && !standardErrorIsTerminal ? [MemoryEntry.archivedLabel] : []
        )
    }

    /// The header of an entry's detail: its title, in full (wrapped at
    /// `width`), then its place among the entries, muted, with the indicator
    /// ``MemoryEntry/archivedLabel`` after it for an archived entry (whose
    /// title is muted too on a terminal).
    nonisolated static func headerRows(
        _ record: Record,
        position: Int,
        count: Int,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        var place = "Entry \(position) of \(count)"
        if record.isArchived {
            place += " · \(MemoryEntry.archivedLabel)"
        }
        let title = record.isArchived
            ? muted(record.title, standardErrorIsTerminal: standardErrorIsTerminal)
            : record.title
        return TerminalANSIText.wrapPreservingWhitespace(title, width: max(1, width))
            + [muted(place, standardErrorIsTerminal: standardErrorIsTerminal)]
    }

    /// The body of an entry's detail: its metadata, one `Label: value` line
    /// each (the labels in the color of the JSON keys on a terminal), a blank
    /// row, then the whole content, every line wrapped at `width` with its
    /// indentation and blank lines kept; ``noContentRow`` for an entry whose
    /// content is blank.
    nonisolated static func bodyRows(
        _ record: Record,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let width = max(1, width)
        let palette = standardErrorIsTerminal ? TerminalMarkdownPalette.detected : nil
        var rows: [String] = []
        for field in record.fields {
            let label = field.label + ":"
            let line = palette.map { "\($0.syntaxProperty)\(label)\(TerminalStyle.reset)" } ?? label
            rows += TerminalANSIText.wrapPreservingWhitespace(line + " " + field.value, width: width)
        }
        rows.append("")
        guard !record.content.allSatisfy(\.isWhitespace) else { return rows + [noContentRow] }
        return rows + TerminalANSIText.wrapPreservingWhitespace(record.content, width: width)
    }

    private nonisolated static func muted(_ text: String, standardErrorIsTerminal: Bool) -> String {
        standardErrorIsTerminal ? "\(TerminalStyle.Text.muted)\(text)\(TerminalStyle.reset)" : text
    }

    /// The rows of `status`, wrapped at `width`: the failures in the color of
    /// the failure messages, the rest in the one of the system messages.
    nonisolated static func statusRows(
        _ status: Status,
        width: Int,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        let rows = TerminalANSIText.wrapPreservingWhitespace(status.text, width: max(1, width))
        guard standardErrorIsTerminal else { return rows }
        let color = status.kind == .failure ? TerminalStyle.Text.failureMessage : TerminalStyle.Text.systemMessage
        return rows.map { "\(color)\($0)\(TerminalStyle.reset)" }
    }

    /// The header of the delete confirmation: the question.
    nonisolated static func deleteConfirmationHeaderRows(standardErrorIsTerminal: Bool) -> [String] {
        let question = "Delete this entry?"
        return [
            standardErrorIsTerminal
                ? "\(TerminalStyle.Text.failureMessage)\(question)\(TerminalStyle.reset)"
                : question
        ]
    }

    /// The body of the delete confirmation: the entry's title in full (wrapped
    /// at `width`), its id, and what deleting means. The keys are in the bottom
    /// border (``deleteConfirmationOverride``).
    nonisolated static func deleteConfirmationBodyRows(_ record: Record, width: Int) -> [String] {
        let width = max(1, width)
        return TerminalANSIText.wrapPreservingWhitespace(record.title, width: width)
            + ["", "ID: \(record.id)", ""]
            + TerminalANSIText.wrapPreservingWhitespace(
                "This removes the entry from the project memory for good: it cannot be undone, and archiving keeps it. Press Y to delete it, N or Esc to keep it.",
                width: width
            )
    }

    // MARK: - Text of the entries

    /// `text` as safe to draw as it is on the terminal: the lines kept, every
    /// control character replaced with a visible inert text
    /// (`SharedChatMentionParser.terminalSafeText`). That sanitizer stops at
    /// the size of a shared-chat message (`AgentSharedChat.maximumMessageLength`
    /// scalars, at most `AgentSharedChat.maximumMessageUTF8Length` bytes) with
    /// an ellipsis, which would cut a long entry short. It works one scalar at
    /// a time, so `text` goes through it in blocks of that many scalars, each
    /// within both limits, and the results join: the whole text, sanitized as
    /// it would be in one piece.
    nonisolated static func safeText(_ text: String) -> String {
        let blockSize = AgentSharedChat.maximumMessageLength
        var result = ""
        var block = String.UnicodeScalarView()
        var count = 0
        for scalar in text.unicodeScalars {
            block.append(scalar)
            count += 1
            if count == blockSize {
                result += SharedChatMentionParser.terminalSafeText(String(block))
                block = String.UnicodeScalarView()
                count = 0
            }
        }
        if count > 0 {
            result += SharedChatMentionParser.terminalSafeText(String(block))
        }
        return result
    }

    /// ``safeText(_:)`` on one line: every whitespace run becomes one space,
    /// and the ends are trimmed.
    nonisolated static func safeLine(_ text: String) -> String {
        safeText(text)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private struct DetailRows {
        let id: String
        let width: Int
        let rows: [String]
    }
}
