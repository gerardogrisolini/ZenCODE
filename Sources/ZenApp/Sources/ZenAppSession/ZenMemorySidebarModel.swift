//
//  ZenMemorySidebarModel.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The memory sidebar of a window, without SwiftUI: the entries of the
//  project memory of the session's agent, read a page at a time and again
//  when the memory changes, and the writes the session's grant allows.
//

import Foundation
import Observation
import ZenCODECore

/// The project memory of a window's session as its memory sidebar shows it:
/// the entries of the selected agent in the workspace graph of the working
/// directory, newest first, archived ones included (`ChatMemoryBrowser`), as
/// the terminal's `/memory` panel lists them.
///
/// Reads. ``reload()`` empties the list and reads the first page
/// (``pageSize`` entries); ``loadNextPageIfNeeded()`` reads the page after the
/// entries loaded, one page at a time, and drops the entries already listed.
/// While the sidebar shows, ``run()`` reloads, then follows the memory: every
/// change (`MemoryService.entriesDidChangeNotification`, posted by the
/// `memory.*` tools, which run in the app's process, and by the sidebar's own
/// writes) reads the loaded entries again from the start, at most once per
/// ``refreshDelay``, keeping their ids so the list does not jump. A hidden
/// sidebar reads and follows nothing. Every answer carries the generation it
/// was asked in: a reload or a later read of the list makes it stale, and a
/// stale answer is dropped. A page asked while the list is read again waits
/// for it, and a page in flight when that read starts is asked again after it.
///
/// Search. ``setQuery(_:)`` takes the text of the sidebar's search field
/// (``query``). ``searchDelay`` after the last keystroke the words it holds
/// become the ``search`` every read of the list applies
/// (`ChatMemoryBrowser.page(offset:limit:matching:)`): the first page, the next
/// pages, and the reads that follow the memory then list only the entries
/// that match, still a page at a time. A search that changes the words reads
/// the list again without emptying it first, so the entries stay on screen
/// until the answer replaces them (``isSearching`` tells that this read is a
/// search, so the view does not flash a spinner on an empty result;
/// ``listedSearch`` tells which words the entries on screen were read with),
/// and it does not discard a write in flight (it is not a change of scope).
/// Only the wait for ``searchDelay`` is cancelled by a keystroke: once the
/// read of a search has started, a later keystroke does not cancel it, and a
/// later search makes it stale (``generation``) instead. The query belongs to
/// the window: it stays when the sidebar hides and shows again, and a hidden
/// sidebar only keeps the ``search`` for its next ``run()`` to read with.
///
/// Count. Every read of the list from its start (a first page, a search, a
/// read again after a change of the memory) also reads ``count``: how many
/// entries the memory holds and how many of them match ``listedSearch``
/// (`ChatMemoryBrowser.count(matching:)`), the counter the terminal's panel
/// shows as `Matches: N of M`. A next page does not change it; a delete takes
/// the entry off it until the memory is read again.
///
/// Writes. Archive, restore, and delete run one at a time (``write``), on the
/// entry's ID. Right before each, the model asks the session for a new
/// browser: a browser for another workspace or author than the list was read
/// with refuses the write and reads the list again; an action the session's
/// grant no longer allows (``actions``) is refused. Archive and restore
/// replace the entry with the one the memory answers. Delete reads the entry
/// again first: one that is gone leaves the list, which is read again; one
/// that changed since it was shown (its last change, to the millisecond, its
/// state, or its content) replaces the row and is not deleted; otherwise it is
/// deleted and leaves the list. The outcome of the last write is ``status``.
///
/// The browser always comes from the controller of the slot's current
/// incarnation, so a new or loaded session, another agent, or another grant
/// reaches the sidebar at the next read.
@MainActor
@Observable
public final class ZenMemorySidebarModel {
    /// The entries a page reads.
    public nonisolated static let pageSize = 30
    /// How long a change of the memory waits before the list is read again:
    /// a burst of changes reads it once.
    public nonisolated static let refreshDelay: Duration = .milliseconds(300)

    /// How long the search field waits after the last keystroke before the
    /// list is read with the new words.
    public nonisolated static let searchDelay: Duration = .milliseconds(250)

    /// A write the operator asked for, running.
    public struct Write: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case archive
            case restore
            case delete

            /// The action of the session's grant the write needs.
            var requiredAction: ChatMemoryEntryActions {
                switch self {
                case .archive: .archive
                case .restore: .restore
                case .delete: .delete
                }
            }
        }

        /// The entry the write changes.
        public let entryID: UUID
        public let kind: Kind
    }

    /// What the last write ended with.
    public struct Status: Sendable, Equatable {
        /// The entry the status is about; `nil` for the list as a whole (a
        /// write that read the list again).
        public let entryID: UUID?
        public let isFailure: Bool
        public let text: String
    }

    // MARK: Observable state

    /// The entries loaded, newest first, each once.
    public private(set) var entries: [MemoryEntry] = []
    /// More entries follow the loaded ones.
    public private(set) var hasMore = false
    /// The first page is being read (``reload()``), by a search or not
    /// (``isSearching``). It also keeps ``loadNextPageIfNeeded()`` from asking
    /// a page while the list is read.
    public private(set) var isLoading = false
    /// The first page being read is that of a search that changed the words
    /// (``setQuery(_:)``), which keeps the entries on screen until the answer:
    /// a view shows no spinner for it. It is `true` only while that read is the
    /// latest one: a read that replaces it, searching or not, sets it again.
    public private(set) var isSearching = false
    /// A first page was read once, or failed: the list can say it is empty.
    public private(set) var hasLoaded = false
    /// A next page is being read (``loadNextPageIfNeeded()``).
    public private(set) var isLoadingPage = false
    /// Why the first page could not be read; `nil` when it was.
    public private(set) var loadError: String?
    /// Why the last next page could not be read; ``retryNextPage()`` asks
    /// it again.
    public private(set) var pageError: String?
    /// Counts the pages added to the list, for a view that must notice one.
    public private(set) var pageSerial = 0
    /// The agent whose entries these are (`ChatMemoryBrowser.authorDisplayName`);
    /// `nil` before the first read.
    public private(set) var authorDisplayName: String?
    /// The actions the session's grant allowed at the last read.
    public private(set) var actions: ChatMemoryEntryActions = []
    /// The write running, at most one.
    public private(set) var write: Write?
    /// What the last write ended with; cleared by the next write and by a
    /// reload.
    public private(set) var status: Status?
    /// The text of the search field, as typed (``setQuery(_:)``).
    public private(set) var query = ""
    /// The words the list is read with; empty lists every entry. It follows
    /// ``query`` ``searchDelay`` after the last change, so it can lag behind
    /// it while the operator types.
    public private(set) var search = ChatMemorySearchQuery("")
    /// The words the ``entries`` were read with: the ``search`` of the read
    /// that last replaced them (a first page, also one that failed or had no
    /// browser, or a read again after a change of the memory). It lags behind
    /// ``search`` while a search is read, so an empty list says whether it is
    /// empty or has no match for the words it was read with.
    public private(set) var listedSearch = ChatMemorySearchQuery("")
    /// How many entries the memory holds and how many of them match
    /// ``listedSearch``, read with the ``entries``; `nil` before the first
    /// read, while a new scope is read, and after a read that failed.
    public private(set) var count: ChatMemoryCount?

    // MARK: Composition

    /// A new browser from the controller of the slot's current incarnation;
    /// `nil` without one.
    @ObservationIgnored private let readBrowser: @Sendable () async -> ChatMemoryBrowser?
    /// The browser the list was read with: its workspace and author are the
    /// list's.
    @ObservationIgnored private var browser: ChatMemoryBrowser?
    /// Bumped by every read of the list from its start (``reload()``,
    /// ``refresh()``, so also by every search that reads); a page or a list
    /// read in an older one is dropped, even if it still runs.
    @ObservationIgnored private var generation = 0
    /// Bumped by every reload: a write that ends in a later one changes no row.
    @ObservationIgnored private var scopeGeneration = 0
    /// The list is being read again from its start (``refresh()``).
    @ObservationIgnored private var isRefreshing = false
    /// A page was asked for while the list was read again.
    @ObservationIgnored private var resumesPageAfterRefresh = false
    /// The running ``run()``, by its number; `nil` while the sidebar is
    /// hidden.
    @ObservationIgnored private var followingRun: Int?
    @ObservationIgnored private var runCount = 0
    /// The pending read of the list after a change of the memory.
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// The wait for the change of ``search`` after a change of ``query``: set
    /// by ``setQuery(_:)``, cancelled by the next one, and cleared by the task
    /// itself as the wait ends, before the read starts, so that no keystroke
    /// can reach (and cancel) a read already running.
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    init(browser: @escaping @Sendable () async -> ChatMemoryBrowser?) {
        self.readBrowser = browser
    }

    // MARK: - Showing

    /// Runs while the memory sidebar shows, until its task is cancelled:
    /// reloads the list, then reads it again after every change of the
    /// project memory (``refreshDelay`` after the last of a burst). A new run
    /// replaces the previous one.
    public func run() async {
        runCount += 1
        let run = runCount
        followingRun = run
        // Observed before the first read, so a change while it runs is read
        // again once it ends.
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = NotificationCenter.default.addObserver(
            forName: MemoryService.entriesDidChangeNotification,
            object: nil,
            queue: nil
        ) { @Sendable _ in
            continuation.yield()
        }
        await withTaskCancellationHandler {
            await reload()
            for await _ in changes {
                guard followingRun == run else { break }
                scheduleRefresh()
            }
        } onCancel: {
            continuation.finish()
        }
        NotificationCenter.default.removeObserver(observer)
        if followingRun == run {
            followingRun = nil
            refreshTask?.cancel()
            refreshTask = nil
        }
    }

    /// Reads the list again ``refreshDelay`` from now, replacing a read
    /// already scheduled.
    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: Self.refreshDelay)
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    // MARK: - Searching

    /// Takes the text of the search field. The words it holds become the
    /// ``search`` ``searchDelay`` after the last change, and the list is read
    /// again with them when the sidebar shows; a text with the same words as
    /// the ``search`` (another case, other white space) reads nothing. A hidden
    /// sidebar still takes the ``search``, which its next ``run()`` reads
    /// with.
    ///
    /// A keystroke cancels only the wait for ``searchDelay`` (``searchTask``),
    /// never a read: the task forgets itself before it starts the read, so a
    /// later keystroke finds nothing to cancel. A read that a later search
    /// outdates is dropped by its ``generation``, not cancelled.
    public func setQuery(_ text: String) {
        guard text != query else { return }
        query = text
        searchTask?.cancel()
        searchTask = nil
        let wanted = ChatMemorySearchQuery(text)
        guard wanted != search else { return }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: Self.searchDelay)
            guard !Task.isCancelled, let self else { return }
            // The wait is over: from here a keystroke must not cancel the
            // read (a cancelled read would throw and empty the list). Nothing
            // suspends between the check above and this, on the main actor.
            searchTask = nil
            await applySearch(wanted)
        }
    }

    /// Makes `wanted` the ``search`` and, while the sidebar shows, reads the
    /// list again with it. Runs after the wait of ``setQuery(_:)``, outside
    /// ``searchTask``, so nothing cancels it.
    private func applySearch(_ wanted: ChatMemorySearchQuery) async {
        guard wanted != search else { return }
        search = wanted
        guard followingRun != nil else { return }
        await reload(status: nil, isSearch: true)
    }

    // MARK: - Reading

    /// Empties the list and reads its first page, with a new browser.
    public func reload() async {
        await reload(status: nil)
    }

    /// Reads the first page with a new browser, with the ``search``. A search
    /// (`isSearch`) keeps the entries and ``hasMore`` until the answer and does
    /// not change the scope, so a write in flight still ends in the list; the
    /// answer replaces the entries, and a failed one empties them. ``isSearching``
    /// follows `isSearch` for as long as this read is the latest one, and
    /// ``listedSearch`` becomes the ``search`` of the read when it replaces the
    /// entries, with the ``count`` read with them.
    private func reload(status newStatus: Status?, isSearch: Bool = false) async {
        generation += 1
        if !isSearch {
            scopeGeneration += 1
        }
        let token = generation
        isRefreshing = false
        resumesPageAfterRefresh = false
        if !isSearch {
            entries = []
            hasMore = false
            count = nil
        }
        isLoadingPage = false
        pageError = nil
        loadError = nil
        status = newStatus
        isSearching = isSearch
        isLoading = true
        let search = search
        let browser = await readBrowser()
        guard token == generation else { return }
        self.browser = browser
        if let browser {
            authorDisplayName = browser.authorDisplayName
            actions = browser.actions
            do {
                let page = try await browser.page(offset: 0, limit: Self.pageSize, matching: search)
                let count = try await browser.count(matching: search)
                guard token == generation else { return }
                entries = Self.unique(page.entries)
                listedSearch = search
                self.count = count
                hasMore = page.hasMore
                if isSearch {
                    pageSerial &+= 1
                }
            } catch {
                guard token == generation else { return }
                entries = []
                listedSearch = search
                count = nil
                hasMore = false
                loadError = error.localizedDescription
            }
        } else {
            entries = []
            listedSearch = search
            count = nil
            hasMore = false
            actions = []
            loadError = Self.noSessionMessage
        }
        isSearching = false
        isLoading = false
        hasLoaded = true
    }

    /// Reads the page after the loaded entries (those of the ``search``), when
    /// more follow and no read runs: the footer of the list calls it as it
    /// appears. A page asked while the list is read again waits for that read.
    public func loadNextPageIfNeeded() {
        guard hasMore, !isLoading, !isLoadingPage, pageError == nil, let browser else { return }
        guard !isRefreshing else {
            resumesPageAfterRefresh = true
            return
        }
        isLoadingPage = true
        let token = generation
        let offset = entries.count
        let search = search
        Task { [weak self] in
            do {
                let page = try await browser.page(offset: offset, limit: Self.pageSize, matching: search)
                self?.pageDidLoad(page, token: token)
            } catch {
                self?.pageDidFail(error.localizedDescription, token: token)
            }
        }
    }

    /// Asks again for the page that failed.
    public func retryNextPage() {
        pageError = nil
        loadNextPageIfNeeded()
    }

    private func pageDidLoad(_ page: ChatMemoryPage, token: Int) {
        guard token == generation else { return }
        isLoadingPage = false
        var known = Set(entries.map(\.id))
        entries.append(contentsOf: page.entries.filter { known.insert($0.id).inserted })
        hasMore = page.hasMore
        pageSerial &+= 1
    }

    private func pageDidFail(_ message: String, token: Int) {
        guard token == generation else { return }
        isLoadingPage = false
        pageError = message
    }

    /// Reads the loaded entries again from the start (at least a page), with
    /// a new browser and the ``search``, after a change of the memory, while
    /// the sidebar shows. The entries are then those of that ``search``
    /// (``listedSearch``), and ``count`` is read again with them.
    /// A browser for another workspace or author reloads the list instead. A
    /// read that fails leaves the list as it is.
    private func refresh() async {
        guard let run = followingRun, let listed = browser else { return }
        guard !isLoading else {
            // The reload in flight may have read before the change.
            scheduleRefresh()
            return
        }
        generation += 1
        let token = generation
        let search = search
        isRefreshing = true
        if isLoadingPage {
            isLoadingPage = false
            resumesPageAfterRefresh = true
        }
        let current = await readBrowser()
        guard token == generation, followingRun == run else { return }
        guard let current, Self.isSameScope(current, listed) else {
            await reload()
            return
        }
        browser = current
        if actions != current.actions {
            actions = current.actions
        }
        do {
            let page = try await current.page(
                offset: 0,
                limit: max(entries.count, Self.pageSize),
                matching: search
            )
            let count = try await current.count(matching: search)
            guard token == generation else { return }
            let refreshed = Self.unique(page.entries)
            if entries != refreshed {
                entries = refreshed
            }
            if listedSearch != search {
                listedSearch = search
            }
            if self.count != count {
                self.count = count
            }
            if hasMore != page.hasMore {
                hasMore = page.hasMore
            }
        } catch {
            guard token == generation else { return }
        }
        isRefreshing = false
        if resumesPageAfterRefresh {
            resumesPageAfterRefresh = false
            loadNextPageIfNeeded()
        }
    }

    // MARK: - Writing

    /// Archives the active entry `id`.
    public func archive(_ id: UUID) {
        startWrite(.archive, id: id)
    }

    /// Restores the archived entry `id`.
    public func restore(_ id: UUID) {
        startWrite(.restore, id: id)
    }

    /// Deletes the entry `id` as the list shows it now, with no way back; the
    /// operator confirmed it.
    public func delete(_ id: UUID) {
        startWrite(.delete, id: id)
    }

    private func startWrite(_ kind: Write.Kind, id: UUID) {
        guard write == nil, let listed = browser,
              let shown = entries.first(where: { $0.id == id }) else { return }
        write = Write(entryID: id, kind: kind)
        status = nil
        let scope = scopeGeneration
        Task { [weak self] in
            await self?.perform(kind, on: shown, listed: listed, scope: scope)
            self?.write = nil
        }
    }

    private func perform(
        _ kind: Write.Kind,
        on shown: MemoryEntry,
        listed: ChatMemoryBrowser,
        scope: Int
    ) async {
        let current = await readBrowser()
        guard scope == scopeGeneration else { return }
        guard let current, Self.isSameScope(current, listed) else {
            await reload(status: Status(entryID: nil, isFailure: true, text: Self.scopeChangedMessage))
            return
        }
        browser = current
        actions = current.actions
        guard current.actions.contains(kind.requiredAction) else {
            status = Status(entryID: shown.id, isFailure: true, text: Self.notAllowedMessage)
            return
        }
        do {
            switch kind {
            case .archive, .restore:
                let entry = try await current.setArchived(kind == .archive, id: shown.id)
                guard scope == scopeGeneration else { return }
                replace(entry)
                status = Status(
                    entryID: shown.id,
                    isFailure: false,
                    text: kind == .archive ? "Archived." : "Restored."
                )
            case .delete:
                let outcome = try await current.delete(ifUnchanged: shown) {
                    await self.scopeGeneration == scope
                }
                guard scope == scopeGeneration else { return }
                switch outcome {
                case .deleted:
                    entries.removeAll { $0.id == shown.id }
                    // The entry was listed, so it matched ``listedSearch``.
                    count = count.map {
                        ChatMemoryCount(total: max(0, $0.total - 1), matching: max(0, $0.matching - 1))
                    }
                case let .changed(now):
                    replace(now)
                    status = Status(entryID: shown.id, isFailure: true, text: Self.changedMessage)
                case .gone:
                    await entryIsGone(shown.id)
                case .interrupted:
                    break
                }
            }
        } catch MemoryServiceError.entryNotFound(_) {
            guard scope == scopeGeneration else { return }
            await entryIsGone(shown.id)
        } catch {
            guard scope == scopeGeneration else { return }
            status = Status(entryID: shown.id, isFailure: true, text: error.localizedDescription)
        }
    }

    /// The entry `id` is not in the memory any more: it leaves the list,
    /// which is read again.
    private func entryIsGone(_ id: UUID) async {
        entries.removeAll { $0.id == id }
        await reload(status: Status(entryID: nil, isFailure: true, text: Self.goneMessage))
    }

    /// Puts `entry` in place of the row with its id, if the list has one.
    private func replace(_ entry: MemoryEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index] = entry
    }

    // MARK: - Rules

    /// Whether `current` addresses the workspace and the author `listed`
    /// does: a write goes through it only then.
    nonisolated static func isSameScope(_ current: ChatMemoryBrowser, _ listed: ChatMemoryBrowser) -> Bool {
        current.workspace == listed.workspace && current.author == listed.author
    }

    /// `entries` with each id once, in their order.
    nonisolated static func unique(_ entries: [MemoryEntry]) -> [MemoryEntry] {
        var seen = Set<UUID>()
        return entries.filter { seen.insert($0.id).inserted }
    }

    // MARK: - Messages

    nonisolated static let noSessionMessage = "No session runs in this window."
    nonisolated static let scopeChangedMessage =
        "The agent or the folder of the session changed: nothing was changed, and the memory was read again."
    nonisolated static let notAllowedMessage = "The agent's memory tools no longer allow this."
    nonisolated static let changedMessage = "The entry changed since it was shown: it was not deleted."
    nonisolated static let goneMessage = "The entry no longer exists: the memory was read again."
}
