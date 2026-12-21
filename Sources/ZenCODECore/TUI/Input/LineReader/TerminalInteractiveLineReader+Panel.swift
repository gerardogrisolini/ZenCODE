#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
#if canImport(os)
import os
#endif
import ZenCODERuntime

extension TerminalInteractiveLineReader {
    public func setPanelProcessing(_ isProcessing: Bool) async {
        withPanelLock { state in
            state.panelIsProcessing = isProcessing
        }
        await renderPanel()
    }

    /// Live voice reports when its spoken answer starts and stops playing.
    func setPanelSpeaking(_ isSpeaking: Bool) async {
        let changed = withPanelLock { state -> Bool in
            guard state.panelIsSpeaking != isSpeaking else {
                return false
            }
            state.panelIsSpeaking = isSpeaking
            return true
        }
        if changed {
            await renderPanel()
        }
    }

    /// Voice mode changed: on, paused, reading aloud, starting, or off. The
    /// mode text names it (see `panelModeTextLocked(state:)`).
    func setPanelVoiceState(_ voiceState: VoiceModeSessionState) async {
        let changed = withPanelLock { state -> Bool in
            guard state.panelVoiceState != voiceState else {
                return false
            }
            state.panelVoiceState = voiceState
            return true
        }
        if changed {
            await renderPanel()
        }
    }

    public func setPanelCommandSuggestions(_ suggestions: [TerminalCommandSuggestion]) async {
        withPanelLock { state in
            state.panelCommandSuggestions = suggestions
            state.panelCommandSuggestionIndex = 0
            state.editor.areSuggestionsDismissed = false
        }
        await renderPanel()
    }

    /// Installs the live `@mention` source used while the operator edits a
    /// mention token. Passing `nil` removes it.
    public func setPanelMentionSuggestionsProvider(
        _ provider: (@Sendable () async -> [TerminalCommandSuggestion])?
    ) {
        withPanelLock { state in
            state.panelMentionSuggestionsProvider = provider
        }
    }

    /// Replaces the `@mention` entries of the catalogue with a fresh roster
    /// snapshot while the cursor is completing a mention.
    ///
    /// Slash-command entries are untouched, so this never races the
    /// agent-scoped command catalogue. The refresh is single-flight and only
    /// runs for a mention token, so ordinary typing performs no extra work.
    func refreshPanelMentionSuggestionsIfNeeded() async {
        let provider = withPanelLock { state -> (@Sendable () async -> [TerminalCommandSuggestion])? in
            guard let provider = state.panelMentionSuggestionsProvider,
                  !state.isRefreshingMentionSuggestions,
                  TerminalPromptCompletion.completion(
                      buffer: state.panelBuffer,
                      cursorIndex: state.panelCursorIndex
                  )?.kind == .mention else {
                return nil
            }
            state.isRefreshingMentionSuggestions = true
            return provider
        }
        guard let provider else { return }
        let mentions = await provider()
        let didChange = withPanelLock { state -> Bool in
            state.isRefreshingMentionSuggestions = false
            let commands = state.panelCommandSuggestions.filter {
                !$0.command.hasPrefix("@")
            }
            let updated = commands + mentions
            guard updated != state.panelCommandSuggestions else {
                return false
            }
            state.panelCommandSuggestions = updated
            state.panelCommandSuggestionIndex = 0
            return true
        }
        guard didChange else { return }
        requestPanelRender()
    }

    public func setQueuedPromptCount(_ count: Int) async {
        withPanelLock { state in
            state.panelQueuedPromptCount = max(0, count)
        }
        await renderPanel()
    }

    /// Publishes how many attachments are staged for the next prompt so the
    /// panel can say so without the operator running `/attach list`.
    public func setPendingAttachmentCount(_ count: Int) async {
        let didChange = withPanelLock { state -> Bool in
            let bounded = max(0, count)
            guard state.panelPendingAttachmentCount != bounded else {
                return false
            }
            state.panelPendingAttachmentCount = bounded
            return true
        }
        guard didChange else {
            return
        }
        await renderPanel()
    }

    /// Replaces the panel mode override with `override` and resets the
    /// per-override state (a press-and-hold menu is dismissed while an
    /// override shows, and the command suggestion selection starts over).
    /// The caller holds the panel lock.
    private func applyPanelOverlayLocked(_ override: TerminalPanelModeOverride?, state: inout State) {
        state.panelOverlayOverride = override
        if override != nil {
            state.editor.resetPressAndHold()
        }
        state.panelCommandSuggestionIndex = 0
    }

    public func setPanelText(_ text: String, cursorIndex: Int? = nil) async {
        withPanelLock { state in
            // Programmatic text replaces the draft outright, so every piece of
            // navigation state derived from the old draft has to go with it.
            state.editor = TerminalPromptEditor()
            state.panelBuffer = Array(text)
            state.panelCursorIndex = min(max(0, cursorIndex ?? state.panelBuffer.count), state.panelBuffer.count)
        }
        await renderPanel()
    }

    public func refreshPanel() async {
        await renderPanel()
    }

    /// Drives the live input panel.
    ///
    /// The key read blocks the calling thread, so it runs through
    /// ``TerminalBlockingRead`` instead of directly on this task: a cooperative
    /// worker must never sit in a POSIX `poll`/`read` loop, or rendering, the
    /// status bar, and every background refresh task stall behind it. Reads are
    /// polled at a short timeout and gated on the panel's cancellation token, so
    /// `stopPanelInput()` unwinds the loop immediately rather than after the
    /// remainder of a long read window.
    func runPanelInputLoop(
        statusBar: TerminalStatusBar,
        onEvent: @escaping @Sendable (TerminalPromptInputEvent) async -> Void
    ) async {
        await runPanelInputLoop(
            statusBar: statusBar,
            onEvent: onEvent,
            readNextTimedResult: { token in
                await TerminalBlockingRead.run(token: token) { token in
                    Self.readTimedPanelKeyResult(reader: self, token: token)
                }
            }
        )
    }

    /// Reduces timed panel reads from one serial source. The production entry
    /// above supplies the cancellation-aware blocking transport; keeping this
    /// half separate lets lifecycle tests deterministically hold rendering while
    /// the same live loop consumes a controlled stream of timestamps.
    func runPanelInputLoop(
        statusBar _: TerminalStatusBar,
        onEvent: @escaping @Sendable (TerminalPromptInputEvent) async -> Void,
        readNextTimedResult: @escaping @Sendable (TerminalBlockingReadToken) async -> TimedPanelKeyReadResult?
    ) async {
        let token = TerminalBlockingReadToken()
        withPanelLock { state in
            state.panelLifecycle.replaceReadToken(with: token)?.cancel()
        }
        defer {
            token.cancel()
            withPanelLock { state in
                state.panelLifecycle.clearReadToken(token)
            }
        }

        while !Task.isCancelled, !token.isCancelled() {
            let timedResult = await readNextTimedResult(token)
            guard let timedResult else {
                // Cancelled: the panel is stopping and must not emit further
                // events for keys read during teardown.
                return
            }
            let key: Key
            switch timedResult.result {
            case let .key(value):
                key = value
            case .pickerEscape:
                key = .cancel
            case .timedOut:
                if invalidatePanelPressAndHoldForConsentIfNeeded() {
                    requestPanelRender()
                }
                continue
            case .endOfInput:
                _ = withPanelLock { state in
                    state.editor.resetPressAndHold()
                }
                await onEvent(.endOfInput)
                return
            }
            await handlePanelKey(
                key,
                timestampMilliseconds: timedResult.timestampMilliseconds,
                consumedPickerRepeat: timedResult.result.consumedPickerRepeat,
                onEvent: onEvent
            )
        }
    }

    /// Associates the result with monotonic time on the blocking worker. Doing
    /// this before the async hop keeps executor and rendering delays out of the
    /// repeat intervals observed by the reducer.
    static func readTimedPanelKeyResult(
        reader: TerminalInteractiveLineReader,
        token: TerminalBlockingReadToken
    ) -> TimedPanelKeyReadResult? {
        guard let result = readPanelKeyResult(reader: reader, token: token) else {
            return nil
        }
        return TimedPanelKeyReadResult(
            result: result,
            timestampMilliseconds: DispatchTime.now().uptimeNanoseconds / 1_000_000
        )
    }

    /// Blocking half of the panel read. Polls in short slices so the loop
    /// observes cancellation promptly, and stands down while a consent prompt
    /// owns the terminal so it cannot consume the operator's authorization key.
    static func readPanelKeyResult(
        reader: TerminalInteractiveLineReader,
        token: TerminalBlockingReadToken
    ) -> KeyReadResult? {
        while !token.isCancelled() {
            guard let result = reader.consentInputOwnership.withBackgroundRead({
                // The test synchronization point is deliberately immediately
                // before the raw read: publishing the token alone happens
                // before this dispatch-queue worker is scheduled.
                token.markBlockingReadEntered()
                let pickerEscapeBaseByte = reader.withPanelLock { state -> UInt8? in
                    guard state.panelSupportsPressAndHold,
                          state.panelOverlayOverride == nil,
                          !state.panelSharedChatReaderIsOpen,
                          state.panelSubAgentDetailMode == .closed,
                          let base = state.editor.pressAndHoldMenu?.base else {
                        return nil
                    }
                    let bytes = Array(String(base).utf8)
                    guard bytes.count == 1 else { return nil }
                    return bytes[0]
                }
                return reader.readKeyResult(
                    pollTimeoutMilliseconds: TerminalInteractiveLineReader.cancellationPollTimeout,
                    pickerEscapeBaseByte: pickerEscapeBaseByte
                )
            }) else {
                // Consent owns the terminal; report a timeout so the loop
                // re-checks cancellation without consuming any byte. Idle first
                // so the arbiter is not polled in a tight loop.
                Thread.sleep(forTimeInterval: consentBackoffSeconds)
                return .timedOut
            }
            if result == .timedOut {
                // Surface the timeout so the caller can re-evaluate its state
                // instead of holding this thread indefinitely.
                return .timedOut
            }
            return result
        }
        return nil
    }

    /// Routes one key to the layer that owns it and dispatches the result.
    ///
    /// The routing is decided by ``panelKeyRoute(for:subAgentDetailMode:isSharedChatReaderOpen:)``
    /// before any effect runs. A key left to the draft goes through the shared
    /// editor reducer, which runs entirely under the panel lock because it is
    /// pure and cannot suspend. Event delivery happens after the lock is
    /// released, and redraws are only enqueued there so slow terminal output
    /// never delays the next panel read.
    func handlePanelKey(
        _ key: Key,
        timestampMilliseconds: UInt64? = nil,
        consumedPickerRepeat: Character? = nil,
        onEvent: @escaping @Sendable (TerminalPromptInputEvent) async -> Void
    ) async {
        // The detail mode and the shared-chat reader are read in two critical
        // sections, the reader's only once the detail leaves the key to it.
        let subAgentDetailMode = withPanelLock { $0.panelSubAgentDetailMode }
        let route = Self.panelKeyRoute(
            for: key,
            subAgentDetailMode: subAgentDetailMode,
            isSharedChatReaderOpen: { withPanelLock { $0.panelSharedChatReaderIsOpen } }
        )
        switch route {
        case let .subAgentDetail(action):
            await onEvent(.subAgentDetail(action))
            return
        case .swallowedByDetailPanel:
            return
        case let .sharedChatReader(action):
            await onEvent(.sharedChatReaderNavigation(action))
            return
        case .editor:
            break
        }
        let effect = withPanelLock { state -> TerminalPromptEditorEffect in
            let effect = state.editor.apply(
                key,
                context: editorContextLocked(state: state),
                timestampMilliseconds: timestampMilliseconds,
                consumedPickerRepeat: consumedPickerRepeat
            )
            if case let .submitted(line) = effect {
                recordHistoryLocked(line, state: &state)
            }
            return effect
        }

        switch effect {
        case .ignored:
            return
        case .changed:
            // A mention token asks the chat for the live roster before drawing,
            // so the list is current even when a roster push event was lost.
            await refreshPanelMentionSuggestionsIfNeeded()
            requestPanelRender()
        case let .submitted(line):
            await onEvent(.submitted(line))
            requestPanelRender()
        case .cancelRequested:
            await onEvent(.cancelRequested)
            requestPanelRender()
        case .endOfInput:
            await onEvent(.endOfInput)
        case .toggleAccessMode:
            await onEvent(.toggleAccessModeRequested)
            requestPanelRender()
        case .toggleSharedChatReader:
            await onEvent(.toggleSharedChatReaderRequested)
            requestPanelRender()
        }
    }

    func setSharedChatReaderOpen(_ isOpen: Bool) {
        withPanelLock { state in
            state.panelSharedChatReaderIsOpen = isOpen
            if isOpen {
                state.editor.resetPressAndHold()
            }
        }
    }

    /// What the `/subagent` detail does with the panel keys. The `/artifacts`
    /// panel routes its keys through the same modes: its file list is a
    /// ``list``, a file's diff a ``detail``. Both open modes are modal: the
    /// panel hides the input panel and owns every key but end-of-input,
    /// swallowing those it does not bind, so the draft never changes behind
    /// it. The `/memory` panel adds the list with a search (``memoryList(isEditingSearch:isFiltered:)``)
    /// and the two modes of an entry that may be changed (``memoryDetail(_:)``,
    /// ``memoryDeleteConfirmation``).
    enum SubAgentDetailMode: Sendable, Equatable {
        /// No detail is open: every key belongs to the draft.
        case closed
        /// The detail lists the sub-agents in progress, and binds its
        /// navigation keys, `Enter` and `q` besides `Esc`.
        case list
        /// The list of the `/memory` entries, with a search: the navigation
        /// keys, `Enter` and `Esc` as in ``list``, but every typed character
        /// (`q`, `Q` and `/` included), a paste and `Backspace` edit the search
        /// (``TerminalSubAgentDetailAction/memorySearch(_:)``), so `q` does not
        /// close the list. The two values only choose the help the border
        /// shows: whether the operator is typing a search, and whether the
        /// list is filtered by one; they change no key.
        case memoryList(isEditingSearch: Bool, isFiltered: Bool)
        /// The detail shows an agent, and binds only the keys that scroll it
        /// and `Esc`.
        case detail
        /// The detail of a `/memory` entry the operator may act on: the keys
        /// of ``detail``, and the letters of `actions`, in either case.
        case memoryDetail(MemoryEntryActions)
        /// The detail of an `/artifacts` file whose whole file can be shown
        /// (``FileChangeArtifactDiff/canShowWholeFile(_:contextLines:lineLimit:)``):
        /// the keys of ``detail``, and `F`, in either case
        /// (``TerminalSubAgentDetailAction/toggleWholeFile``). The value only
        /// chooses the help the border shows, whether `F` switches to the
        /// whole file or back to the changed lines; it changes no key.
        case artifactDetail(showsWholeFile: Bool)
        /// The confirmation of deleting a `/memory` entry: only `Y` confirms,
        /// `N` and `Esc` cancel, and every other key, `Enter` included, is
        /// swallowed.
        case memoryDeleteConfirmation
    }

    /// The actions of the detail of a `/memory` entry: the ones its grant
    /// allows, the ones that apply to the entry shown.
    struct MemoryEntryActions: OptionSet, Sendable {
        let rawValue: Int

        /// `A`: archive an active entry.
        static let archive = MemoryEntryActions(rawValue: 1 << 0)
        /// `R`: restore an archived entry.
        static let restore = MemoryEntryActions(rawValue: 1 << 1)
        /// `D`: delete the entry, after a confirmation.
        static let delete = MemoryEntryActions(rawValue: 1 << 2)

        /// The action a letter asks for, in either case, if `self` has it.
        func action(forLetter letter: String) -> TerminalSubAgentDetailAction.MemoryEntryAction? {
            switch letter.lowercased() {
            case "a" where contains(.archive): .archive
            case "r" where contains(.restore): .restore
            case "d" where contains(.delete): .delete
            default: nil
            }
        }
    }

    /// Sets what the `/subagent` detail does with the panel keys and the
    /// panel mode override that goes with it in one critical section, so no
    /// reader of the panel state (the key routing, a render snapshot) sees the
    /// mode of one and the panel mode of the other;
    /// ``SubAgentDetailMode/closed`` gives every key back to the draft.
    /// Synchronous like ``setSharedChatReaderOpen(_:)`` so the routing
    /// changes before the next key is reduced, and it does not render: the
    /// caller redraws the panel with ``refreshPanel()``. The mode survives
    /// panel stops and resumes; only the chat loop that opened the detail
    /// changes it.
    func setSubAgentDetailMode(
        _ mode: SubAgentDetailMode,
        panelModeOverride override: TerminalPanelModeOverride?
    ) {
        withPanelLock { state in
            state.panelSubAgentDetailMode = mode
            if mode != .closed {
                state.editor.resetPressAndHold()
            }
            applyPanelOverlayLocked(override, state: &state)
        }
    }

    /// Semantic action of a key for the `/subagent` detail in `mode`, or
    /// `nil` for a key the detail does not bind, which the open panel
    /// swallows in either mode. In both modes the arrows, the page keys and
    /// `Home`/`End` scroll (the controller turns the arrows into the list
    /// focus) and `Esc` closes. Only the list binds `Enter` (open the focused
    /// agent) and `q`/`Q` (``TerminalSubAgentDetailAction/closeList``, which
    /// closes only the list): in an agent's detail they are swallowed too.
    /// The `/memory` list, ``SubAgentDetailMode/memoryList(isEditingSearch:isFiltered:)``,
    /// keeps the navigation, `Enter` (open) and `Esc` of the list but gives
    /// every typed character, `q`, `Q` and `/` included, and every paste to
    /// its search (``TerminalSubAgentDetailAction/memorySearch(_:)``, `input`),
    /// and `Backspace` too (`deleteBackward`); its other keys are swallowed.
    /// Only ``SubAgentDetailMode/memoryDetail(_:)`` binds `A`, `R` and `D` (and
    /// only those its actions allow), only ``SubAgentDetailMode/artifactDetail(showsWholeFile:)``
    /// binds `F` (the whole file of an `/artifacts` file), and only
    /// ``SubAgentDetailMode/memoryDeleteConfirmation`` binds `Y` (confirm), `N`
    /// and `Esc` (cancel): there every other key, scrolling included, is
    /// swallowed.
    static func subAgentDetailAction(
        for key: Key,
        mode: SubAgentDetailMode
    ) -> TerminalSubAgentDetailAction? {
        switch (mode, key) {
        case (.closed, _): nil
        case (.memoryDeleteConfirmation, .character("y")), (.memoryDeleteConfirmation, .character("Y")):
            .memoryEntry(.confirmDelete)
        case (.memoryDeleteConfirmation, .character("n")), (.memoryDeleteConfirmation, .character("N")),
             (.memoryDeleteConfirmation, .cancel):
            .memoryEntry(.cancelDelete)
        case (.memoryDeleteConfirmation, _): nil
        case let (.memoryList, .character(text)), let (.memoryList, .paste(text)):
            .memorySearch(.input(text))
        case (.memoryList, .backspace): .memorySearch(.deleteBackward)
        case (.memoryList, .enter), (.memoryList, .newline): .confirm
        case (_, .up): .scrollUp
        case (_, .down): .scrollDown
        case (_, .pageUp): .pageUp
        case (_, .pageDown): .pageDown
        case (_, .home), (_, .bufferStart): .top
        case (_, .end), (_, .bufferEnd): .bottom
        case (_, .cancel): .close
        case (.list, .enter), (.list, .newline): .confirm
        case (.list, .character("q")), (.list, .character("Q")): .closeList
        case let (.memoryDetail(actions), .character(letter)):
            actions.action(forLetter: letter).map(TerminalSubAgentDetailAction.memoryEntry)
        case (.artifactDetail, .character("f")), (.artifactDetail, .character("F")): .toggleWholeFile
        default: nil
        }
    }

    /// The layer of the panel that owns one key, decided before any effect.
    enum PanelKeyRoute: Sendable, Equatable {
        /// The `/subagent` detail binds the key.
        case subAgentDetail(TerminalSubAgentDetailAction)
        /// The open panel, modal in its list and in its detail, swallows a
        /// key it does not bind.
        case swallowedByDetailPanel
        /// The shared-chat reader binds the key.
        case sharedChatReader(TerminalSharedChatReaderAction)
        /// The key belongs to the draft editor.
        case editor
    }

    /// Precedence of the panel's key consumers.
    ///
    /// The `/subagent` detail (and the `/artifacts` panel) comes first;
    /// end-of-input keeps its usual meaning in every mode. The open panel is
    /// modal, in its list and in its detail alike: it owns every other key
    /// and swallows those it does not bind, so none of them edits, submits or
    /// completes the draft behind it, toggles the shared-chat reader
    /// (`Ctrl+Y`) or the access mode (`Ctrl+G`), or stops the generation; a
    /// paste is swallowed as well, except in the `/memory` list, where it
    /// reaches the search (``SubAgentDetailMode/memoryList(isEditingSearch:isFiltered:)``).
    /// `Esc` closes the panel (or goes back to its list) instead of stopping
    /// the generation.
    ///
    /// `isSharedChatReaderOpen` is asked only once no panel is open, so the
    /// caller reads the reader's state exactly when the routing needs it,
    /// after the detail mode.
    static func panelKeyRoute(
        for key: Key,
        subAgentDetailMode: SubAgentDetailMode,
        isSharedChatReaderOpen: () -> Bool
    ) -> PanelKeyRoute {
        if subAgentDetailMode != .closed, key != .endOfInput {
            guard let action = subAgentDetailAction(for: key, mode: subAgentDetailMode) else {
                return .swallowedByDetailPanel
            }
            return .subAgentDetail(action)
        }
        guard isSharedChatReaderOpen(),
              let action = sharedChatReaderAction(for: key) else {
            return .editor
        }
        return .sharedChatReader(action)
    }

    /// Navigation action of a key for the open shared-chat reader, or `nil`
    /// for a key it leaves to the draft.
    static func sharedChatReaderAction(for key: Key) -> TerminalSharedChatReaderAction? {
        switch key {
        case .up: .scrollUp
        case .down: .scrollDown
        case .left: .previousMessage
        case .right: .nextMessage
        case .home, .bufferStart: .firstMessage
        case .end, .bufferEnd: .lastMessage
        default: nil
        }
    }

    /// A consent prompt owns the TTY while panel reads report timeouts. Only
    /// that ownership condition invalidates the transient heuristic; ordinary
    /// polling timeouts never count as hold activity and leave it untouched.
    @discardableResult
    func invalidatePanelPressAndHoldForConsentIfNeeded() -> Bool {
        guard consentInputOwnership.isConsentActive else {
            return false
        }
        return withPanelLock { state in
            state.editor.resetPressAndHold()
        }
    }

    func editorContextLocked(state: State) -> TerminalPromptEditorContext {
        TerminalPromptEditorContext(
            history: state.history,
            suggestions: state.panelCommandSuggestions,
            // A panel's mode counts as an overlay of the prompt: no key of an
            // open panel reaches the draft anyway, and the completion menu
            // stays closed behind it.
            isOverlayActive: state.panelOverlayOverride != nil,
            isProcessing: state.panelIsProcessing,
            isSpeaking: state.panelIsSpeaking,
            supportsCompletions: true,
            clearsDraftOnCancel: true,
            supportsPressAndHold: state.panelSupportsPressAndHold
                && !state.panelSharedChatReaderIsOpen
                && state.panelSubAgentDetailMode == .closed
        )
    }
}
