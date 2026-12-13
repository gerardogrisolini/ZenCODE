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
    /// The first page is being read (``reload()``).
    public private(set) var isLoading = false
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

    // MARK: Composition

    /// A new browser from the controller of the slot's current incarnation;
    /// `nil` without one.
    @ObservationIgnored private let readBrowser: @Sendable () async -> ChatMemoryBrowser?
    /// The browser the list was read with: its workspace and author are the
    /// list's.
    @ObservationIgnored private var browser: ChatMemoryBrowser?
    /// Bumped by every read of the list from its start; a page or a list read
    /// in an older one is dropped.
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

    // MARK: - Reading

    /// Empties the list and reads its first page, with a new browser.
    public func reload() async {
        await reload(status: nil)
    }

    private func reload(status newStatus: Status?) async {
        generation += 1
        scopeGeneration += 1
        let token = generation
        isRefreshing = false
        resumesPageAfterRefresh = false
        entries = []
        hasMore = false
        isLoadingPage = false
        pageError = nil
        loadError = nil
        status = newStatus
        isLoading = true
        let browser = await readBrowser()
        guard token == generation else { return }
        self.browser = browser
        if let browser {
            authorDisplayName = browser.authorDisplayName
            actions = browser.actions
            do {
                let page = try await browser.page(offset: 0, limit: Self.pageSize)
                guard token == generation else { return }
                entries = Self.unique(page.entries)
                hasMore = page.hasMore
            } catch {
                guard token == generation else { return }
                loadError = error.localizedDescription
            }
        } else {
            actions = []
            loadError = Self.noSessionMessage
        }
        isLoading = false
        hasLoaded = true
    }

    /// Reads the page after the loaded entries, when more follow and no read
    /// runs: the footer of the list calls it as it appears. A page asked while
    /// the list is read again waits for that read.
    public func loadNextPageIfNeeded() {
        guard hasMore, !isLoading, !isLoadingPage, pageError == nil, let browser else { return }
        guard !isRefreshing else {
            resumesPageAfterRefresh = true
            return
        }
        isLoadingPage = true
        let token = generation
        let offset = entries.count
        Task { [weak self] in
            do {
                let page = try await browser.page(offset: offset, limit: Self.pageSize)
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
    /// a new browser, after a change of the memory, while the sidebar shows.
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
            let page = try await current.page(offset: 0, limit: max(entries.count, Self.pageSize))
            guard token == generation else { return }
            let refreshed = Self.unique(page.entries)
            if entries != refreshed {
                entries = refreshed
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
                guard let now = try await current.entry(id: shown.id) else {
                    guard scope == scopeGeneration else { return }
                    await entryIsGone(shown.id)
                    return
                }
                guard scope == scopeGeneration else { return }
                guard Self.isSameRevision(now, shown) else {
                    replace(now)
                    status = Status(entryID: shown.id, isFailure: true, text: Self.changedMessage)
                    return
                }
                try await current.delete(id: shown.id)
                guard scope == scopeGeneration else { return }
                entries.removeAll { $0.id == shown.id }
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

    /// Whether `current` is `shown` in the same revision: the same last change,
    /// to the millisecond (the graph rounds the dates it adopts after a save),
    /// the same state, and the same content. The rule of the terminal's
    /// panel before a delete.
    nonisolated static func isSameRevision(_ current: MemoryEntry, _ shown: MemoryEntry) -> Bool {
        current.id == shown.id
            && abs(current.updatedAt.timeIntervalSince(shown.updatedAt)) < 0.001
            && current.isArchived == shown.isArchived
            && current.content == shown.content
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
