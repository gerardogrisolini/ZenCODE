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
    func currentRoute(for line: String) -> ZenLineRoute {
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
    func route(_ line: String, origin: ZenLineOrigin = .user, menuAnchor: ZenMenuAnchor? = nil) -> Bool {
        switch currentRoute(for: line) {
        case .run:
            startLine(line, origin: origin, menuAnchor: menuAnchor)
        case .runBeside:
            startBeside(line, origin: origin, menuAnchor: menuAnchor)
        case .queue:
            guard queuedLines.count < Self.queueCapacity else {
                appendLocalNow(.local(
                    text: ChatSessionNoticeText.promptQueueFullText(isPromptRunning: isLineRunning),
                    isFailure: true
                ))
                return false
            }
            enqueue(line, origin: origin)
        case let .refuse(message):
            appendLocalNow(.local(text: message, isFailure: true))
            return false
        }
        return true
    }

    /// Routes `line`, which `origin` sent and the composer did not, without
    /// touching the draft, the history, or the selected tab: a line of the
    /// session that guides this one, or what the user asked for in a live call
    /// (``ZenWindowVoiceHost/voiceModeSubmit(_:)``). It returns at once and
    /// waits for no turn. A line the session would refuse now is refused here,
    /// so no row of the transcript tells it.
    ///
    /// A line of the guide is routed as a submitted one (``ZenLineRoute``), but
    /// its `/exit` waits in the queue while a line runs, as a prompt does: it
    /// ends the session after the work ahead of it, and interrupts none of it.
    /// A request by voice is a prompt whatever its text: it starts, or waits
    /// behind the line that runs and those that wait.
    func submit(_ line: String, origin: ZenLineOrigin) -> SessionToolSubmission {
        let isSpoken = origin.spokenRequest != nil
        let route: ZenLineRoute
        if isSpoken {
            if let reason = spokenLineRefusal { return .refused(reason) }
            route = isLineRunningOrWaiting ? .queue : .run
        } else {
            guard !isDrivenFromTelegram else { return .refused(Self.dormantRefusalText) }
            let isExitToQueue = line == SessionToolPrompt.exitCommand && isLineRunning
            route = isExitToQueue ? .queue : currentRoute(for: line)
        }
        switch route {
        case let .refuse(message):
            return .refused(message)
        case .queue where queuedLines.count >= Self.queueCapacity:
            return .refused(ChatSessionNoticeText.promptQueueFullText(isPromptRunning: isLineRunning))
        case .queue:
            enqueue(line, origin: origin)
        case .run where isSpoken:
            // Not `route(_:)`, which would read the text as a command.
            startLine(line, origin: origin)
        case .run, .runBeside:
            self.route(line, origin: origin)
        }
        return route == .queue && !queuedLines.isEmpty ? .queued(position: queuedLines.count) : .started
    }

    /// Why a request by voice cannot join the lines of this window now, in
    /// whole sentences for the user; `nil` when it can. A session about to
    /// close would drop it without a word.
    private var spokenLineRefusal: String? {
        if isClosed || isLeaving || closeRequested || isExitRunningOrWaiting {
            "This session is closing, so it takes no more requests."
        } else if closeQuestion != nil {
            "The app asks whether to close this session. The user has to answer in its window first, "
                + "and can then ask again."
        } else if isDrivenFromTelegram {
            "This session is driven from Telegram now, and takes requests from there only."
        } else {
            nil
        }
    }

    /// An `/exit` runs or waits: no line behind it would run.
    private var isExitRunningOrWaiting: Bool {
        func isExit(_ text: String?, from origin: ZenLineOrigin) -> Bool {
            origin.spokenRequest == nil
                && text.map(ZenLineRoute.commandToken(of:)) == ZenAppCommands.exit.command
        }
        return queuedLines.contains { isExit($0.text, from: $0.origin) }
            || lines.exclusive.map { isExit($0.text, from: $0.origin) } == true
    }

    /// Adds `line` to the queue, which has room for it.
    func enqueue(_ line: String, origin: ZenLineOrigin) {
        queuedLines.append(ZenQueuedLine(text: line, origin: origin))
        drainQueueIfIdle()
        sharedChatConsumerStateDidChange()
    }

    func startLine(_ line: String, origin: ZenLineOrigin = .user, menuAnchor: ZenMenuAnchor? = nil) {
        startExclusive(origin, text: line) { [weak self] stop in
            await self?.execute(line, origin: origin, stop: stop, menuAnchor: menuAnchor)
        }
    }

    /// Runs `work` as the one line of the executor, with a stop of its own
    /// (a stop of the previous line does not reach it); the queue drains
    /// after it. `text` is the submitted line, when it is one.
    func startExclusive(
        _ origin: ZenLineOrigin = .user,
        text: String? = nil,
        _ work: @escaping @MainActor (ZenLineStop) async -> Void
    ) {
        isBusy = true
        lines.exclusive = ZenRunningLines.Line(origin: origin, text: text)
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
        lines.exclusive = nil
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
    /// terminal), while a turn adopted from Telegram runs, while `/exit` asks
    /// its question, nor once the session is to close (``closeRequested``).
    func drainQueueIfIdle() {
        guard !isBusy, !isClosed, !isDrivenFromTelegram, adoptedTelegramPromptID == nil,
              closeQuestion == nil, !closeRequested, !queuedLines.isEmpty else { return }
        let next = queuedLines.removeFirst()
        if let request = next.origin.spokenRequest {
            startQueuedSpokenLine(request)
        } else {
            startLine(next.text, origin: next.origin)
        }
    }

    /// Starts the line of a request by voice that waited in the queue. When no
    /// request may start a turn by now
    /// (``ChatSessionController/spokenRequestRefusal()``), it runs none: the
    /// conversation and the live call are told why.
    private func startQueuedSpokenLine(_ request: ChatSpokenRequest) {
        let origin = ZenLineOrigin.live(request)
        startExclusive(origin, text: request.text) { [weak self] stop in
            guard let self else { return }
            if let controller = await sessionHost.incarnation(in: slotID)?.controller,
               let reason = await controller.spokenRequestRefusal() {
                await ZenWindowSteps.present(
                    [.operationFailed(description: "a request by voice was not done: \(reason)")],
                    in: sessionHost,
                    slotID: slotID
                )
                await controller.spokenRequestWasRefused(request, reason: reason)
                return
            }
            await execute(request.text, origin: origin, stop: stop)
        }
    }

    private func startBeside(_ line: String, origin: ZenLineOrigin, menuAnchor: ZenMenuAnchor? = nil) {
        let running = ZenRunningLines.Line(origin: origin, text: line)
        let token = running.id
        lines.beside.append(running)
        besideTasks[token] = Task { [weak self] in
            // Stop ends the exclusive line, not a command beside it.
            await self?.execute(line, origin: origin, stop: ZenLineStop(), menuAnchor: menuAnchor)
            guard let self else { return }
            self.lines.beside.removeAll { $0.id == token }
            self.besideTasks[token] = nil
            if self.statusFactsAreStale, !self.isBusy, self.besideTasks.isEmpty {
                self.scheduleStatusRefresh()
            }
        }
    }

    /// Removes a prompt from the queue before it runs. The session that sent
    /// it is told: it would wait for its end. So is the live call that asked
    /// for it; the chat adds nothing, as the user removed it.
    public func removeQueuedLine(_ id: UUID) {
        guard let index = queuedLines.firstIndex(where: { $0.id == id }) else { return }
        let line = queuedLines.remove(at: index)
        sharedChatConsumerStateDidChange()
        if line.origin == .guide {
            guidedBy?.userRemovedLine(line.text, in: self)
        }
        if let request = line.origin.spokenRequest {
            Task { [sessionHost, slotID] in
                await sessionHost.incarnation(in: slotID)?.controller.spokenRequestWasRefused(
                    request,
                    reason: "The user removed this request from the queue before it started. "
                        + "Nothing was done about it, and the user can ask again."
                )
            }
        }
    }

    /// The flow of one line (Docs/embedding.md, "Running a Line"), then the
    /// status facts when the line may have changed them, and the git summary.
    /// `stop` keeps a turn the line builds from starting once the operator
    /// stopped the line. `menuAnchor`, the point the line was launched from,
    /// counts among ``runningMenuAnchors`` from before the line runs until
    /// it ends, so the requests the line asks for open over it.
    func execute(
        _ line: String,
        origin: ZenLineOrigin = .user,
        stop: ZenLineStop,
        menuAnchor: ZenMenuAnchor? = nil
    ) async {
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
        if isStillOfGuide(origin) {
            guidedBy?.lineWillStart(in: self)
        }
        let reply = await perform(line, origin: origin, stop: stop)
        // A request by voice may have started no turn: its call hears of it.
        if let request = origin.spokenRequest {
            await sessionHost.incarnation(in: slotID)?.controller.spokenRequestLineDidEnd(request)
        }
        guard !isClosed else { return }
        if isStillOfGuide(origin) {
            // A `/exit` that closes the session is no line without a turn: the
            // guide is told that the session closed.
            guidedBy?.lineDidEnd(line, reply: closeRequested ? nil : reply, in: self)
        }
        if origin.spokenRequest == nil, ZenAppCommands.changesStatusFacts(line) {
            statusFactsAreStale = true
        }
        if statusFactsAreStale {
            await refreshStatus()
        }
        refreshGitStatus()
    }

    /// What `line` answered when it started no turn; `nil` when it ran one, and
    /// once the window closed.
    private func perform(_ line: String, origin: ZenLineOrigin, stop: ZenLineStop) async -> ZenLineReply? {
        // A request by voice was heard, not typed: nothing of its text is a
        // command, of the app or of the session. And none starts while Telegram
        // drives the slot (``submit(_:origin:)``, ``drainQueueIfIdle()``).
        let isSpoken = origin.spokenRequest != nil
        // While Telegram drives the slot the host admits `/exit`, `/artifacts`
        // and `/memory` as well as the lines that take it back.
        if !isSpoken, case let .refused(text) = await sessionHost.admitLine(
            line, in: slotID, dormantCommands: [.exit, .browsing]
        ) {
            await appendLocal(.local(text: text, isFailure: true))
            return ZenLineReply(text, isFailure: true)
        }
        // The bare `/memory` is the window's: it shows or hides the memory
        // sidebar, echoed as `/artifacts` is; `/memory context` and any other
        // argument go on to the shared command.
        if !isSpoken, Self.memoryCommandTogglesSidebar(line) {
            await appendLocal(.commandLine(line))
            toggleMemorySidebar()
            return ZenLineReply()
        }
        // So are the bare `/tasks` and its list actions, for the tasks
        // sidebar; every other action goes on to the shared command.
        if !isSpoken, Self.tasksCommandTogglesSidebar(line) {
            await appendLocal(.commandLine(line))
            toggleTasksSidebar()
            return ZenLineReply()
        }
        guard let incarnation = await sessionHost.incarnation(in: slotID) else {
            let text = Self.text(for: ChatSessionHostError.noSession)
            await appendLocal(.local(text: text, isFailure: true))
            return ZenLineReply(text, isFailure: true)
        }
        let controller = incarnation.controller
        var prompt = line
        var purpose = ChatTurnPurpose.normal
        var typedByOperator = true

        let isCommand = !isSpoken && line.hasPrefix("/")
        let outcome: ChatCommandOutcome?
        if isCommand {
            await appendLocal(.commandLine(line))
            outcome = await controller.handleCommandLine(line, context: commandContext)
        } else if await awaitsReplyOfUser(to: origin, controller: controller) {
            let text = SessionToolReply.waitsForUserReplyText
            await appendLocal(.local(text: text, isFailure: true))
            return ZenLineReply(text, isFailure: true)
        } else {
            // Read before the reply runs, so its echo precedes what it shows.
            let anchor = await ZenWindowSteps.anchor(in: sessionHost, slotID: slotID)
            outcome = await controller.pendingReplyAction(for: line)
            if let outcome, !Self.startsVisibleTurn(outcome) {
                echoReply(line, anchor: anchor)
            }
        }
        guard !isClosed else { return nil }
        if let outcome {
            keepNewAttachmentsForLaterPrompt(outcome.notices)
            await ZenWindowSteps.present(outcome.notices, in: sessionHost, slotID: slotID)
            switch outcome.action {
            case let .startTurn(commandPrompt, commandPurpose, locksResponseLanguage):
                prompt = commandPrompt
                purpose = commandPurpose
                typedByOperator = locksResponseLanguage
            case .channelCommand:
                switch await runChannelCommand(line, origin: origin, controller: controller) {
                case .none:
                    return ZenLineReply()
                case let .runPrompt(commandPrompt):
                    // The Builder's prompt `/feature` built, run as one the
                    // operator typed, as the terminal runs it.
                    prompt = commandPrompt
                case let .prefillPrompt(commandPrompt):
                    prefillDraft(with: commandPrompt)
                    return ZenLineReply()
                }
            default:
                return ZenLineReply(outcome.notices)
            }
        }
        guard !isClosed else { return nil }
        let leavesAttachments = origin.spokenRequest.map { requestsWithoutAttachments.remove($0.id) != nil } ?? false
        switch await runTurn(
            prompt: prompt,
            purpose: purpose,
            typedByOperator: typedByOperator,
            takesAttachments: typedByOperator && origin.isOfUser && !leavesAttachments,
            isWorkOfGuide: isStillOfGuide(origin),
            spokenRequest: origin.spokenRequest,
            stop: stop,
            controller: controller
        ) {
        case .finished, .failed: return nil
        case let .refused(error): return ZenLineReply(Self.text(for: error), isFailure: true)
        case .cancelledBeforeStart: return ZenLineReply(Self.turnCancelledText)
        }
    }

    /// A request by voice takes the attachments that were ready when it was
    /// said, as a typed prompt does. What `notices` say is attached now came
    /// later, for another prompt: the requests that wait leave it alone.
    private func keepNewAttachmentsForLaterPrompt(_ notices: [ChatSessionNotice]) {
        guard notices.contains(where: { if case .attachmentsAdded = $0 { true } else { false } }) else { return }
        requestsWithoutAttachments.formUnion(queuedLines.compactMap { $0.origin.spokenRequest?.id })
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
    /// (``runTelegramCommand(_:)``), and `/voice` and `/live`, which the app's
    /// voice session runs, on this window or on the one voice stays on
    /// (``ZenAppRuntime/runVoiceCommand(_:from:)``); every other channel
    /// command of the shared layer is not offered by the app, `/tools logs`
    /// (the terminal's panel of the recent tool calls) among them. While Telegram
    /// drives the slot, `/voice` and `/live` never get here: the host refuses
    /// them, as every line but `/telegram`, `/telegram off`, `/exit`,
    /// `/artifacts`, and `/memory`, before they run (``perform(_:stop:)``).
    /// The result is what the line does next: only `/feature` builds a prompt.
    /// `origin`, who sent the line, decides what `/exit` asks
    /// (``requestExit(from:)``).
    private func runChannelCommand(
        _ line: String,
        origin: ZenLineOrigin,
        controller: ChatSessionController
    ) async -> ChannelCommandFollowUp {
        switch ZenAppCommands.registry.descriptor(forLine: line)?.command {
        case ZenAppCommands.feature.command:
            return await runFeatureCommand(line, controller: controller)
        case ZenAppCommands.cron.command:
            await runCronCommand(line, controller: controller)
        case ZenAppCommands.exit.command:
            requestExit(from: origin)
        case ZenAppCommands.artifacts.command:
            let arguments = ChatCommandRegistry.arguments(from: line, commandPrefix: ZenAppCommands.artifacts.command)
            if arguments.isEmpty {
                toggleArtifactsSidebar()
            } else {
                await ZenWindowSteps.present([.artifactsTakeNoArguments], in: sessionHost, slotID: slotID)
            }
        case ZenAppCommands.telegram.command:
            await runTelegramCommand(line)
        case ZenAppCommands.voice.command, ZenAppCommands.live.command:
            await runtime?.runVoiceCommand(line, from: self)
        default:
            await appendLocal(.local(text: "`\(line)` is not available in the app.", isFailure: true))
        }
        return .none
    }

    /// Shows the artifacts sidebar when it is hidden or shows another
    /// content, hides it otherwise.
    public func toggleArtifactsSidebar() {
        toggleSidebar(.artifacts)
    }

    /// Shows the memory sidebar when it is hidden or shows another content,
    /// hides it otherwise.
    public func toggleMemorySidebar() {
        toggleSidebar(.memory)
    }

    /// Shows the tasks sidebar when it is hidden or shows another content,
    /// hides it otherwise.
    public func toggleTasksSidebar() {
        toggleSidebar(.tasks)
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

    /// Whether `line` shows or hides the tasks sidebar: the exact token
    /// `/tasks` alone, or followed by nothing but one of its list actions
    /// (``ZenAppCommands/taskListActions``). Every other action and argument
    /// runs the shared command.
    nonisolated static func tasksCommandTogglesSidebar(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = ZenAppCommands.tasks.command
        guard ZenLineRoute.commandToken(of: trimmed) == command else { return false }
        let arguments = ChatCommandRegistry.arguments(from: trimmed, commandPrefix: command)
        // The shared command reads its action in any case.
        return arguments.isEmpty || ZenAppCommands.taskListActions.contains(arguments.lowercased())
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
    /// ``ZenWindowSteps/runTurn(_:controller:in:slotID:hooks:hiddenPrompts:)``),
    /// then shows how it ended, tells it to the session that guides this one,
    /// and returns it. `isWorkOfGuide` says whether that session started it,
    /// and `spokenRequest` is the request by voice that it runs.
    @discardableResult
    func runTurn(
        prompt: String,
        purpose: ChatTurnPurpose,
        typedByOperator: Bool,
        takesAttachments: Bool = false,
        isWorkOfGuide: Bool = false,
        spokenRequest: ChatSpokenRequest? = nil,
        stop: ZenLineStop,
        controller: ChatSessionController
    ) async -> ZenTurnOutcome {
        stop.beginTurn()
        await guidedBy?.turnWillStart(in: self, isWorkOfGuide: isWorkOfGuide)
        let outcome = await ZenWindowSteps.runTurn(
            ZenTurnStart(
                prompt: prompt,
                purpose: purpose,
                typedByOperator: typedByOperator,
                takesAttachments: takesAttachments,
                spokenRequest: spokenRequest,
                stop: stop
            ),
            controller: controller,
            in: sessionHost,
            slotID: slotID,
            hooks: hooks,
            hiddenPrompts: hiddenPrompts
        )
        stop.endTurn()
        reviewStopQuestion()
        await showEnd(of: outcome)
        // Once its rows are written, and before the next line can start.
        await guidedBy?.turnDidEnd(outcome, in: self)
        return outcome
    }

    private func showEnd(of outcome: ZenTurnOutcome) async {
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
    }
}
