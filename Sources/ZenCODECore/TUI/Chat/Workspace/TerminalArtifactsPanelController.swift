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
final class TerminalArtifactsPanelController {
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
    struct Environment {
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
        var modeDidChange: @ChatSessionActor (_ isChoosing: Bool) async -> Void
        /// Called once when the read of ``load()`` ends without files, while
        /// the panel still shows ``loadingRow``: the terminal closes the panel
        /// and says why.
        var loadFoundNoArtifacts: @ChatSessionActor () async -> Void
        /// The shared-chat messages not read yet, read at every frame for the
        /// badge of the bottom border
        /// (``TerminalSubAgentDetailPanel/BorderStatus/unreadSharedChatCount``).
        var sharedChatUnreadCount: @ChatSessionActor () -> Int
        /// The ids of the entries already read (``Entry/readed``), read at every
        /// opening and every read of the snapshot. None by default.
        var readEntryIDs: @ChatSessionActor () -> Set<String>
        /// Records that the entry `entryID` was read: the controller calls it
        /// when it shows the entry's diff, and only then. Nothing by default.
        var markEntryRead: @ChatSessionActor (_ entryID: String) -> Void
        /// Whether the rows carry ANSI styling.
        var standardErrorIsTerminal: Bool
        /// Waits for a duration; throws when its task is cancelled.
        var sleep: @Sendable (Duration) async throws -> Void
        /// The shortest time between the starts of two reads.
        var reloadInterval: Duration
        /// How often the viewport is compared with the last frame's.
        var viewportPollInterval: Duration
        /// Subscribes `observer` to the terminal resize signals and returns
        /// the cancellation of the subscription.
        var subscribeResize: (_ observer: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)

        init(
            snapshot: @escaping @ChatSessionActor () async -> ChatFileArtifactSnapshot,
            viewport: @escaping @ChatSessionActor () -> (rows: Int, columns: Int),
            present: @escaping @ChatSessionActor (_ lines: [String]) -> Void,
            isCancelled: @escaping @ChatSessionActor () -> Bool,
            onClosed: @escaping @ChatSessionActor (CloseReason) async -> Void,
            modeDidChange: @escaping @ChatSessionActor (_ isChoosing: Bool) async -> Void = { _ in },
            loadFoundNoArtifacts: @escaping @ChatSessionActor () async -> Void = { },
            sharedChatUnreadCount: @escaping @ChatSessionActor () -> Int = { 0 },
            readEntryIDs: @escaping @ChatSessionActor () -> Set<String> = { [] },
            markEntryRead: @escaping @ChatSessionActor (_ entryID: String) -> Void = { _ in },
            standardErrorIsTerminal: Bool,
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            reloadInterval: Duration = .milliseconds(500),
            viewportPollInterval: Duration = .milliseconds(200),
            subscribeResize: @escaping (_ observer: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)
                = TerminalPanelViewportWatch.subscribeToTerminalResize
        ) {
            self.snapshot = snapshot
            self.viewport = viewport
            self.present = present
            self.isCancelled = isCancelled
            self.onClosed = onClosed
            self.modeDidChange = modeDidChange
            self.loadFoundNoArtifacts = loadFoundNoArtifacts
            self.sharedChatUnreadCount = sharedChatUnreadCount
            self.readEntryIDs = readEntryIDs
            self.markEntryRead = markEntryRead
            self.standardErrorIsTerminal = standardErrorIsTerminal
            self.sleep = sleep
            self.reloadInterval = reloadInterval
            self.viewportPollInterval = viewportPollInterval
            self.subscribeResize = subscribeResize
        }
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
    /// The body of the panel while ``load()`` reads the snapshot: the one of
    /// the `/tools logs` panel (``TerminalToolLogPanelController/loadingRow``).
    nonisolated static let loadingRow = TerminalToolLogPanelController.loadingRow
    /// The help of the bottom border while ``load()`` reads the snapshot: only
    /// `Esc` (and `q`) act, closing the panel.
    nonisolated static let loadingHelpText = TerminalToolLogPanelController.loadingHelpText

    // MARK: State

    private let environment: Environment
    /// The panel as the last frame drew it.
    private(set) var panel = TerminalSubAgentDetailPanel(title: TerminalArtifactsPanelController.title)
    /// The entries of the latest snapshot applied.
    private(set) var entries: [Entry] = []
    /// Whether the panel opened on the list (``open(choosing:)``), so that
    /// `Esc` in a file's diff goes back to it. `false` for a panel that opened
    /// directly on a file (``open(entryID:in:)``), which `Esc` closes.
    private(set) var returnsToList = false
    /// The id of the file shown; `nil` while the operator chooses one.
    private(set) var entryID: String?
    /// The latest entry of the file shown. It stays when a read no longer
    /// lists the file.
    private(set) var entry: Entry?
    /// ``stop()`` ran: the controller calls nothing from now on.
    private(set) var isStopped = false
    /// The panel shows ``loadingRow`` while ``load()`` reads the snapshot.
    private(set) var isLoading = false
    /// The snapshot reads, for tests.
    private(set) var snapshotReadCount = 0
    /// The diff renderings (the cache missed), for tests.
    private(set) var diffRenderCount = 0

    /// The read of ``load()`` in flight.
    private var loadTask: Task<Void, Never>?
    /// A read was asked and not started yet.
    private var reloadRequested = false
    /// Serves the requested reads, one at a time; `nil` while none is asked.
    private var reloadTask: Task<Void, Never>?
    /// The reads started, and the one whose snapshot is applied.
    private var startedReadCount: UInt64 = 0
    private var appliedRead: UInt64 = 0
    /// The viewport checks: the poll, the resize subscription, and the
    /// viewport of the last frame presented.
    private let viewportWatch: TerminalPanelViewportWatch
    private var diffRows: DiffRows?

    /// Whether the operator switched the diff to the whole file (``toggleWholeFile()``,
    /// `F`). It is a preference of the panel: it holds from one file to the
    /// next while the panel is open, and takes effect only on a file that can
    /// show its whole file (``isShowingWholeFile(of:)``).
    private(set) var showsWholeFile = false
    /// Whether the file last asked about can show its whole file, so that
    /// the key routing and every frame do not diff it again.
    private var wholeFileAvailability: WholeFileAvailability?
    /// The keys of the reader the terminal was told last
    /// (``Environment/modeDidChange``), to tell it again only when a read
    /// changes them.
    private var reportedReaderMode: TerminalInteractiveLineReader.SubAgentDetailMode?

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
        snapshotReadCount += 1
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
        guard !isStopped else { return }
        if isLoading {
            // Nothing to choose or scroll yet: only closing acts.
            switch action {
            case .close, .closeList:
                await close(reason: .dismissed)
            case .scrollUp, .scrollDown, .pageUp, .pageDown, .top, .bottom,
                 .focusPrevious, .focusNext, .confirm, .memoryEntry, .memorySearch, .toggleWholeFile:
                break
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
                show(entryID: choices[min(max(0, focusedIndex), choices.count - 1)].id)
                await notifyModeDidChange(isChoosing: false)
            case .close, .closeList:
                await close(reason: .dismissed)
            case .pageUp, .pageDown, .top, .bottom, .memoryEntry, .memorySearch, .toggleWholeFile:
                return
            }
        case .showing:
            switch action {
            case .scrollUp, .scrollDown, .pageUp, .pageDown, .top, .bottom:
                panel.apply(action, frameRows: environment.viewport().rows)
                // The diff keeps its position: it never follows its end.
                panel.isFollowing = false
                render()
            case .close:
                guard returnsToList, !entries.isEmpty else {
                    await close(reason: .dismissed)
                    return
                }
                showList(focusing: entryID)
                await notifyModeDidChange(isChoosing: true)
            case .toggleWholeFile:
                await toggleWholeFile()
            case .focusPrevious, .focusNext, .confirm, .closeList, .memoryEntry, .memorySearch:
                return
            }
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

    /// Stops the controller, then reports `reason` through
    /// ``Environment/onClosed``. Only the first call after the controller
    /// opened reports; a call after ``stop()`` does nothing.
    func close(reason: CloseReason) async {
        guard !isStopped else { return }
        stop()
        await environment.onClosed(reason)
    }

    // MARK: - Reads

    /// Draws the list of the current entries, focused on the entry
    /// `focusedID` (the last, the newest, when `nil` or no longer listed), and
    /// leaves the file's diff.
    private func showList(focusing focusedID: String?) {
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
    private var listTitle: String {
        let unread = entries.filter { !$0.readed }.count
        return " 🪬 Artifacts (\(unread) unread / \(entries.count) total) "
    }

    /// Shows the diff of the entry `entryID` and records its reading: the
    /// only place a reading is recorded.
    private func show(entryID: String) {
        self.entryID = entryID
        markRead(entryID)
        entry = entries.first { $0.id == entryID }
        panel = TerminalSubAgentDetailPanel(mode: .showing, availability: .available, title: Self.title)
        // A diff opens at its first rows.
        panel.isFollowing = false
        render()
    }

    // MARK: - Whole file

    /// Whether `artifact` can show its whole file, with the changes highlighted,
    /// and that shows more than its changed lines
    /// (``FileChangeArtifactDiff/canShowWholeFile(_:contextLines:lineLimit:)``).
    /// Kept for the file shown, so the diff is not computed for every key or
    /// frame.
    private func wholeFileIsAvailable(for artifact: FileChangeArtifact) -> Bool {
        if let wholeFileAvailability, wholeFileAvailability.artifact == artifact {
            return wholeFileAvailability.isAvailable
        }
        let isAvailable = FileChangeArtifactDiff.canShowWholeFile(artifact)
        wholeFileAvailability = WholeFileAvailability(artifact: artifact, isAvailable: isAvailable)
        return isAvailable
    }

    /// Whether the diff of `artifact` is drawn as the whole file: the operator
    /// asked for it (``showsWholeFile``) and the file can show it.
    func isShowingWholeFile(of artifact: FileChangeArtifact) -> Bool {
        showsWholeFile && wholeFileIsAvailable(for: artifact)
    }

    /// What the keys of the panel do now, as the terminal's reader routes them:
    /// the list (also while the panel loads), a file's diff that can show its
    /// whole file, with the view `F` switches to, or the plain diff of a file
    /// that cannot (``TerminalInteractiveLineReader/SubAgentDetailMode``).
    var readerMode: TerminalInteractiveLineReader.SubAgentDetailMode {
        if isLoading { return .list }
        switch panel.mode {
        case .choosing:
            return .list
        case .showing:
            guard let entry, wholeFileIsAvailable(for: entry.artifact) else { return .detail }
            return .artifactDetail(showsWholeFile: showsWholeFile)
        }
    }

    /// Switches the file shown between its changed lines and its whole file,
    /// and draws the other view from its first rows, which never follows the
    /// scroll position of the one left. Does nothing when no file is shown or
    /// the file cannot show its whole file.
    private func toggleWholeFile() async {
        guard case .showing = panel.mode, let entry, wholeFileIsAvailable(for: entry.artifact) else { return }
        showsWholeFile.toggle()
        panel.apply(.top, frameRows: environment.viewport().rows)
        panel.isFollowing = false
        render()
        await notifyModeDidChange(isChoosing: false)
    }

    /// Tells the terminal that the keys of the panel changed
    /// (``Environment/modeDidChange``), and remembers which ones it was told.
    private func notifyModeDidChange(isChoosing: Bool) async {
        reportedReaderMode = readerMode
        await environment.modeDidChange(isChoosing)
    }

    /// Tells the terminal when a read changed the keys of the file's diff: the
    /// file gained or lost the whole-file view.
    private func reportReaderModeIfChanged() async {
        guard !isStopped, !isLoading, case .showing = panel.mode,
              readerMode != reportedReaderMode else { return }
        await notifyModeDidChange(isChoosing: false)
    }

    /// Records the reading of the entry `entryID` and flags it read in the
    /// entries, so that the list drawn when the diff is left shows it so. An
    /// id no entry has records nothing.
    private func markRead(_ entryID: String) {
        guard let index = entries.firstIndex(where: { $0.id == entryID }), !entries[index].readed else { return }
        entries[index].readed = true
        environment.markEntryRead(entryID)
    }

    /// Runs the read asked, if any. `false` ends the reads: none was asked
    /// (the reads are idle again), or the controller stopped.
    private func readIfRequested() async -> Bool {
        guard !isStopped else { return false }
        guard reloadRequested else {
            reloadTask = nil
            return false
        }
        reloadRequested = false
        await read()
        return !isStopped
    }

    /// Reads the snapshot and applies it, unless a later read was applied.
    private func read() async {
        startedReadCount &+= 1
        let read = startedReadCount
        snapshotReadCount += 1
        let snapshot = await environment.snapshot()
        guard !isStopped, !Task.isCancelled, read > appliedRead else { return }
        appliedRead = read
        apply(snapshot)
        await reportReaderModeIfChanged()
    }

    /// Replaces the entries with those of `snapshot` and draws them: the list
    /// keeps its focus on the same entry (on the same position when that
    /// entry is gone), a file's diff takes the file's new entry, if any.
    private func apply(_ snapshot: ChatFileArtifactSnapshot) {
        entries = Self.entries(snapshot, readEntryIDs: environment.readEntryIDs())
        switch panel.mode {
        case let .choosing(choices, focusedIndex):
            let focusedID = choices.indices.contains(focusedIndex) ? choices[focusedIndex].id : nil
            let refreshed = Self.choiceEntries(entries, standardErrorIsTerminal: environment.standardErrorIsTerminal)
            let index = focusedID.flatMap { id in refreshed.firstIndex { $0.id == id } }
                ?? min(max(0, focusedIndex), max(0, refreshed.count - 1))
            panel.mode = .choosing(entries: refreshed, focusedIndex: index)
            panel.title = listTitle
        case .showing:
            if let entryID, let refreshed = entries.first(where: { $0.id == entryID }) {
                let wasShowingWholeFile = entry.map { isShowingWholeFile(of: $0.artifact) } ?? false
                entry = refreshed
                // A read can change the view by itself (the file gained or lost
                // the whole-file view while the choice was made): the other view
                // opens from its first rows, as a switch of the operator does,
                // rather than at the offset of the view left.
                if isShowingWholeFile(of: refreshed.artifact) != wasShowingWholeFile {
                    panel.apply(.top, frameRows: environment.viewport().rows)
                    panel.isFollowing = false
                }
            }
        }
        render()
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

    /// Draws the panel again for the current viewport, without reading the
    /// snapshot: what changed is outside the panel's own data, the
    /// shared-chat badge of the bottom border. Does nothing after ``stop()``.
    func redraw() {
        render()
    }

    /// Draws the panel for the current viewport and presents it, with
    /// ``border`` in its bottom border.
    private func render() {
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
        panel.replace(headerRows: headerRows, bodyRows: bodyRows, frameRows: viewport.rows)
        environment.present(panel.frameLines(rows: viewport.rows, columns: viewport.columns, border: border))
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

    // MARK: - Entries and rows

    /// ``loadingRow``, muted on a terminal, as the `/tools logs` panel draws it.
    nonisolated static func loadingBodyRow(standardErrorIsTerminal: Bool) -> String {
        TerminalToolLogPanelController.loadingBodyRow(standardErrorIsTerminal: standardErrorIsTerminal)
    }

    /// One entry per file of each turn of `snapshot`, from the oldest to the
    /// newest: the finished turns, the oldest first, then the turn in progress;
    /// within a turn, the files in the order of the snapshot. An entry's id joins the turn
    /// number and the file's absolute path, with `#2`, `#3`… on a path a turn
    /// lists more than once. An entry is read (``Entry/readed``) when its id is
    /// in `readEntryIDs`, none by default: every entry is unread.
    nonisolated static func entries(
        _ snapshot: ChatFileArtifactSnapshot,
        readEntryIDs: Set<String> = []
    ) -> [Entry] {
        let turns = snapshot.turns.enumerated().sorted { lhs, rhs in
            let lhsInProgress = lhs.element.number == snapshot.activeTurnNumber
            let rhsInProgress = rhs.element.number == snapshot.activeTurnNumber
            if lhsInProgress != rhsInProgress { return rhsInProgress }
            if lhs.element.number != rhs.element.number { return lhs.element.number < rhs.element.number }
            return lhs.offset < rhs.offset
        }.map(\.element)
        var occurrences: [String: Int] = [:]
        var entries: [Entry] = []
        for turn in turns {
            for artifact in turn.artifacts {
                let base = "\(turn.number):\(artifact.absolutePath)"
                let occurrence = occurrences[base, default: 0] + 1
                occurrences[base] = occurrence
                let id = occurrence == 1 ? base : "\(base)#\(occurrence)"
                entries.append(Entry(
                    id: id,
                    turnNumber: turn.number,
                    isInProgress: turn.number == snapshot.activeTurnNumber,
                    artifact: artifact,
                    readed: readEntryIDs.contains(id)
                ))
            }
        }
        return entries
    }

    /// The list's entries: one row per file, without detail rows. The rows
    /// are the lines of a table whose columns are completed to the widest cell
    /// of the list, so that each column starts at the same place in every row:
    ///
    /// - the read marker, first: ``unreadMarker`` (accent-colored on a terminal)
    ///   on a file whose diff was not opened (``Entry/readed``), a space on one
    ///   that was; both one column wide and followed by a space, so that the
    ///   others do not move, and none of them the focus cursor the panel draws
    ///   before it, which this table does not know;
    /// - the turn (``turnText(_:standardErrorIsTerminal:)``), because the list
    ///   is ordered by it;
    /// - the file's status (`added`, `modified`, `deleted`, `unknown`);
    /// - the `+`/`-` counts, their numbers aligned on the right; blank for a
    ///   file whose evidence has none, and no column when no file has them;
    /// - the file's path, last, followed by ` (binary)` for a binary file: a
    ///   row wider than the panel loses the end of its path, never a column.
    ///
    /// What an artifact explains of itself is not listed: it heads the file's
    /// detail (``headerRows(_:width:standardErrorIsTerminal:)``).
    nonisolated static func choiceEntries(
        _ entries: [Entry],
        standardErrorIsTerminal: Bool
    ) -> [TerminalSubAgentDetailPanel.ChoiceEntry] {
        let turns = entries.map { turnText($0, standardErrorIsTerminal: standardErrorIsTerminal) }
        let turnWidth = turns.map(TerminalANSIText.visibleWidth).max() ?? 0
        let statusWidth = entries.map { $0.artifact.status.rawValue.count }.max() ?? 0
        let counted = entries.map(\.artifact).filter(\.hasLineCounts)
        let additionsWidth = counted.map { additionsText($0).count }.max() ?? 0
        let deletionsWidth = counted.map { deletionsText($0).count }.max() ?? 0

        func leading(_ text: String, width: Int) -> String {
            String(repeating: " ", count: max(0, width - text.count))
        }
        func countsCell(_ artifact: FileChangeArtifact) -> String {
            guard artifact.hasLineCounts else {
                return String(repeating: " ", count: additionsWidth + 1 + deletionsWidth)
            }
            return leading(additionsText(artifact), width: additionsWidth)
                + styledAdditions(artifact, standardErrorIsTerminal: standardErrorIsTerminal)
                + " "
                + leading(deletionsText(artifact), width: deletionsWidth)
                + styledDeletions(artifact, standardErrorIsTerminal: standardErrorIsTerminal)
        }
        return zip(entries, turns).map { entry, turn in
            var cells = [
                TerminalCheckboxMenu.padded(turn, width: turnWidth),
                TerminalCheckboxMenu.padded(entry.artifact.status.rawValue, width: statusWidth),
            ]
            if additionsWidth > 0 {
                cells.append(countsCell(entry.artifact))
            }
            cells.append(pathText(entry.artifact))
            let marker = readMarker(entry, standardErrorIsTerminal: standardErrorIsTerminal)
            return TerminalSubAgentDetailPanel.ChoiceEntry(
                id: entry.id,
                title: marker + " " + cells.joined(separator: "  ")
            )
        }
    }

    /// The first column of a list row: ``unreadMarker`` for an unread entry,
    /// styled on a terminal, a space for a read one.
    private nonisolated static func readMarker(_ entry: Entry, standardErrorIsTerminal: Bool) -> String {
        guard !entry.readed else { return " " }
        guard standardErrorIsTerminal else { return unreadMarker }
        return "\(TerminalStyle.Status.active)\(unreadMarker)\(TerminalStyle.reset)"
    }

    /// The header of a file's diff: the file's title, its turn (followed by
    /// `whole file` while the diff shows the whole file), then its
    /// explanation, if any, wrapped at `width`.
    nonisolated static func headerRows(
        _ entry: Entry,
        width: Int,
        showsWholeFile: Bool = false,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        var turn = turnText(entry, standardErrorIsTerminal: standardErrorIsTerminal)
        if showsWholeFile {
            turn += muted(" · whole file", standardErrorIsTerminal: standardErrorIsTerminal)
        }
        var rows = [
            titleText(entry.artifact, standardErrorIsTerminal: standardErrorIsTerminal),
            turn,
        ]
        if let explanation = explanationText(entry.artifact) {
            rows += TerminalChat.wrapInline(explanation, width: max(1, width)).map {
                muted($0, standardErrorIsTerminal: standardErrorIsTerminal)
            }
        }
        return rows
    }

    /// The body of a file's diff: the changed lines with their context, or
    /// with `showsWholeFile` the whole file with its changes highlighted,
    /// numbered and rendered as the chat renders a file artifact
    /// (``TerminalChat/fileArtifactDiffMarkdown(_:presentation:)``, drawn with
    /// ``TerminalChat/detailPanelMarkdownRows(_:width:standardErrorIsTerminal:)``);
    /// ``binaryRow`` for a binary file, ``noDiffRow`` without a diff. A file
    /// whose evidence is a captured patch has no whole file to show, and
    /// `showsWholeFile` leaves its patch as it is.
    nonisolated static func bodyRows(
        _ artifact: FileChangeArtifact,
        width: Int,
        showsWholeFile: Bool = false,
        standardErrorIsTerminal: Bool
    ) -> [String] {
        guard !artifact.isBinary else { return [binaryRow] }
        let presentation: TerminalChat.FileArtifactDiffPresentation = showsWholeFile ? .fullFile : .changedLines()
        guard let markdown = TerminalChat.fileArtifactDiffMarkdown(artifact, presentation: presentation) else {
            return [noDiffRow]
        }
        return TerminalChat.detailPanelMarkdownRows(
            markdown,
            width: width,
            standardErrorIsTerminal: standardErrorIsTerminal
        )
    }

    /// The status of the file, its displayed path, and the counts as the
    /// header of a chat artifact shows them (`+n` green, `-n` red, left out
    /// when the evidence has no counts), then ` (binary)` for a binary file.
    nonisolated static func titleText(
        _ artifact: FileChangeArtifact,
        standardErrorIsTerminal: Bool
    ) -> String {
        var text = "\(artifact.status.rawValue) \(displayedPath(artifact))"
        if artifact.hasLineCounts {
            text += "  \(styledAdditions(artifact, standardErrorIsTerminal: standardErrorIsTerminal))"
                + " \(styledDeletions(artifact, standardErrorIsTerminal: standardErrorIsTerminal))"
        }
        if artifact.isBinary {
            text += " (binary)"
        }
        return text
    }

    /// The artifact's displayed path on one line; `(unknown path)` when it has
    /// none.
    private nonisolated static func displayedPath(_ artifact: FileChangeArtifact) -> String {
        let path = InlineTextTruncation.inlineText(FileChangePresentationText.displayPath(of: artifact))
        return path.nilIfBlank ?? FileChangePresentationText.unknownPath
    }

    /// The displayed path, followed by ` (binary)` for a binary file.
    private nonisolated static func pathText(_ artifact: FileChangeArtifact) -> String {
        displayedPath(artifact) + (artifact.isBinary ? " (binary)" : "")
    }

    private nonisolated static func additionsText(_ artifact: FileChangeArtifact) -> String {
        "+\(artifact.additions)"
    }

    private nonisolated static func deletionsText(_ artifact: FileChangeArtifact) -> String {
        "-\(artifact.deletions)"
    }

    /// ``additionsText(_:)``, green on a terminal as in a chat artifact's header.
    private nonisolated static func styledAdditions(
        _ artifact: FileChangeArtifact,
        standardErrorIsTerminal: Bool
    ) -> String {
        guard standardErrorIsTerminal else { return additionsText(artifact) }
        return "\(TerminalMarkdownPalette.detected.diffAddition)\(additionsText(artifact))\(TerminalStyle.reset)"
    }

    /// ``deletionsText(_:)``, red on a terminal as in a chat artifact's header.
    private nonisolated static func styledDeletions(
        _ artifact: FileChangeArtifact,
        standardErrorIsTerminal: Bool
    ) -> String {
        guard standardErrorIsTerminal else { return deletionsText(artifact) }
        return "\(TerminalMarkdownPalette.detected.diffRemoval)\(deletionsText(artifact))\(TerminalStyle.reset)"
    }

    /// `turn N`, muted, followed by `· in progress` for the turn in progress.
    nonisolated static func turnText(_ entry: Entry, standardErrorIsTerminal: Bool) -> String {
        let turn = "turn \(entry.turnNumber)"
        guard entry.isInProgress else {
            return muted(turn, standardErrorIsTerminal: standardErrorIsTerminal)
        }
        guard standardErrorIsTerminal else { return "\(turn) · in progress" }
        return muted("\(turn) ·", standardErrorIsTerminal: true)
            + " \(TerminalStyle.Status.active)in progress\(TerminalStyle.reset)"
    }

    /// The artifact's explanation on one line; `nil` when it has none.
    private nonisolated static func explanationText(_ artifact: FileChangeArtifact) -> String? {
        artifact.explanation.map(InlineTextTruncation.inlineText)?.nilIfBlank
    }

    private nonisolated static func muted(_ text: String, standardErrorIsTerminal: Bool) -> String {
        standardErrorIsTerminal ? "\(TerminalStyle.Text.muted)\(text)\(TerminalStyle.reset)" : text
    }

    private struct DiffRows {
        let artifact: FileChangeArtifact
        let width: Int
        let showsWholeFile: Bool
        let rows: [String]
    }

    private struct WholeFileAvailability {
        let artifact: FileChangeArtifact
        let isAvailable: Bool
    }
}
