//
//  TerminalArtifactsPanelController.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 08/11/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// Drives the `/artifacts` panel on the layout of the `/subagent` detail
/// (``TerminalSubAgentDetailPanel``, titled ``title``): it lets the operator
/// pick a changed file, shows the diff of the file picked, and presents the
/// framed panel through its ``Environment``.
///
/// The panel behaves as the `/tools logs` panel does
/// (``TerminalToolLogPanelController``): it opens at once on ``loadingRow``
/// (``load()``) and reads the snapshot in the background, since the read of
/// the turn in progress diffs every file it changed: only `Esc` and `q`, which
/// close the panel and cancel the read, act meanwhile. As in that panel the
/// list goes from the oldest file to the newest and opens focused on the
/// newest (last) row, scrolled to the bottom, and a single file opens its diff
/// directly. A read without files closes the panel and says so
/// (``Environment/loadFoundNoArtifacts``).
///
/// The data is the session's ``ChatFileArtifactSnapshot`` (one ``Entry`` per
/// file of each turn, ``entries(_:)``), which the controller reads when the
/// panel loads and then only when it is asked to (``reload()``): the terminal
/// asks after every live or sealed artifact and at the end of a turn, never
/// on a timer. The reads never overlap and the requests coalesce: a request
/// during a read, or within ``Environment/reloadInterval`` after one, is
/// served by one more read once the interval elapsed; a request while the
/// panel loads is served once it has loaded. A read is applied only when no
/// later read was, so an earlier read never replaces a newer one.
///
/// The list shows each file on one row, whose columns line up from one row to
/// the next (``choiceEntries(_:standardErrorIsTerminal:)``), one blank row
/// apart whatever the number of rows. In the diff of a
/// file picked from the list `Esc` goes back to the list, focused on that
/// file, and closes the panel from there; in the diff the panel opened on
/// directly (the only file) `Esc` closes the panel.
///
/// The list title counts its unread entries and its total entries. A row opens
/// unread, flagged by ``unreadMarker`` in its first column, and
/// stays so until the operator opens the file's diff (``Entry/readed``):
/// opening the panel, scrolling the list, moving its focus and reading again
/// never count. The controller records the reading through
/// ``Environment/markEntryRead`` when it shows the diff, also in the panel
/// that opened directly on the only file, and takes the ids already read from
/// ``Environment/readEntryIDs`` at every opening and every read, so the state
/// outlives the panel and the reads of the same row. It keeps none of its own
/// and saves none.
///
/// A read keeps the list's focus on the entry it was on (by ``Entry/id``) and
/// a diff's scroll position. A file's diff opens at its first rows and never
/// follows its end, so a read that changes the diff leaves the rows the
/// operator reads in place. When a read no longer lists the file shown, the
/// panel keeps the last rows it drew of it. Nothing is saved.
///
/// A file's diff shows the changed lines with their context. For a file whose
/// evidence holds its complete old and new texts and that has lines outside
/// those hunks (``FileChangeArtifactDiff/canShowWholeFile(_:contextLines:lineLimit:)``),
/// `F` switches it to the whole file with its changes highlighted, and back
/// (``showsWholeFile``): the choice holds from one file to the next while the
/// panel is open, the header says `whole file` while it shows it, and the
/// bottom border offers the key (``TerminalInteractiveLineReader/SubAgentDetailMode/artifactDetail(showsWholeFile:)``,
/// ``readerMode``) only on a file that can. A read that changes whether the file
/// can is told to the terminal (``Environment/modeDidChange``), and one that
/// changes the view the choice gives it draws the other view from its first rows.
///
/// Every frame is drawn for the viewport of the moment
/// (``Environment/viewport``), checked every
/// ``Environment/viewportPollInterval`` and at every resize signal; the check
/// closes the controller with ``CloseReason/layoutUnavailable`` once the
/// screen fell back to append-only output (``Environment/isCancelled``), as
/// the `/subagent` detail does.
///
/// After ``stop()`` the controller never calls ``Environment/present``,
/// ``Environment/onClosed``, ``Environment/modeDidChange`` or
/// ``Environment/loadFoundNoArtifacts`` again, not even from a read still in
/// flight.
@ChatSessionActor
final class TerminalArtifactsPanelController: TerminalPanelController {
    /// Why the panel closed: the reasons of the `/subagent` detail, since the
    /// terminal closes both panels in one teardown.
    typealias CloseReason = TerminalSubAgentDetailController.CloseReason

    /// One changed file of one turn, as the panel lists it.
    struct Entry: Sendable, Equatable {
        /// Unique in a snapshot and stable across reads: the turn number and
        /// the file's absolute path.
        let id: String
        let turnNumber: UInt64
        /// Whether the turn is the one in progress.
        let isInProgress: Bool
        let artifact: FileChangeArtifact
        /// Whether the operator opened the file's diff (``show(entryID:)``).
        /// An entry is born unread, and so is every new one, also of a file
        /// already read in an earlier turn.
        var readed = false
    }

    /// Everything the controller reads, waits for, and draws through.
    struct Environment: TerminalPanelEnvironment {
        /// The session's file artifacts now
        /// (``ChatSessionController/fileArtifactSnapshot()``).
        var snapshot: @ChatSessionActor () async -> ChatFileArtifactSnapshot
        /// The rows and columns of the panel's frame, read at every frame.
        var viewport: @ChatSessionActor () -> (rows: Int, columns: Int)
        /// Shows a frame: exactly `viewport().rows` lines, each
        /// `viewport().columns` wide.
        var present: @ChatSessionActor (_ lines: [String]) -> Void
        /// Whether the screen fell back to append-only output.
        var isCancelled: @ChatSessionActor () -> Bool
        /// Called once when the controller closes itself (``close(reason:)``).
        var onClosed: @ChatSessionActor (CloseReason) async -> Void
        /// Called when the panel moves between the file list (`isChoosing`)
        /// and a file's diff, and when the keys of a file's diff change while
        /// it stays shown (the operator switched it to the whole file, or a
        /// read gave the file its complete texts or took them away): the
        /// terminal then routes the keys as ``readerMode`` says.
        var modeDidChange: @ChatSessionActor (_ isChoosing: Bool) async -> Void = { _ in }
        /// Called once when the read of ``load()`` ends without files, while
        /// the panel still shows ``loadingRow``: the terminal closes the panel
        /// and says why.
        var loadFoundNoArtifacts: @ChatSessionActor () async -> Void = { }
        /// The shared-chat messages not read yet, read at every frame for the
        /// badge of the bottom border
        /// (``TerminalSubAgentDetailPanel/BorderStatus/unreadSharedChatCount``).
        var sharedChatUnreadCount: @ChatSessionActor () -> Int = { 0 }
        /// The ids of the entries already read (``Entry/readed``), read at every
        /// opening and every read of the snapshot. None by default.
        var readEntryIDs: @ChatSessionActor () -> Set<String> = { [] }
        /// Records that the entry `entryID` was read: the controller calls it
        /// when it shows the entry's diff, and only then. Nothing by default.
        var markEntryRead: @ChatSessionActor (_ entryID: String) -> Void = { _ in }
        /// Whether the rows carry ANSI styling.
        var standardErrorIsTerminal: Bool
        /// Waits for a duration; throws when its task is cancelled.
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// The shortest time between the starts of two reads.
        var reloadInterval: Duration = .milliseconds(500)
        /// How often the viewport is compared with the last frame's.
        var viewportPollInterval: Duration = .milliseconds(200)
        /// Subscribes `observer` to the terminal resize signals and returns
        /// the cancellation of the subscription.
        var subscribeResize: (_ observer: @escaping @Sendable () -> Void) -> (@Sendable () -> Void) = TerminalPanelViewportWatch.subscribeToTerminalResize
    }

    /// The label of the panel's top border.
    nonisolated static let title = " 🪬 Artifacts "
    /// The body of a binary file's detail.
    nonisolated static let binaryRow = FileChangePresentationText.binaryFileDiff
    /// The body of the detail of a file without a diff to show.
    nonisolated static let noDiffRow = FileChangePresentationText.noDiff
    /// The glyph in the first column of the list's rows whose file was not
    /// opened yet. It is not the `▸` the panel draws before the focused row,
    /// and one column wide, as the space that takes its place on a row read.
    nonisolated static let unreadMarker = "●"
    /// The help of the bottom border while ``load()`` reads the snapshot: only
    /// `Esc` (and `q`) act, closing the panel.
    nonisolated static let loadingHelpText = TerminalToolLogPanelController.loadingHelpText

    // MARK: State

    let environment: Environment
    /// The panel as the last frame drew it.
    var panel = TerminalSubAgentDetailPanel(title: TerminalArtifactsPanelController.title)
    /// The entries of the latest snapshot applied.
    var entries: [Entry] = []
    /// Whether the panel opened on the list (``open(choosing:)``), so that
    /// `Esc` in a file's diff goes back to it. `false` for a panel that opened
    /// directly on a file (``open(entryID:in:)``), which `Esc` closes.
    var returnsToList = false
    /// The id of the file shown; `nil` while the operator chooses one.
    private(set) var entryID: String?
    /// The latest entry of the file shown. It stays when a read no longer
    /// lists the file.
    var entry: Entry?
    /// ``stop()`` ran: the controller calls nothing from now on.
    private(set) var isStopped = false
    /// The panel shows ``loadingRow`` while ``load()`` reads the snapshot.
    private(set) var isLoading = false
    /// The diff renderings (the cache missed), for tests.
    private(set) var diffRenderCount = 0

    /// The read of ``load()`` in flight.
    private var loadTask: Task<Void, Never>?
    /// A read was asked and not started yet.
    var reloadRequested = false
    /// Serves the requested reads, one at a time; `nil` while none is asked.
    var reloadTask: Task<Void, Never>?
    /// The reads started, and the one whose snapshot is applied.
    var startedReadCount: UInt64 = 0
    var appliedRead: UInt64 = 0
    /// The viewport checks: the poll, the resize subscription, and the
    /// viewport of the last frame presented.
    let viewportWatch: TerminalPanelViewportWatch
    private var diffRows: DiffRows?

    /// Whether the operator switched the diff to the whole file (``toggleWholeFile()``,
    /// `F`). It is a preference of the panel: it holds from one file to the
    /// next while the panel is open, and takes effect only on a file that can
    /// show its whole file (``isShowingWholeFile(of:)``).
    var showsWholeFile = false
    /// Whether the file last asked about can show its whole file, so that
    /// the key routing and every frame do not diff it again.
    var wholeFileAvailability: WholeFileAvailability?
    /// The keys of the reader the terminal was told last
    /// (``Environment/modeDidChange``), to tell it again only when a read
    /// changes them.
    var reportedReaderMode: TerminalInteractiveLineReader.SubAgentDetailMode?

    init(environment: Environment) {
        self.environment = environment
        viewportWatch = environment.makeViewportWatch()
    }

    // MARK: - Opening and closing

    /// Draws the panel at once on ``loadingRow``, then reads the snapshot in
    /// the background (``Environment/snapshot``). Its files open as
    /// ``open(choosing:)`` opens them, or as ``open(entryID:in:)`` opens the
    /// only file's diff, and ``Environment/modeDidChange`` tells whether the
    /// list or that diff is shown. A snapshot without files is reported
    /// through ``Environment/loadFoundNoArtifacts``. While the read runs only
    /// `Esc` and `q` act: they close the panel, and ``stop()`` cancels the
    /// read. A ``reload()`` asked meanwhile is served once the panel has
    /// loaded. Does nothing after ``stop()``, or while a read of this kind
    /// runs.
    func load() {
        guard !isStopped, loadTask == nil else { return }
        isLoading = true
        entries = []
        returnsToList = false
        entryID = nil
        entry = nil
        diffRows = nil
        panel = TerminalSubAgentDetailPanel(mode: .showing, availability: .loading, title: Self.title)
        panel.isFollowing = false
        render()
        watchViewport()
        loadTask = Task { [weak self] in
            await self?.finishLoading()
        }
    }

    /// Reads the snapshot for ``load()`` and opens the panel on it, unless the
    /// controller stopped meanwhile or a later read was applied.
    private func finishLoading() async {
        startedReadCount &+= 1
        let read = startedReadCount
        let snapshot = await environment.snapshot()
        guard !isStopped, !Task.isCancelled, isLoading, read > appliedRead else { return }
        appliedRead = read
        isLoading = false
        loadTask = nil
        let loaded = Self.entries(snapshot, readEntryIDs: environment.readEntryIDs())
        switch loaded.count {
        case 0:
            await environment.loadFoundNoArtifacts()
            return
        case 1:
            open(entryID: loaded[0].id, in: snapshot)
        default:
            open(choosing: snapshot)
        }
        await notifyModeDidChange(isChoosing: loaded.count > 1)
        // A change reported while the panel was loading.
        if reloadRequested {
            reload()
        }
    }

    /// Shows the list of the files of `snapshot` (``entries(_:readEntryIDs:)``),
    /// focused on the last (the newest); a file's diff opened from it goes back to it with
    /// `Esc`. Records no reading. Does nothing after ``stop()``.
    func open(choosing snapshot: ChatFileArtifactSnapshot) {
        guard !isStopped else { return }
        endLoading()
        entries = Self.entries(snapshot, readEntryIDs: environment.readEntryIDs())
        returnsToList = true
        showList(focusing: nil)
        watchViewport()
    }

    /// Shows the diff of the file `entryID` of `snapshot`, which counts as a
    /// reading of the file; `Esc` closes the panel there, which has no list to
    /// go back to. Does nothing after ``stop()``.
    func open(entryID: String, in snapshot: ChatFileArtifactSnapshot) {
        guard !isStopped else { return }
        endLoading()
        entries = Self.entries(snapshot, readEntryIDs: environment.readEntryIDs())
        returnsToList = false
        show(entryID: entryID)
        watchViewport()
    }

    /// Applies a key of the panel. While the panel loads only Esc/`q` act,
    /// closing it. In the file list ↑/↓ move the focus,
    /// stopping at the first and last files (no reading is recorded), Enter
    /// shows the focused file (the reading is recorded) and Esc/`q` close;
    /// in a file's diff the
    /// scrolling keys scroll, `F` switches between the changed lines and the
    /// whole file of a file that can show it (``toggleWholeFile()``, drawn from
    /// the first rows of the other view) and Esc goes back to the list when the
    /// panel opened on it (``returnsToList``, with the focus on that file, and
    /// ``Environment/modeDidChange`` told), otherwise, or when no file is
    /// listed any more, it closes (the panel is modal: `q` and Enter never
    /// reach the prompt there, the routing swallows them). The list's `q`
    /// (``TerminalSubAgentDetailAction/closeList``) that reaches a file's diff
    /// was typed ahead of the switch to it and is ignored. Every other key is
    /// ignored, and so is every key after ``stop()``.
    func handle(_ action: TerminalSubAgentDetailAction) async {
        guard await !handleShared(action) else { return }
        switch (panel.mode, action) {
        case let (.choosing(choices, focusedIndex), .confirm):
            guard !choices.isEmpty else { return }
            show(entryID: choices[min(max(0, focusedIndex), choices.count - 1)].id)
            await notifyModeDidChange(isChoosing: false)
        case (.choosing, .close), (.choosing, .closeList):
            await close(reason: .dismissed)
        case (.showing, .close):
            guard returnsToList, !entries.isEmpty else {
                await close(reason: .dismissed)
                return
            }
            showList(focusing: entryID)
            await notifyModeDidChange(isChoosing: true)
        case (.showing, .toggleWholeFile):
            await toggleWholeFile()
        default:
            return
        }
    }

    /// Asks for a read of the snapshot, then draws it. Coalesced with the
    /// read in flight and the ones asked within
    /// ``Environment/reloadInterval`` (see the type). Does nothing after
    /// ``stop()``.
    func reload() {
        guard !isStopped else { return }
        reloadRequested = true
        // While the panel loads the request waits: ``finishLoading()`` serves it.
        guard reloadTask == nil, !isLoading else { return }
        let sleep = environment.sleep
        let interval = environment.reloadInterval
        reloadTask = Task { [weak self] in
            while await self?.readIfRequested() == true {
                do {
                    try await sleep(interval)
                } catch {
                    return
                }
            }
        }
    }

    /// Stops the controller: cancels the read of ``load()`` in flight, the
    /// reads, the viewport checks, and the resize subscription. The controller
    /// calls nothing from now on. Idempotent.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        endLoading()
        reloadTask?.cancel()
        reloadTask = nil
        viewportWatch.stop()
    }

    /// Leaves the loading state, cancelling the read still in flight.
    private func endLoading() {
        isLoading = false
        loadTask?.cancel()
        loadTask = nil
    }

    // MARK: - Reads

    /// Draws the list of the current entries, focused on the entry
    /// `focusedID` (the last, the newest, when `nil` or no longer listed), and
    /// leaves the file's diff.
    func showList(focusing focusedID: String?) {
        entryID = nil
        entry = nil
        let choices = Self.choiceEntries(entries, standardErrorIsTerminal: environment.standardErrorIsTerminal)
        panel = TerminalSubAgentDetailPanel(
            mode: .choosing(
                entries: choices,
                focusedIndex: focusedID.flatMap { id in choices.firstIndex { $0.id == id } }
                    ?? max(0, choices.count - 1)
            ),
            availability: .available,
            title: listTitle
        )
        render()
    }

    /// The counts come from the entries currently displayed, not the composer badge.
    var listTitle: String {
        let unread = entries.filter { !$0.readed }.count
        return " 🪬 Artifacts (\(unread) unread / \(entries.count) total) "
    }

    /// Shows the diff of the entry `entryID` and records its reading: the
    /// only place a reading is recorded.
    func show(entryID: String) {
        self.entryID = entryID
        markRead(entryID)
        entry = entries.first { $0.id == entryID }
        panel = TerminalSubAgentDetailPanel(mode: .showing, availability: .available, title: Self.title)
        // A diff opens at its first rows.
        panel.isFollowing = false
        render()
    }

    // MARK: - Rendering

    /// Draws the panel for the current viewport and presents it, with
    /// ``border`` in its bottom border.
    func render() {
        guard !isStopped else { return }
        let viewport = viewportWatch.frameViewport()
        var headerRows: [String] = []
        var bodyRows: [String] = []
        if isLoading {
            bodyRows = [Self.loadingBodyRow(standardErrorIsTerminal: environment.standardErrorIsTerminal)]
        } else if case .showing = panel.mode, let entry {
            // The interior width of `TerminalSubAgentDetailPanel.frameLines`.
            let width = max(1, viewport.columns - 4)
            let wholeFile = isShowingWholeFile(of: entry.artifact)
            headerRows = Self.headerRows(
                entry,
                width: width,
                showsWholeFile: wholeFile,
                standardErrorIsTerminal: environment.standardErrorIsTerminal
            )
            bodyRows = renderedDiff(entry.artifact, width: width, showsWholeFile: wholeFile)
        }
        present(headerRows: headerRows, bodyRows: bodyRows, viewport: viewport)
    }

    /// What the bottom border says now: the unread shared-chat messages and
    /// the help of the mode the panel shows (the list, or a file's diff that
    /// goes back to it or closes the panel).
    var border: TerminalSubAgentDetailPanel.BorderStatus {
        guard !isLoading else {
            return TerminalSubAgentDetailPanel.BorderStatus(
                unreadSharedChatCount: environment.sharedChatUnreadCount(),
                help: Self.loadingHelpText
            )
        }
        return TerminalSubAgentDetailPanel.BorderStatus(
            unreadSharedChatCount: environment.sharedChatUnreadCount(),
            help: TerminalDetailPanel.Kind.artifacts
                .panelModeOverride(for: readerMode, detailReturnsToList: returnsToList)?.helpText
        )
    }

    /// The rows of the diff of `artifact` at `width`, as its changed lines or,
    /// with `showsWholeFile`, as the whole file, rendered again only when the
    /// artifact, the width or the view changed.
    private func renderedDiff(_ artifact: FileChangeArtifact, width: Int, showsWholeFile: Bool) -> [String] {
        if let diffRows, diffRows.artifact == artifact, diffRows.width == width,
           diffRows.showsWholeFile == showsWholeFile {
            return diffRows.rows
        }
        diffRenderCount += 1
        let rows = Self.bodyRows(
            artifact,
            width: width,
            showsWholeFile: showsWholeFile,
            standardErrorIsTerminal: environment.standardErrorIsTerminal
        )
        diffRows = DiffRows(artifact: artifact, width: width, showsWholeFile: showsWholeFile, rows: rows)
        return rows
    }
}
