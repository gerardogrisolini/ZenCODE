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
final class TerminalMemoryPanelController: TerminalPanelController {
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

    // MARK: State

    let environment: Environment
    /// The panel as the last frame drew it.
    var panel = TerminalSubAgentDetailPanel(title: TerminalMemoryPanelController.title)
    /// The entries in display order: the order of the read, the newest first.
    var records: [Record] = []
    /// The search the operator typed in the list, as typed (newlines and tabs
    /// as spaces, at most `ChatMemorySearchQuery.maximumLength` characters).
    var searchText = "" {
        didSet { searchQuery = ChatMemorySearchQuery(searchText) }
    }
    /// The query of ``searchText`` (white space runs reduced to one space,
    /// none at either end), computed again at every change of it: the text
    /// the search runs with. Empty: no search, the list shows every entry.
    private(set) var searchQuery = ChatMemorySearchQuery("")
    /// Whether the operator is typing the search: every character typed in
    /// the list goes to it.
    var isEditingSearch = false
    /// The ids (UUIDs) of the entries the last answer of the search found,
    /// most relevant first: none for a search that failed. `nil` while no
    /// answer came since the search was last empty.
    var searchHits: [String]?
    /// Why the last answer of the search lists no entry: the search failed.
    /// The list shows it under the search until an answer of the search
    /// succeeds or the search is cleared.
    var searchStatus: Status?
    /// The search in flight (waiting for the typing delay or running), if
    /// any: the list shows ``searchingRow`` meanwhile. Kept for tests to
    /// await its end.
    var searchTask: Task<Void, Never>?
    /// Counts the searches started and cancelled: an answer is applied only
    /// while its search is the current one.
    var searchGeneration = 0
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
    var returnsToList = false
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
    var permitted: Actions = []
    /// The write in flight, if any: only one at a time.
    var pending: PendingWrite?
    /// The entry whose delete the panel asks to confirm.
    var confirmingID: String?
    /// What the last write came to, until the operator moves to another view.
    var status: Status?

    /// A write in flight: what it does, and to which entry (its UUID).
    struct PendingWrite: Sendable, Equatable {
        let write: Write
        let id: String
    }

    /// The viewport checks: the poll, the resize subscription, and the
    /// viewport of the last frame presented.
    let viewportWatch: TerminalPanelViewportWatch
    /// The rows of the detail last rendered, kept for its entry and its width.
    var detailRows: DetailRows?
    /// The read of ``load(_:)`` in flight, kept for tests to await its end.
    private(set) var loadTask: Task<Void, Never>?
    /// The read of ``load(_:)``, kept to read the entries again when an entry
    /// turns out to be gone.
    var reader: (@Sendable () async throws -> [MemoryEntry])?
    /// The write in flight, kept for tests to await its end.
    var writeTask: Task<Void, Never>?

    init(environment: Environment) {
        self.environment = environment
        viewportWatch = environment.makeViewportWatch()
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
    enum LoadOutcome: Sendable {
        case records([Record])
        case failed(String)
    }

    /// Runs `read` and turns its newest-first entries into records, off the
    /// session actor.
    nonisolated static func readOutcome(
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
        guard await !handleShared(action) else { return }
        switch (panel.mode, action) {
        case let (.choosing(choices, focusedIndex), .confirm):
            guard !choices.isEmpty else { return }
            let id = choices[min(max(0, focusedIndex), choices.count - 1)].id
            guard records.contains(where: { $0.id == id }) else { return }
            isEditingSearch = false
            status = nil
            show(id: id)
            await environment.modeDidChange(false)
        case (.choosing, .close):
            guard isEditingSearch || !searchQuery.isEmpty else {
                await close(reason: .dismissed)
                return
            }
            await applySearch("", isEditing: false)
        case (.choosing, .closeList):
            guard !isEditingSearch else { return }
            await close(reason: .dismissed)
        case let (.choosing, .memorySearch(search)):
            await handleSearch(search)
        case (.showing, .close):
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
        case let (.showing, .memoryEntry(entryAction)):
            await handleEntryAction(entryAction)
        default:
            return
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

    // MARK: - Modes

    /// Draws the list of the entries the search leaves (``listedRecords``),
    /// focused on the entry `focusedIndex` of it (the first when `nil`), and
    /// leaves an entry's detail, dropping its rows. A search that leaves no
    /// entry draws an empty list.
    func showList(focusing focusedIndex: Int?) {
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
    func show(id: String) {
        detailRows = nil
        shownID = id
        panel = TerminalSubAgentDetailPanel(mode: .showing, availability: .available, title: Self.title)
        // A detail opens at its first rows.
        panel.isFollowing = false
        render()
    }

    // MARK: - Rendering

    /// Draws the panel for the current viewport and presents it, with
    /// ``border`` in its bottom border.
    func render() {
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
        present(headerRows: headerRows, bodyRows: bodyRows, viewport: viewport)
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
}
