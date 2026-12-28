//
//  ZenWorkspaceWindow.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The window of the app: the sessions it hosts, of one or more project
//  folders, each one a slot of its own that works in parallel with the
//  others, and the one it shows.
//

import Foundation
import Observation
import ZenCODECore

/// The sessions of the app's window, in the order they opened (``sessions``),
/// and the one the window shows (``selectedSession``). The sessions may be in
/// different folders (projects, worktrees), and the window may start with no
/// folder, hence with no session. The app has one window at a time; when it
/// closes and opens again, the new one has a container of its own.
///
/// Each session is a ``ZenWindowSession``: a slot of the host on a runner of
/// its own, so its model, agent, and thinking level are its own, and it
/// generates, waits for an answer, or is driven from Telegram while the
/// operator works in another session of the window. New Session
/// (``openNewSession(in:)``) adds a session to the window, clean as the first
/// one (never with the selection of another session), and selects it.
///
/// `/exit` in a session closes that session alone (``closeSession(_:)``);
/// once the last session closed, the window asks to close
/// (``closeRequested``). When the system window closes, ``close()`` closes
/// every session, also one still opening.
///
/// The window can show the Live session instead (``showLive()``), which is
/// never one of ``sessions`` nor the selected one: what acts on the selected
/// session or on its folder does so with Live on screen too. Live keeps the
/// window open once its last session closed, and stops with the window.
@MainActor
@Observable
public final class ZenWorkspaceWindow {
    /// The folder of the first session of the window; `nil` when the window
    /// starts with none.
    public let workspace: URL?
    /// The open sessions of the window, in the order they opened.
    public private(set) var sessions: [ZenWindowSession] = []
    /// The session the window shows, unless it shows Live (``isShowingLive``);
    /// `nil` before the first one opened, and once none is left.
    public private(set) var selectedSession: ZenWindowSession?
    /// ``showLive()`` ran, and no session was selected since; kept once Live
    /// stopped.
    private var showsLive = false
    /// A session of the window is opening (``openFirstSession()``,
    /// ``openNewSession(in:)``).
    public private(set) var isOpeningSession = false
    /// Why a window with no session could not open one; `nil` otherwise, and
    /// cleared by the next opening. A window with a session shows the failure
    /// as a row of the session on screen instead.
    public private(set) var openFailure: String?
    /// The folder ``openFailure`` is about.
    public private(set) var openFailureWorkspace: URL?
    /// The last session of the window is closing: `true` from when
    /// ``closeSession(_:)`` removes it until a session joins the window, so no
    /// placeholder shows while the window is about to close. While Live is
    /// active the window waits for its end to close.
    public private(set) var isClosingLastSession = false
    /// The last session of the window closed (`/exit`, ``closeSession(_:)``):
    /// the shell closes the window. ``close()`` does not set it.
    public private(set) var closeRequested = false
    /// The worktree the window asks the name of, for a new session in it
    /// (``requestWorktreeSession(from:)``); `nil` when it asks none.
    public var worktreeRequest: ZenWorktreeSessionRequest?

    /// Runs when ``selectedSession`` changes, with the new selection: the
    /// shell tells the runtime when the window is the key one
    /// (``ZenAppRuntime/windowDidBecomeActive(_:)``).
    @ObservationIgnored public var selectionDidChange: (@MainActor (ZenWindowSession?) -> Void)?
    /// Brings the system window forward, set by the shell: Live shows a
    /// session with it (`sessions.show`).
    @ObservationIgnored public var bringToFront: (@MainActor () -> Void)?
    /// Whether the user is writing in a field of the app, set by the shell: Live
    /// then leaves the screen as it is.
    @ObservationIgnored public var isUserTyping: (@MainActor () -> Bool)?

    @ObservationIgnored private let runtime: ZenAppRuntime
    /// ``openFirstSession()`` ran.
    private var didOpenFirstSession = false
    /// ``openFirstSession()`` has a folder to open and did not run yet.
    public var isAwaitingFirstSession: Bool {
        workspace != nil && !didOpenFirstSession && !isClosingWindow
    }
    /// The shell has observed the native window close; don't reuse it while
    /// the asynchronous teardown starts.
    public private(set) var isClosingWindow = false
    /// ``close()`` ran.
    @ObservationIgnored public private(set) var isClosed = false
    /// The sessions still opening.
    @ObservationIgnored private var openingCount = 0
    /// ``close()`` waits here for the sessions still opening.
    @ObservationIgnored private var openingsDidEnd: [CheckedContinuation<Void, Never>] = []
    /// The saved sessions a new session is opening for.
    @ObservationIgnored private var savedSessionOpenings: Set<SavedSessionOpening> = []
    /// The project folder of each ZenCODE worktree a session opened in, by the
    /// standardized path of the worktree; read when the session joins the
    /// window, so that the sidebar reads no files.
    @ObservationIgnored private var worktreeProjects: [String: URL] = [:]
    /// Waits, with no session left, for Live to end before asking to close;
    /// `nil` when nothing does.
    @ObservationIgnored private(set) var liveEndWait: Task<Void, Never>?

    public init(runtime: ZenAppRuntime, workspace: URL?) {
        self.runtime = runtime
        self.workspace = workspace
        runtime.workspaceWindow = self
    }

    // MARK: - Opening

    /// The folder a new session opens in by default: that of the selected
    /// session, else ``workspace``; `nil` when there is neither.
    public var newSessionWorkspace: URL? {
        selectedSession?.workspace ?? workspace
    }

    /// Opens the first session of the window, clean as a first launch on
    /// ``workspace`` (``ZenAppRuntime/openWindow(workspace:)``), and
    /// selects it; a failure is kept in ``openFailure``. Only the first call
    /// does anything, and nothing in a window without a folder.
    public func openFirstSession() async {
        guard let workspace, !didOpenFirstSession, !isClosingWindow, !isClosed else { return }
        didOpenFirstSession = true
        beginOpening()
        defer { endOpening() }
        do {
            let session = try await runtime.openWindow(workspace: workspace)
            guard !isClosed, !isClosingWindow else {
                await session.close()
                return
            }
            add(session, selecting: selectedSession == nil)
        } catch {
            guard !isClosed else { return }
            openFailureWorkspace = workspace
            openFailure = Self.describe(error)
        }
    }

    /// Opens a new session of `workspace`, by default
    /// ``newSessionWorkspace``, in this window, clean as the first one: from
    /// the defaults of that folder, never with the selection (agent, model,
    /// thinking level, tools, skills) of another session
    /// (``ZenAppRuntime/openWindow(workspace:)``),
    /// adds it after the others, and selects it. It opens also while other
    /// sessions of the window generate or are driven from Telegram. On a
    /// failure the session on screen shows it as an error row.
    ///
    /// - Returns: The new session; `nil` when there is no folder, when it could
    ///   not open, or when the window closed meanwhile (the session is closed
    ///   then).
    @discardableResult
    public func openNewSession(in workspace: URL? = nil) async -> ZenWindowSession? {
        guard !isClosed, !isClosingWindow, !closeRequested,
              let workspace = workspace ?? newSessionWorkspace else { return nil }
        do {
            let session = try await openSession(in: workspace)
            if let session {
                select(session)
            }
            return session
        } catch {
            guard !isClosed else { return nil }
            let shown = (shownSession ?? selectedSession).flatMap { $0.isClosed ? nil : $0 }
                ?? sessions.last { !$0.isClosed }
            if let shown {
                // The row names the folder when its session is of another one.
                let path = workspace.standardizedFileURL.path
                let folder = shown.workspace.standardizedFileURL.path == path
                    ? nil
                    : PathPresentation.abbreviatedHome(path)
                shown.appendLocalNow(.local(
                    text: Self.newSessionFailureText(for: error, in: folder),
                    isFailure: true
                ))
            } else {
                openFailureWorkspace = workspace
                openFailure = Self.describe(error)
            }
            return nil
        }
    }

    /// Opens a new session of `workspace` as ``openNewSession(in:)`` does, but
    /// what is on screen stays, Live too: the session is selected only when
    /// none was. It throws the failure instead of showing it. The session
    /// starts with `agent` and the model `modelID`, by default those of the
    /// folder (``ZenAppRuntime/openWindow(workspace:agent:modelID:)``).
    ///
    /// - Returns: The new session; `nil` when the window closed meanwhile (the
    ///   session is closed then).
    func openSession(
        in workspace: URL,
        agent: AgentProfile? = nil,
        modelID: String? = nil
    ) async throws -> ZenWindowSession? {
        beginOpening()
        defer { endOpening() }
        let session = try await runtime.openWindow(workspace: workspace, agent: agent, modelID: modelID)
        guard !isClosed, !isClosingWindow else {
            await session.close()
            return nil
        }
        add(session, selecting: selectedSession == nil)
        return session
    }

    // MARK: - Selection

    /// Shows `session`, also in place of Live; nothing for a session that is
    /// not of this window.
    public func select(_ session: ZenWindowSession) {
        guard sessions.contains(where: { $0 === session }) else { return }
        if showsLive {
            runtime.live.session?.dismissStopQuestion()
            showsLive = false
        }
        setSelection(session)
    }

    // MARK: - Live

    /// The window shows Live, or its start: from ``showLive()`` until a session
    /// is selected (``select(_:)``) or Live stops, however it does.
    public var isShowingLive: Bool {
        guard showsLive else { return false }
        return switch runtime.live.state {
        case .starting, .running: true
        case .off, .stopping: false
        }
    }

    /// The session on screen: the Live one while the window shows it (`nil`
    /// while it starts), else ``selectedSession``.
    public var shownSession: ZenWindowSession? {
        isShowingLive ? runtime.live.session : selectedSession
    }

    /// Live runs and another session is on screen: Live keeps the voice, so a
    /// `/voice` line there would only be refused.
    public var isVoiceHeldByLive: Bool {
        runtime.live.session != nil && !isShowingLive
    }

    /// Shows Live, and starts it when it is off; nothing while it stops.
    /// ``selectedSession`` stays, and shows again when Live stops.
    public func showLive() {
        let live = runtime.live
        guard !isClosed, !isClosingWindow, !closeRequested, live.state != .stopping else { return }
        selectedSession?.dismissStopQuestion()
        showsLive = true
        guard live.state == .off else { return }
        Task {
            // The window may have closed meanwhile.
            guard !isClosed, !isClosingWindow else { return }
            await live.start()
        }
    }

    // MARK: - Projects

    /// The project folders of the app (``ZenProjectRegistry/projects``), then
    /// the folders of the open sessions that are not among them, in the order
    /// they opened. Folders are told apart by their standardized path, and a
    /// worktree is a folder of its own here, unlike in ``projectGroups``.
    public var projectWorkspaces: [URL] {
        var workspaces = runtime.projects.projects
        var paths = Set(workspaces.map(\.standardizedFileURL.path))
        for session in sessions where paths.insert(session.workspace.standardizedFileURL.path).inserted {
            workspaces.append(session.workspace.standardizedFileURL)
        }
        return workspaces
    }

    /// The projects of the sidebar, each with its sessions in the order they
    /// opened: the project folders of the app, then the other
    /// ``projectWorkspace(of:)`` of the open sessions.
    public var projectGroups: [(workspace: URL, sessions: [ZenWindowSession])] {
        var workspaces = runtime.projects.projects
        var paths = Set(workspaces.map(\.standardizedFileURL.path))
        var sessionsByPath: [String: [ZenWindowSession]] = [:]
        for session in sessions {
            let workspace = projectWorkspace(of: session)
            if paths.insert(workspace.standardizedFileURL.path).inserted {
                workspaces.append(workspace)
            }
            sessionsByPath[workspace.standardizedFileURL.path, default: []].append(session)
        }
        return workspaces.map { ($0, sessionsByPath[$0.standardizedFileURL.path] ?? []) }
    }

    /// The folder of the project `session` belongs to: that of the repository
    /// of its ZenCODE worktree, else its own.
    public func projectWorkspace(of session: ZenWindowSession) -> URL {
        let workspace = session.workspace.standardizedFileURL
        return worktreeProjects[workspace.path] ?? workspace
    }

    /// The name of the ZenCODE worktree of `session` when it is grouped under
    /// the repository of it; else `nil`.
    public func worktreeName(of session: ZenWindowSession) -> String? {
        let workspace = session.workspace.standardizedFileURL
        guard worktreeProjects[workspace.path] != nil else { return nil }
        return workspace.deletingLastPathComponent().lastPathComponent
    }

    /// The project of the ZenCODE worktree in `folder`: the listed one that is
    /// its repository, also through a symbolic link, else the repository;
    /// `nil` when `folder` is no such worktree, or its repository was renamed.
    private func project(ofWorktreeAt folder: URL) -> URL? {
        guard let repository = ZenAppRuntime.repository(ofWorktreeAt: folder) else { return nil }
        // A session loads and deletes saved sessions by the name of its own
        // folder, so a group never mixes two project names.
        let name = ProjectStorageKey.projectName(for: folder)
        guard ProjectStorageKey.projectName(for: repository) == name else { return nil }
        let path = ZenAppRuntime.workspacePath(repository)
        return runtime.projects.projects.first {
            ProjectStorageKey.projectName(for: $0) == name && ZenAppRuntime.workspacePath($0) == path
        } ?? repository
    }

    /// Asks the name of a worktree of the repository of `folder`, by default
    /// ``newSessionWorkspace``, for a new session in it (``worktreeRequest``).
    /// Nothing when there is no folder, when the window closes, and while it
    /// asks already.
    public func requestWorktreeSession(from folder: URL? = nil) {
        guard !isClosed, !isClosingWindow, !closeRequested, worktreeRequest == nil,
              let folder = folder ?? newSessionWorkspace else { return }
        worktreeRequest = ZenWorktreeSessionRequest(repository: folder)
    }

    /// The sessions of the window in `workspace`, in the order they opened.
    public func sessions(in workspace: URL) -> [ZenWindowSession] {
        let path = workspace.standardizedFileURL.path
        return sessions.filter { $0.workspace.standardizedFileURL.path == path }
    }

    /// The saved sessions of `workspace` (``ZenAppRuntime/savedSessions(in:)``).
    public func savedSessions(in workspace: URL) -> [ChatSavedSessionSummary] {
        runtime.savedSessions(in: workspace)
    }

    /// Records `workspace` as a project of the app, then selects the first
    /// session of the window there, opening one when there is none.
    public func addProject(_ workspace: URL) async {
        runtime.projects.record(workspace)
        if let session = sessions(in: workspace).first(where: { !$0.isClosed }) {
            select(session)
        } else {
            await openNewSession(in: workspace)
        }
    }

    /// Shows a folder that macOS handed to the app, as ``addProject(_:)``
    /// does. The folder of a ZenCODE worktree is tracked first, so the
    /// operator is asked what to do with it once its last session closed.
    public func openReceivedFolder(_ folder: URL) async {
        if let worktree = ZenAppRuntime.worktree(at: folder) {
            // While its closing is being decided the session does not open,
            // and the window shows why.
            runtime.trackMenuWorktree(worktree)
        }
        await addProject(folder)
    }

    /// Why the project of `workspace` cannot be removed now; `nil` when it
    /// can. It cannot while the window closes or opens a session, nor while a
    /// session of the window, or Live, works in that folder, or in one with
    /// the same project name that is not a project itself (a ZenCODE
    /// worktree), which uses the same files.
    public func projectRemovalBlock(_ workspace: URL) -> String? {
        guard !isClosed, !isClosingWindow, !closeRequested else { return "The window is closing" }
        guard !isOpeningSession else { return "Wait for the session to open before removing this project" }
        let path = workspace.standardizedFileURL.path
        let name = ProjectStorageKey.projectName(for: workspace)
        func uses(_ folder: URL) -> Bool {
            let used = folder.standardizedFileURL.path
            guard used != path else { return true }
            return ProjectStorageKey.projectName(for: folder) == name
                && !runtime.projects.projects.contains { $0.path == used }
        }
        if sessions.contains(where: { uses($0.workspace) }) {
            return "Close the sessions of this project and of its worktrees to remove it"
        }
        // Live works in the home folder, also while it starts or stops, when
        // it has no session.
        if runtime.live.isActive, uses(runtime.live.session?.workspace ?? UserHomeDirectory.current()) {
            return "Stop Live to remove this project: Live works in your home folder"
        }
        return nil
    }

    /// Whether the project of `workspace` can be removed now
    /// (``projectRemovalBlock(_:)``).
    public func canRemoveProject(_ workspace: URL) -> Bool {
        projectRemovalBlock(workspace) == nil
    }

    /// Removes the project of `workspace` (``ZenProjectRegistry/remove(_:)``);
    /// nothing when it cannot be removed now (``canRemoveProject(_:)``).
    public func removeProject(_ workspace: URL) {
        guard canRemoveProject(workspace) else { return }
        runtime.projects.remove(workspace)
    }

    // MARK: - Saved sessions

    /// Whether ``showSavedSession(named:in:)`` is admitted now: `false` only
    /// when it would load into the selected session and that one cannot manage
    /// sessions (``ZenWindowSession/canManageSessions``).
    public func canShowSavedSession(named name: String, in workspace: URL) -> Bool {
        guard case let .load(session) = savedSessionRoute(named: name, in: workspace) else { return true }
        return session.canManageSessions
    }

    /// Shows the saved session `name` of `workspace`. A session of the window,
    /// of a folder with the same project name, that shows it or is loading it
    /// comes first and is selected, one in that folder before the others. Else
    /// it loads into the selected session when that one is on screen, not Live,
    /// and belongs to that project (``projectWorkspace(of:)``), also from a
    /// worktree of it (``ZenWindowSession/loadSavedSession(named:)``), which
    /// shows, else into a new session opened there. A new session busy with its
    /// startup offer refuses the load, as any busy session does.
    public func showSavedSession(named name: String, in workspace: URL) {
        switch savedSessionRoute(named: name, in: workspace) {
        case let .select(session):
            select(session)
        case let .load(session):
            select(session)
            session.loadSavedSession(named: name)
        case .open:
            openSavedSession(named: name, in: workspace)
        }
    }

    /// What ``showSavedSession(named:in:)`` does.
    private enum SavedSessionRoute {
        case select(ZenWindowSession)
        case load(ZenWindowSession)
        case open
    }

    /// A saved session a new session is opening for. Saved sessions are kept
    /// by project name.
    private struct SavedSessionOpening: Hashable {
        let projectName: String
        let name: String
    }

    private func savedSessionRoute(named name: String, in workspace: URL) -> SavedSessionRoute {
        // The name first: few sessions pass it, so a row of the sidebar
        // standardizes the folders of those alone.
        func shows(_ session: ZenWindowSession) -> Bool {
            !session.isClosed
                && (session.loadingSavedSessionName ?? session.currentSavedSessionName) == name
                && ProjectStorageKey.projectName(for: session.workspace)
                    == ProjectStorageKey.projectName(for: workspace)
        }
        let path = workspace.standardizedFileURL.path
        let showing = sessions.filter { shows($0) }
        if let shown = showing.first(where: { $0.workspace.standardizedFileURL.path == path }) ?? showing.first {
            return .select(shown)
        }
        // Not into the selected session while Live hides it.
        if !isShowingLive, let selected = selectedSession, !selected.isClosed,
           projectWorkspace(of: selected).standardizedFileURL.path == path {
            return .load(selected)
        }
        return .open
    }

    /// Opens a new session of `workspace` and loads `name` into it; nothing
    /// while one is already opening for that saved session.
    private func openSavedSession(named name: String, in workspace: URL) {
        let opening = SavedSessionOpening(
            projectName: ProjectStorageKey.projectName(for: workspace),
            name: name
        )
        guard savedSessionOpenings.insert(opening).inserted else { return }
        Task { @MainActor in
            await openNewSession(in: workspace)?.loadSavedSession(named: name)
            savedSessionOpenings.remove(opening)
        }
    }

    // MARK: - Closing

    /// Closes `session` (``ZenWindowSession/close()``) and removes it from
    /// the window. When it was the selected one, the session after it is
    /// selected, else the one before it. Once no session is left the window
    /// asks to close (``closeRequested``); while Live is active it shows Live
    /// instead, and asks to close when Live stops. Nothing for a session that
    /// is not of this window.
    public func closeSession(_ session: ZenWindowSession) async {
        guard let index = sessions.firstIndex(where: { $0 === session }) else { return }
        session.closeRequestHandler = nil
        sessions.remove(at: index)
        if sessions.isEmpty {
            isClosingLastSession = true
            if runtime.live.isActive {
                showsLive = true
            }
        }
        if selectedSession === session {
            let next = index < sessions.count ? sessions[index] : sessions.last
            setSelection(next)
        }
        await session.close()
        // Other sessions are left: nothing to ask.
        guard sessions.isEmpty else { return }
        guard runtime.live.isActive else { return await requestCloseOnceEmpty() }
        // The wait for the end of Live runs on its own, so that this returns;
        // one at a time.
        guard liveEndWait == nil else { return }
        liveEndWait = Task {
            await requestCloseOnceEmpty()
            liveEndWait = nil
        }
    }

    /// Asks to close (``closeRequested``) when no session is left, once none
    /// is opening and Live is off; nothing when one joins the window first.
    private func requestCloseOnceEmpty() async {
        let live = runtime.live
        while sessions.isEmpty, !isClosed, !isClosingWindow, !closeRequested {
            if openingCount > 0 {
                await waitForOpenings()
            } else if live.isActive {
                for await isActive in Observations({ live.isActive }) where !isActive {
                    break
                }
            } else {
                closeRequested = true
            }
        }
    }

    package func beginSystemWindowClose() {
        isClosingWindow = true
        worktreeRequest = nil
    }

    /// The system window closes: closes every session of the window, also
    /// one still opening, stops Live, and returns once they all closed. It does
    /// not set ``closeRequested``. A second call does nothing.
    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        let closing = sessions
        if !sessions.isEmpty {
            sessions = []
        }
        setSelection(nil)
        showsLive = false
        for session in closing {
            session.closeRequestHandler = nil
        }
        // A close marks its session closed before it first suspends, and an
        // immediate task runs up to there at once: every session is marked
        // before Live stops and leaves the voice, which then goes to none of
        // them.
        let closings = closing.map { session in Task.immediate { await session.close() } }
        await runtime.live.stop()
        for closing in closings {
            await closing.value
        }
        // A session still opening closes as soon as it opens.
        if openingCount > 0 { await waitForOpenings() }
        runtime.evaluateMenuWorktreeClosures()
    }

    private func waitForOpenings() async {
        guard openingCount > 0 else { return }
        await withCheckedContinuation { openingsDidEnd.append($0) }
    }

    // MARK: - Private

    private func add(_ session: ZenWindowSession, selecting: Bool) {
        session.closeRequestHandler = { [weak self] session in
            Task { @MainActor [weak self] in
                await self?.closeSession(session)
            }
        }
        // Before the session shows, so that it is in its group from the start.
        worktreeProjects[session.workspace.standardizedFileURL.path] = project(ofWorktreeAt: session.workspace)
        sessions.append(session)
        if isClosingLastSession {
            isClosingLastSession = false
        }
        if selecting {
            setSelection(session)
        }
    }

    private func setSelection(_ session: ZenWindowSession?) {
        guard selectedSession !== session else { return }
        // A stop question belongs to the session on screen: it goes with it.
        selectedSession?.dismissStopQuestion()
        selectedSession = session
        selectionDidChange?(session)
    }

    private func beginOpening() {
        openingCount += 1
        // The view shows the progress, not the failure of an earlier opening.
        if openFailure != nil {
            openFailure = nil
        }
        if openFailureWorkspace != nil {
            openFailureWorkspace = nil
        }
        if !isOpeningSession {
            isOpeningSession = true
        }
    }

    private func endOpening() {
        openingCount -= 1
        guard openingCount == 0 else { return }
        if isOpeningSession {
            isOpeningSession = false
        }
        let waiting = openingsDidEnd
        openingsDidEnd = []
        for continuation in waiting {
            continuation.resume()
        }
    }

    // MARK: - Texts

    /// The text of a failure to open a session in a window that has none.
    nonisolated static func describe(_ error: any Error) -> String {
        if let hostError = error as? ChatSessionHostError {
            switch hostError {
            case .shutDown:
                return "ZenCODE is shutting down."
            default:
                return "Could not open a session: \(hostError)."
            }
        }
        if let localized = (error as? any LocalizedError)?.errorDescription {
            return localized
        }
        return error.localizedDescription
    }

    /// The row a failure to open a new session of the window shows; `folder`
    /// names the folder that did not open, `nil` when the row is in a session
    /// of it.
    nonisolated static func newSessionFailureText(for error: any Error, in folder: String?) -> String {
        let subject = folder.map { "a new session in \($0)" } ?? "a new session"
        if let hostError = error as? ChatSessionHostError {
            if case .shutDown = hostError {
                return ZenWindowSession.text(for: hostError)
            }
            return "ZenCODE: could not open \(subject): \(hostError)."
        }
        let detail = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
        return "ZenCODE: could not open \(subject): \(detail)"
    }
}
