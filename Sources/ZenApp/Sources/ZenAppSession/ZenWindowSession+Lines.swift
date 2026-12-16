//
//  ZenWindowSession+Lines.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The lines of a window: the routing of a submitted line (and whether the
//  window would refuse one now, for the controls that launch a command), the
//  serial executor, the flow of a line and of its turn, the stop, the prompt
//  history, and the attachments.
//

import Foundation
import ToolCore
import ZenCODECore

extension ZenWindowSession {
    // MARK: - Lines

    /// A line of the window runs: a line of the executor (``isBusy``), or a
    /// turn adopted from Telegram, which runs as its line.
    var isLineRunning: Bool {
        isBusy || adoptedTelegramPromptID != nil
    }

    /// A line of the window runs or waits; a turn adopted from Telegram runs
    /// as its line.
    var isLineRunningOrWaiting: Bool {
        isLineRunning || !queuedLines.isEmpty
    }

    /// Submits ``draft``: records it in the prompt history and routes it as
    /// the terminal does: a leading live `@mention` is sent to the shared
    /// chat at once, even while a line runs, and never queued (one without a
    /// message is refused, and so is every one while Telegram drives the
    /// slot); any other line goes through ``ZenLineRoute``. The draft is
    /// cleared unless the line is refused. A blank draft does nothing.
    public func submitDraft() {
        let line = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !isClosed else { return }
        history.record(line)
        switch SharedChatMentionParser.parse(from: line, readableHandles: mentionHandles) {
        case let .route(mention):
            // A refused line: the draft is kept.
            guard !refusedWhileDormant() else { return }
            draft = ""
            sendMention(mention, line: line)
        case .missingText:
            appendLocalNow(.local(text: SharedChatMentionParser.missingTextMessage, isFailure: true))
        case .none:
            if route(line) {
                draft = ""
            }
        }
    }

    /// Runs `line` through the window's executor, routed like a submitted
    /// line, without touching the draft or the history. The conversation is
    /// selected first, so the line's result shows (the menu and toolbar
    /// commands come here).
    ///
    /// `menuAnchor` is the point of the window the operator launched the
    /// line from (a toolbar button), over which the menus the line asks for
    /// open while it runs (``pendingRequestAnchor``); `nil` opens them over
    /// the composer. A line that waits in the queue or is refused forgets
    /// it: its menus open over the composer.
    public func run(_ line: String, menuAnchor: ZenMenuAnchor? = nil) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isClosed else { return }
        selectTab(.chat)
        route(trimmed, menuAnchor: menuAnchor)
    }

    /// Whether the window would refuse `line` now: ``route(_:menuAnchor:)``
    /// would answer ``ZenLineRoute/refuse(_:)`` for it, which is the case of
    /// a command that does not run while a prompt is running, asked while a
    /// line runs (``isLineRunning``). A view reads it in its body to show
    /// disabled the control that launches `line`, and the control is enabled
    /// again when the line ends: every state it reads is observed
    /// (``isBusy``, ``adoptedTelegramPromptID``, ``queuedLines``,
    /// ``isDrivenFromTelegram``, ``commandContext``). It has no side effects:
    /// it writes no row, selects no tab, and leaves the queue and the menu
    /// anchors alone. The refusal itself is unchanged.
    public func refusesNow(_ line: String) -> Bool {
        if case .refuse = currentRoute(for: line) {
            return true
        }
        return false
    }

    /// The route of `line` now, from the state of the window. The one
    /// computation behind ``route(_:menuAnchor:)`` and ``refusesNow(_:)``, so
    /// that what a control shows and what the window does cannot diverge. It
    /// only reads the state.
    private func currentRoute(for line: String) -> ZenLineRoute {
        ZenLineRoute.route(
            for: line,
            // A turn adopted from Telegram runs as the window's line.
            isLineRunning: isLineRunning,
            // While Telegram drives the slot the queue waits, whole, for
            // `/telegram off`, which must run now rather than wait behind it:
            // every line runs, and `perform` refuses all but the lines that
            // take the slot back, `/artifacts`, and `/memory`.
            hasQueuedLines: !isDrivenFromTelegram && !queuedLines.isEmpty,
            registry: ZenAppCommands.registry,
            context: commandContext
        )
    }

    /// Routes `line`, launched from `menuAnchor` (``run(_:menuAnchor:)``);
    /// `false` when it was refused.
    @discardableResult
    func route(_ line: String, menuAnchor: ZenMenuAnchor? = nil) -> Bool {
        switch currentRoute(for: line) {
        case .run:
            startLine(line, menuAnchor: menuAnchor)
        case .runBeside:
            startBeside(line, menuAnchor: menuAnchor)
        case .queue:
            guard queuedLines.count < Self.queueCapacity else {
                appendLocalNow(.local(
                    text: ChatSessionNoticeText.promptQueueFullText(isPromptRunning: isLineRunning),
                    isFailure: true
                ))
                return false
            }
            queuedLines.append(ZenQueuedLine(text: line))
            drainQueueIfIdle()
            sharedChatConsumerStateDidChange()
        case let .refuse(message):
            appendLocalNow(.local(text: message, isFailure: true))
            return false
        }
        return true
    }

    func startLine(_ line: String, menuAnchor: ZenMenuAnchor? = nil) {
        startExclusive { [weak self] stop in
            await self?.execute(line, stop: stop, menuAnchor: menuAnchor)
        }
    }

    /// Runs `work` as the one line of the executor, with a stop of its own
    /// (a stop of the previous line does not reach it); the queue drains
    /// after it.
    func startExclusive(_ work: @escaping @MainActor (ZenLineStop) async -> Void) {
        isBusy = true
        sharedChatConsumerStateDidChange()
        let stop = ZenLineStop()
        lineStop = stop
        lineTask = Task { [weak self] in
            await work(stop)
            self?.lineDidEnd()
        }
    }

    private func lineDidEnd() {
        lineTask = nil
        lineStop = nil
        isBusy = false
        guard !isClosed else { return }
        if statusFactsAreStale {
            scheduleStatusRefresh()
        }
        drainQueueIfIdle()
        sharedChatConsumerStateDidChange()
    }

    /// Starts the oldest queued line once nothing runs: not while Telegram
    /// drives the slot (the queue waits, whole, for `/telegram off`, as in the
    /// terminal) nor while a turn adopted from Telegram runs.
    func drainQueueIfIdle() {
        guard !isBusy, !isClosed, !isDrivenFromTelegram, adoptedTelegramPromptID == nil,
              !queuedLines.isEmpty else { return }
        let next = queuedLines.removeFirst()
        startLine(next.text)
    }

    private func startBeside(_ line: String, menuAnchor: ZenMenuAnchor? = nil) {
        let token = UUID()
        besideTasks[token] = Task { [weak self] in
            // Stop ends the exclusive line, not a command beside it.
            await self?.execute(line, stop: ZenLineStop(), menuAnchor: menuAnchor)
            guard let self else { return }
            self.besideTasks[token] = nil
            if self.statusFactsAreStale, !self.isBusy, self.besideTasks.isEmpty {
                self.scheduleStatusRefresh()
            }
        }
    }

    /// Removes a prompt from the queue before it runs.
    public func removeQueuedLine(_ id: UUID) {
        queuedLines.removeAll { $0.id == id }
        sharedChatConsumerStateDidChange()
    }

    /// The flow of one line (Docs/embedding.md, "Running a Line"), then the
    /// status facts when the line may have changed them, and the git summary.
    /// `stop` keeps a turn the line builds from starting once the operator
    /// stopped the line. `menuAnchor`, the point the line was launched from,
    /// counts among ``runningMenuAnchors`` from before the line runs until
    /// it ends, so the requests the line asks for open over it.
    private func execute(_ line: String, stop: ZenLineStop, menuAnchor: ZenMenuAnchor? = nil) async {
        let anchorToken = menuAnchor.map { anchor in
            let token = UUID()
            runningMenuAnchors.append((token: token, anchor: anchor))
            return token
        }
        defer {
            if let anchorToken {
                runningMenuAnchors.removeAll { $0.token == anchorToken }
            }
        }
        guard !isClosed else { return }
        await perform(line, stop: stop)
        guard !isClosed else { return }
        if ZenAppCommands.changesStatusFacts(line) {
            statusFactsAreStale = true
        }
        if statusFactsAreStale {
            await refreshStatus()
        }
        refreshGitStatus()
    }

    private func perform(_ line: String, stop: ZenLineStop) async {
        // While Telegram drives the slot the host admits `/exit`, `/artifacts`
        // and `/memory` as well as the lines that take it back.
        if case let .refused(text) = await sessionHost.admitLine(
            line, in: slotID, dormantCommands: [.exit, .browsing]
        ) {
            await appendLocal(.local(text: text, isFailure: true))
            return
        }
        // The bare `/memory` is the window's: it shows or hides the memory
        // sidebar, echoed as `/artifacts` is; `/memory context` and any other
        // argument go on to the shared command.
        if Self.memoryCommandTogglesSidebar(line) {
            await appendLocal(.commandLine(line))
            toggleMemorySidebar()
            return
        }
        guard let incarnation = await sessionHost.incarnation(in: slotID) else {
            await appendLocal(.local(text: Self.text(for: ChatSessionHostError.noSession), isFailure: true))
            return
        }
        let controller = incarnation.controller
        var prompt = line
        var purpose = ChatTurnPurpose.normal
        var typedByOperator = true

        let isCommand = line.hasPrefix("/")
        let outcome: ChatCommandOutcome?
        if isCommand {
            await appendLocal(.commandLine(line))
            outcome = await controller.handleCommandLine(line, context: commandContext)
        } else {
            // Read before the reply runs, so its echo precedes what it shows.
            let anchor = await ZenWindowSteps.anchor(in: sessionHost, slotID: slotID)
            outcome = await controller.pendingReplyAction(for: line)
            if let outcome, !Self.startsVisibleTurn(outcome) {
                echoReply(line, anchor: anchor)
            }
        }
        guard !isClosed else { return }
        if let outcome {
            await ZenWindowSteps.present(outcome.notices, in: sessionHost, slotID: slotID)
            if isCommand, ZenAppCommands.registry.descriptor(forLine: line)?.command == "/tasks" {
                await showRequestedTaskGraph()
            }
            switch outcome.action {
            case let .startTurn(commandPrompt, commandPurpose, locksResponseLanguage):
                prompt = commandPrompt
                purpose = commandPurpose
                typedByOperator = locksResponseLanguage
            case .channelCommand:
                switch await runChannelCommand(line, controller: controller) {
                case .none:
                    return
                case let .runPrompt(commandPrompt):
                    // The Builder's prompt `/feature` built, run as one the
                    // operator typed, as the terminal runs it.
                    prompt = commandPrompt
                case let .prefillPrompt(commandPrompt):
                    prefillDraft(with: commandPrompt)
                    return
                }
            default:
                return
            }
        }
        guard !isClosed else { return }
        await runTurn(
            prompt: prompt,
            purpose: purpose,
            typedByOperator: typedByOperator,
            stop: stop,
            controller: controller
        )
    }

    /// `true` when `outcome` starts a turn whose prompt shows: one the
    /// operator typed.
    private static func startsVisibleTurn(_ outcome: ChatCommandOutcome) -> Bool {
        if case let .startTurn(_, _, locksResponseLanguage) = outcome.action {
            return locksResponseLanguage
        }
        return false
    }

    /// The commands only the window runs: `/exit`, `/artifacts`, which
    /// toggles the artifacts sidebar (with arguments it answers the core's
    /// notice and toggles nothing), `/feature`
    /// (``runFeatureCommand(_:controller:)``), `/cron`
    /// (``runCronCommand(_:controller:)``), `/telegram`
    /// (``runTelegramCommand(_:)``), and `/voice`, which the app's voice
    /// session runs once this window became the one it follows
    /// (``ZenAppRuntime/runVoiceCommand(_:from:)``); every other channel
    /// command of the shared layer is not offered by the app, `/tools logs`
    /// (the terminal's panel of the recent tool calls) among them. While Telegram
    /// drives the slot, `/voice` never gets here: the host refuses it, as
    /// every line but `/telegram`, `/telegram off`, `/exit`, `/artifacts`, and
    /// `/memory`, before it runs (``perform(_:stop:)``). The result is what the
    /// line does next: only `/feature` builds a prompt.
    private func runChannelCommand(
        _ line: String,
        controller: ChatSessionController
    ) async -> ChannelCommandFollowUp {
        switch ZenAppCommands.registry.descriptor(forLine: line)?.command {
        case ZenAppCommands.feature.command:
            return await runFeatureCommand(line, controller: controller)
        case ZenAppCommands.cron.command:
            await runCronCommand(line, controller: controller)
        case ZenAppCommands.exit.command:
            closeRequested = true
        case ZenAppCommands.artifacts.command:
            let arguments = ChatCommandRegistry.arguments(from: line, commandPrefix: ZenAppCommands.artifacts.command)
            if arguments.isEmpty {
                toggleArtifactsSidebar()
            } else {
                await ZenWindowSteps.present([.artifactsTakeNoArguments], in: sessionHost, slotID: slotID)
            }
        case ZenAppCommands.telegram.command:
            await runTelegramCommand(line)
        case ZenAppCommands.voice.command:
            await runtime?.runVoiceCommand(line, from: self)
        default:
            await appendLocal(.local(text: "`\(line)` is not available in the app.", isFailure: true))
        }
        return .none
    }

    /// Shows the artifacts sidebar when it is hidden or shows the memory,
    /// hides it otherwise.
    public func toggleArtifactsSidebar() {
        toggleSidebar(.artifacts)
    }

    /// Shows the memory sidebar when it is hidden or shows the artifacts,
    /// hides it otherwise.
    public func toggleMemorySidebar() {
        toggleSidebar(.memory)
    }

    /// Hides the sidebar when it shows `content`; otherwise shows it with
    /// `content`, in place of what it showed.
    private func toggleSidebar(_ content: ZenWindowSidebar) {
        setSidebar(content, presented: !(isSidebarPresented && sidebarContent == content))
    }

    /// Shows the sidebar with `content` (`presented`), or hides it when it
    /// shows `content`; hiding another content changes nothing. The content
    /// stays the last one shown while the sidebar is hidden.
    func setSidebar(_ content: ZenWindowSidebar, presented: Bool) {
        if presented {
            if sidebarContent != content {
                sidebarContent = content
            }
            if !isSidebarPresented {
                isSidebarPresented = true
            }
        } else if isSidebarPresented, sidebarContent == content {
            isSidebarPresented = false
        }
    }

    /// Whether `line` is the bare `/memory`, which shows or hides the memory
    /// sidebar: the exact token `/memory`, the first word of the trimmed
    /// line, and nothing after it, as the terminal opens its panel. `/memory
    /// context` and every other argument run the shared command.
    nonisolated static func memoryCommandTogglesSidebar(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = ZenAppCommands.memory.command
        guard ZenLineRoute.commandToken(of: trimmed) == command else { return false }
        return ChatCommandRegistry.arguments(from: trimmed, commandPrefix: command).isEmpty
    }

    /// The artifact entries of ``fileArtifacts`` the operator did not open
    /// yet, for the badge of the toolbar's Artifacts button. It reads
    /// ``fileArtifacts``, so it is observed with it.
    public var unreadArtifactCount: Int {
        ZenArtifactTurnGroup.unreadCount(in: fileArtifacts)
    }

    /// Records that the operator opened the detail of the artifact entry
    /// `id` (``ZenArtifactEntry/id``): the entry is read from now on, for as
    /// long as the session lasts, whatever happens to its row. Idempotent: an
    /// entry already read, or one that is not in ``fileArtifacts``, changes
    /// nothing. ``fileArtifacts`` is reassigned only when an entry changes.
    public func markArtifactRead(id: String) {
        guard fileArtifacts.contains(where: { group in
            group.entries.contains { $0.id == id && !$0.readed }
        }) else { return }
        readArtifactIDs.insert(id)
        fileArtifacts = fileArtifacts.map { $0.markingRead([id]) }
    }

    /// Runs one turn in one chat-actor step (see
    /// ``ZenWindowSteps/runTurn(_:controller:in:slotID:hooks:hiddenPrompts:didReserve:)``),
    /// then shows how it ended, and returns it.
    @discardableResult
    func runTurn(
        prompt: String,
        purpose: ChatTurnPurpose,
        typedByOperator: Bool,
        stop: ZenLineStop,
        controller: ChatSessionController
    ) async -> ZenTurnOutcome {
        let outcome = await ZenWindowSteps.runTurn(
            ZenTurnStart(prompt: prompt, purpose: purpose, typedByOperator: typedByOperator, stop: stop),
            controller: controller,
            in: sessionHost,
            slotID: slotID,
            hooks: hooks,
            hiddenPrompts: hiddenPrompts,
            didReserve: turnDidReserve
        )
        switch outcome {
        case .finished:
            break
        case let .refused(error):
            await appendLocal(.local(text: Self.text(for: error), isFailure: true))
        case .cancelledBeforeStart:
            await appendLocal(.local(text: Self.turnCancelledText, isFailure: false))
        case let .failed(error):
            if let failure = error as? ChatTurnFailure {
                if failure.isCancellation {
                    await appendLocal(.local(text: Self.turnCancelledText, isFailure: false))
                } else {
                    await appendLocal(.local(
                        text: "Turn failed: \(failure.underlying.localizedDescription)",
                        isFailure: true
                    ))
                }
            } else {
                await appendLocal(.local(text: error.localizedDescription, isFailure: true))
            }
        }
        return outcome
    }

    /// The cards of the graphs a `/tasks` line published (explicit overviews),
    /// significant or not, one per publication, after what the line showed
    /// (its echo, its notices): each stays where it is, apart from the card of
    /// a turn. A line that published none (another action, no graph) shows
    /// its notices only.
    private func showRequestedTaskGraph() async {
        guard let requested = await ZenWindowSteps.requestedTaskGraphs(
            in: sessionHost,
            slotID: slotID,
            presenter: presenter
        ) else { return }
        guard !isClosed else { return }
        for overview in requested.overviews {
            projection.insertLocal(ZenLocalTranscriptItem(
                epoch: requested.anchor.epoch,
                anchorSequence: requested.anchor.sequence,
                content: .taskGraph(overview)
            ))
        }
        if projection.composeIfNeeded() {
            transcript = projection.items
        }
    }

    // MARK: - Stop and answers

    /// Esc of the terminal: cancels the turn that runs (the host fences it
    /// and drops its reservation, then the line's task is cancelled) and
    /// refuses the open requests, so a command waiting for an answer unwinds.
    /// The line's stop is set at once, before anything suspends, so a turn
    /// the line has not started yet never starts, reserved or not. The queue
    /// is kept. A turn adopted from Telegram is stopped by the slot's
    /// Telegram channel; while Telegram drives the slot nothing is stopped,
    /// as the terminal's Esc does not stop a turn the chat runs.
    public func stop() {
        guard !isClosed else { return }
        lineStop?.request()
        let sessionHost = sessionHost
        let slotID = slotID
        let line = lineTask
        Task {
            if await ZenWindowSteps.stop(in: sessionHost, slotID: slotID) {
                line?.cancel()
            }
        }
    }

    /// Answers the pending request `requestID` of the session the slot runs
    /// now; `nil` refuses it.
    public func answer(_ requestID: UUID, with answer: ChatPendingRequest.Answer?) {
        guard !isClosed else { return }
        let sessionHost = sessionHost
        let slotID = slotID
        Task {
            await ZenWindowSteps.answer(requestID, with: answer, in: sessionHost, slotID: slotID)
        }
    }

    // MARK: - History

    /// Puts the previous prompt of the history in the draft (↑ of the
    /// terminal); `false` when there is nothing older.
    @discardableResult
    public func recallPreviousPrompt() -> Bool {
        guard let text = history.recallPrevious(currentDraft: draft) else { return false }
        draft = text
        return true
    }

    /// Puts the next prompt of the history in the draft, or the draft from
    /// before the recall past the newest one (↓ of the terminal); `false`
    /// when no recall is in progress.
    @discardableResult
    public func recallNextPrompt() -> Bool {
        guard let text = history.recallNext(currentDraft: draft) else { return false }
        draft = text
        return true
    }

    // MARK: - Attachments

    /// Stages `urls` for the next prompt, one `/attach` command per file, as
    /// one line of the executor. Refused while a line runs, and, with one
    /// row, while Telegram drives the slot.
    public func attach(_ urls: [URL]) {
        guard !isClosed, !urls.isEmpty else { return }
        guard !refusedWhileDormant() else { return }
        let lines = urls.map(Self.attachCommandLine(for:))
        guard !isBusy else {
            refuseWhileBusy(command: "/attach")
            return
        }
        startExclusive { [weak self] stop in
            for line in lines {
                await self?.execute(line, stop: stop)
            }
        }
    }

    /// `/attach "<path>"`, with the quotes and backslashes of the path
    /// escaped for the `/attach` argument splitter.
    static func attachCommandLine(for url: URL) -> String {
        let path = url.isFileURL ? url.path(percentEncoded: false) : url.absoluteString
        let escaped = path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "/attach \"\(escaped)\""
    }
}
