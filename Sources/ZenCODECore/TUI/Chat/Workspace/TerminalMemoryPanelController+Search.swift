//
//  TerminalMemoryPanelController+Search.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import ZenCODERuntime

extension TerminalMemoryPanelController {
    // MARK: - Search

    /// Applies a key of the list's search; the caller made sure the list is
    /// shown. While the operator types the search, `input` adds its text
    /// (``searchInput(_:)``) up to `ChatMemorySearchQuery.maximumLength`
    /// characters in all, and `deleteBackward` removes the last character.
    /// Otherwise `/` starts typing the search, which keeps what it held, `q`
    /// and `Q` close the panel, and every other key is ignored.
    func handleSearch(_ action: TerminalSubAgentDetailAction.MemorySearchAction) async {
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
    func applySearch(_ text: String, isEditing: Bool) async {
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
    func clearSearch() {
        let previousQuery = searchQuery
        searchText = ""
        isEditingSearch = false
        updateSearch(from: previousQuery)
    }

    /// Cancels the search in flight, waiting or running, if any: whatever it
    /// answers is dropped.
    func cancelSearch() {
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
}
