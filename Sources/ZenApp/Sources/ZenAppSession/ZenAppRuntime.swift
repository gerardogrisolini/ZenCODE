//
//  ZenAppRuntime.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The composition root of the app: one per process. It owns the session
//  host, the host's runner, and the consent authorizer every session shares;
//  each session runs on a runner of its own that the host owns.
//

import Foundation
import Observation
import ToolCore
import ZenCODECore

/// The app's runtime, one per process: the `ChatSessionHost` over the host's
/// runner, one consent authorizer for every session (the host routes each
/// request to the slot that runs it), and the shell of the host.
/// Each session's slot runs on a runner of its own
/// (``ZenWindowSession/runner``), a sibling of the host's runner that the
/// host owns and shuts down, so a session changes its model, agent, thinking
/// level, tools, and skills while the other sessions work. `/models` and
/// `/think` change only their session: the app does not
/// persist the model selections (`persistsModelSelections: false`).
///
/// The access mode (``localExecAccessMode``, the terminal's Ctrl+G) is
/// app-wide: one toggle (``toggleLocalExecAccessMode()``) changes it on the
/// host's runner and on the runner of every session, and every open session
/// shows it. It is never persisted: each launch starts in the default mode.
///
/// Live voice (`/voice`) is app-wide too: one microphone, with one state
/// (``voiceState``) that every session shows. It follows the active session
/// (``activeVoiceWindowID``), the last one that the window showed
/// (``windowDidBecomeActive(_:)``) or that ran `/voice`, and runs while that
/// session's model is a live voice model; the other sessions get none of it.
/// While Live runs it stays on the Live session. It is never persisted: each
/// launch starts with live voice off.
///
/// The app has one window (``ZenWorkspaceWindow``), which hosts every session;
/// what the runtime calls a window is one session of it
/// (``ZenWindowSession``). The Live session (``live``) is not one of them: it
/// runs on a host of its own, so no other session has its tools, and shares
/// only the access mode and live voice with them.
@MainActor
@Observable
public final class ZenAppRuntime {
    /// The folder of the first session: the working directory of the launch
    /// configuration, or `nil` for a launch without a workspace.
    public let launchWorkspace: URL?
    /// The container of every session of the app.
    @ObservationIgnored public let sessionHost: ChatSessionHost
    /// What a shell shows about every session, kept current.
    public private(set) var shell: ChatShellSnapshot
    /// The projects the app knows, and their saved sessions.
    public let projects: ZenProjectRegistry
    /// The live models the app can talk with.
    public let liveModels: ZenLiveModels
    /// The Live session of the app.
    public let live: ZenLiveController
    /// What the `sessions.*` tools of Live do.
    @ObservationIgnored let liveTools = ZenLiveSessionTools()
    /// The container of the app's window, which registers itself; whoever
    /// opened the window owns it.
    @ObservationIgnored weak var workspaceWindow: ZenWorkspaceWindow?
    /// ``shutdown()`` ran.
    public internal(set) var isShutDown = false
    /// The app's access mode for `local.exec` and the destructive direct
    /// tools, as of the last toggle that finished, on the host's runner and
    /// on every session's: in
    /// ``AgentLocalExecAccessMode/fullAccess`` they run without asking for
    /// consent.
    public internal(set) var localExecAccessMode: AgentLocalExecAccessMode
    /// What voice mode does now, for every session: on, paused, speaking,
    /// starting. `isSpeaking` follows the controller's reports at once, ahead
    /// of the session's own state, so Esc can stop a spoken answer as soon as
    /// it starts; `isStarting` is `false` while one plays.
    public var voiceState: VoiceModeSessionState {
        voiceSessionState.presented(isSpeaking: isVoiceSpeaking)
    }
    /// The session voice mode follows: the last one that became active and
    /// that voice mode moved to; `nil` before any did, and once it closed
    /// with no other active session left.
    public private(set) var activeVoiceWindowID: UUID?
    /// How the worktree of a `--worktree` launch is closed before the app
    /// quits; `nil` without one. Its decision shuts this runtime down first.
    public private(set) var worktreeClosure: ZenWorktreeClosure?
    /// The state of voice mode, as the voice context last published it.
    var voiceSessionState = VoiceModeSessionState.off
    /// Whether the controller plays a spoken answer, as it last reported.
    var isVoiceSpeaking = false

    @ObservationIgnored let authorizer: ChatToolConsentAuthorizer
    @ObservationIgnored let openExternal: @Sendable (ChatOpenTarget) async throws -> Void
    /// The host's runner: the source of the access mode, which every session's
    /// runner follows (``ZenWindowSession/runner``, the sibling each slot
    /// runs its sessions on).
    @ObservationIgnored let runner: AgentCoreSessionRunner
    /// The open sessions, in the order they opened, without the Live one.
    var windows: [ZenWindowSession] = []
    @ObservationIgnored var workspaceOpenings: [String: Int] = [:]
    @ObservationIgnored var sessionsClosing = 0
    @ObservationIgnored var worktreeOperationsDidEnd: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var menuWorktrees: [String: AgentWorktree] = [:]
    var usedMenuWorktrees: Set<String> = []
    var menuWorktreeClosures: [ZenWorktreeClosure] = []
    var worktreePreparations = 0
    /// Opens the Worktree window: the shell installs the action when the
    /// app's window appears, and it works also once that one closed.
    @ObservationIgnored package var showWorktreeClosure: (@MainActor () -> Void)?
    @ObservationIgnored var shellObservation: Task<Void, Never>?
    /// The latest toggle of the access mode, or alignment of a window that
    /// opened; each one waits for the one before it, so they reach the
    /// runners in order.
    @ObservationIgnored var accessModeToggle: Task<Void, Never>?
    /// Voice mode, for every session.
    @ObservationIgnored let voice: ZenAppVoice
    /// `/cron` of every session, on the user's crontab: one for the app, as
    /// one for the terminal's process, so at most one `/cron run` runs at a
    /// time; its report goes to the session that started it.
    @ObservationIgnored let cronCommand = ChannelCronCommand()
    /// The sessions that became active, the most recent last.
    @ObservationIgnored private var voiceActivations: [UUID] = []
    /// The Live session voice mode stays on, from when Live gets it until it
    /// stops; `nil` otherwise.
    @ObservationIgnored private var liveVoiceID: UUID?
    @ObservationIgnored var voiceUpdateObservation: Task<Void, Never>?

    /// `true` once the provider-key migration ran in this process.
    private static var didMigrateProviderKeys = false

    /// `true` once the saved process settings were applied in this process.
    private static var didApplyRuntimeSettings = false

    /// Launches the runtime as `zen` does: migrates the provider keys once,
    /// applies the saved process settings (``AgentRuntimeSettingsApplication``),
    /// reads the persisted settings of the support directory
    /// (`AgentConfiguration(arguments: arguments)`), all off the main actor,
    /// then composes the runtime with the production backend, the optional
    /// features, and the operator's home folder.
    ///
    /// - Parameters:
    ///   - arguments: The executable name, then the configuration options (see
    ///     ``ZenAppLaunchArguments``): `--agent`, `--model`, `--skills`,
    ///     `--working-directory`, `--worktree`.
    ///   - openExternal: Opens a file or URL for `/open`.
    ///   - opensLaunchWorkspace: `false` for a launch without a workspace:
    ///     ``launchWorkspace`` is `nil`, so no session opens on its own.
    /// - Returns: The runtime, ``ZenAppLaunchFailure/invalidArguments(_:)``
    ///   when an argument is wrong (an unknown agent, a missing or invalid
    ///   value), or ``ZenAppLaunchFailure/notConfigured(_:)`` when the
    ///   configuration cannot be read.
    public static func launch(
        arguments: [String],
        openExternal: @escaping @Sendable (ChatOpenTarget) async throws -> Void,
        opensLaunchWorkspace: Bool = true
    ) async -> Result<ZenAppRuntime, ZenAppLaunchFailure> {
        let migratesProviderKeys = !didMigrateProviderKeys
        didMigrateProviderKeys = true
        let appliesRuntimeSettings = !didApplyRuntimeSettings
        didApplyRuntimeSettings = true
        let configuration: AgentConfiguration
        switch await readLaunchConfiguration(
            arguments: arguments,
            migratingProviderKeys: migratesProviderKeys,
            applyingRuntimeSettings: appliesRuntimeSettings
        ) {
        case let .success(launchConfiguration):
            configuration = launchConfiguration
        case let .failure(failure):
            if appliesRuntimeSettings {
                // Reapply only while no launch has succeeded: a retry after
                // `zen --setup` must read the saved settings.
                didApplyRuntimeSettings = false
            }
            return .failure(failure)
        }
        let runtime = await ZenAppRuntime(
            configuration: configuration,
            featureRuntime: SwiftFeatureRuntime(),
            userHomeDirectoryURL: UserHomeDirectory.current(),
            openExternal: openExternal,
            opensLaunchWorkspace: opensLaunchWorkspace
        )
        return .success(runtime)
    }

    /// The file work of ``launch(arguments:openExternal:opensLaunchWorkspace:)``,
    /// off the main actor: the provider-key migration when
    /// `migratingProviderKeys`, the saved process settings when
    /// `applyingRuntimeSettings` (after the migration, so they read the
    /// migrated files), then the launch configuration. An
    /// `AgentConfigurationError` is a wrong argument, not a missing setup: it is
    /// `.invalidArguments`; any other error is `.notConfigured`.
    @concurrent
    nonisolated static func readLaunchConfiguration(
        arguments: [String],
        migratingProviderKeys: Bool,
        applyingRuntimeSettings: Bool
    ) async -> Result<AgentConfiguration, ZenAppLaunchFailure> {
        if migratingProviderKeys {
            AgentProviderKeyMigration.migrateIfNeededReportingFailures()
        }
        if applyingRuntimeSettings {
            AgentRuntimeSettingsApplication.applyPersistedSettings()
        }
        do {
            return .success(try AgentConfiguration(arguments: arguments))
        } catch let error as AgentConfigurationError {
            return .failure(.invalidArguments(error.localizedDescription))
        } catch {
            return .failure(.notConfigured(
                "\(ZenAppLaunchFailure.notConfiguredMessage)\n\(error.localizedDescription)"
            ))
        }
    }

    /// Composes the runtime over `configuration`: the composition seam of
    /// ``launch(arguments:openExternal:opensLaunchWorkspace:)``, for tests and
    /// hosted configurations. Asynchronous because it reads the host's first
    /// shell snapshot and the known projects before returning.
    ///
    /// - Parameters:
    ///   - featureRuntime: The optional features; `nil` lists none (the runner
    ///     still gets a feature runtime of its own).
    ///   - userHomeDirectoryURL: The home folder the attachment picker starts
    ///     in; `nil` disables the picker.
    ///   - openExternal: Opens a file or URL for `/open`.
    ///   - opensLaunchWorkspace: Whether ``launchWorkspace`` is the working
    ///     directory of `configuration`; `false` leaves it `nil`.
    ///   - makeVoiceSession: A new voice mode, one for the app and one for each
    ///     start of Live; those with a controller of their own need no
    ///     microphone.
    public init(
        configuration: AgentConfiguration,
        featureRuntime: SwiftFeatureRuntime?,
        userHomeDirectoryURL: URL?,
        openExternal: @escaping @Sendable (ChatOpenTarget) async throws -> Void,
        opensLaunchWorkspace: Bool = true,
        makeVoiceSession: @escaping @Sendable () -> VoiceModeSession = { VoiceModeSession() }
    ) async {
        let authorizer = ChatToolConsentAuthorizer(host: ZenRefusingInteractionHost())
        let runner = ChatSessionRuntimeFactory.makeSessionRunner(
            toolAuthorizationHandler: { request in await authorizer.authorize(request) },
            featureRuntime: featureRuntime ?? SwiftFeatureRuntime(),
            backendFactory: ChatSessionRuntimeFactory.productionBackendFactory
        )
        // In the app `/models` and `/think` change only their session, never
        // the persisted selection the other sessions start from.
        let environment = ChatSessionEnvironment(
            configuration: configuration,
            featureRuntime: featureRuntime == nil ? nil : runner.swiftFeatureRuntime,
            userHomeDirectoryURL: userHomeDirectoryURL,
            persistsModelSelections: false
        )
        let sessionHost = ChatSessionHost(
            runner: runner,
            environment: environment,
            sleepAssertionReason: "ZenCODE app session active"
        )
        let shell = await sessionHost.shellSnapshot
        let accessMode = await runner.localExecAccessMode()
        let voice = await ZenAppVoice(makeSession: makeVoiceSession)
        let projects = ZenProjectRegistry(directoryURL: ZenProjectRegistry.defaultDirectoryURL)
        await projects.reload()
        self.projects = projects
        let liveModels = ZenLiveModels(environment: environment)
        self.liveModels = liveModels
        self.live = ZenLiveController(models: liveModels)
        self.launchWorkspace = opensLaunchWorkspace ? configuration.workingDirectory : nil
        self.sessionHost = sessionHost
        self.authorizer = authorizer
        self.openExternal = openExternal
        self.runner = runner
        self.shell = shell
        self.localExecAccessMode = accessMode
        self.voice = voice
        if let worktree = configuration.worktree {
            // Weak: the runtime owns the closure.
            self.worktreeClosure = ZenWorktreeClosure(
                worktree: worktree,
                shutdown: { [weak self] in await self?.shutdown() }
            )
        }
        live.runtime = self
        liveTools.runtime = self
        live.toolHandler = { [liveTools] call in try await liveTools.run(call) }
        observeShell()
        observeVoice()
        // In the background: the launch does not wait for the check.
        liveModels.refresh()
    }

    private func observeShell() {
        let sessionHost = sessionHost
        shellObservation = Task { [weak self] in
            let shells = await sessionHost.shellSnapshots()
            for await shell in shells {
                guard let self else { return }
                if self.shell != shell {
                    // The registry answers for a workspace that left the
                    // shell, so it reads what was saved there meanwhile.
                    let didLeave = self.shell.savedSessions.keys.contains {
                        shell.savedSessions[$0] == nil
                    }
                    self.shell = shell
                    if didLeave {
                        self.projects.refreshSavedSessions()
                    }
                }
            }
        }
    }

    /// Opens a session on `workspace`: a slot of the host of its own, ready
    /// for the first line. The session starts clean, as a first launch of the
    /// app on `workspace` would: from the defaults of that folder's project
    /// (its default agent, unless the launch asked for one), never from the
    /// selection of another session. `agent` and the model `modelID` replace
    /// those defaults, as `/agents` and `/models` would.
    public func openWindow(
        workspace: URL,
        agent: AgentProfile? = nil,
        modelID: String? = nil
    ) async throws -> ZenWindowSession {
        guard !isShutDown else { throw ChatSessionHostError.shutDown }
        let path = Self.workspacePath(workspace)
        guard canOpenWorkspace(at: path) else { throw MenuWorktreeError.closing }
        workspaceOpenings[path, default: 0] += 1
        defer {
            if workspaceOpenings[path] == 1 {
                workspaceOpenings.removeValue(forKey: path)
            } else {
                workspaceOpenings[path, default: 0] -= 1
            }
            worktreeOperationDidEnd()
            evaluateMenuWorktreeClosures()
        }
        let window = try await ZenWindowSession.open(
            runtime: self,
            workspace: workspace,
            agent: agent,
            modelID: modelID
        )
        guard !isShutDown else {
            await window.close()
            throw ChatSessionHostError.shutDown
        }
        windows.append(window)
        projects.record(workspace)
        usedMenuWorktrees.formUnion(menuWorktrees.keys.filter { Self.isInside(path, directory: $0) })
        // A toggle that finished while the window was opening, or still runs.
        alignLocalExecAccessMode(of: window)
        return window
    }

    /// The saved sessions of `workspace`, most recently saved first: from the
    /// shell while a session of the app runs there, or in a folder with the
    /// same project name (the store is kept by it), otherwise as the registry
    /// of projects last read them.
    public func savedSessions(in workspace: URL) -> [ChatSavedSessionSummary] {
        let path = workspace.standardizedFileURL.path
        // The same folder with or without a trailing slash is another key.
        if let match = shell.savedSessions.first(where: {
            $0.key.standardizedFileURL.path == path
        }) {
            return match.value
        }
        let name = ProjectStorageKey.projectName(for: workspace)
        if let match = shell.savedSessions.first(where: {
            ProjectStorageKey.projectName(for: $0.key) == name
        }) {
            return match.value
        }
        return projects.savedSessions(in: workspace)
    }

    func windowDidStartClosing() {
        sessionsClosing += 1
    }

    /// Forgets `window`. When voice mode followed it, it moves to the most
    /// recent active window left, or to none.
    func windowDidClose(_ window: ZenWindowSession) {
        sessionsClosing -= 1
        windows.removeAll { $0 === window }
        voice.sink.post(.windowClosed(window.voiceHost, fallbacks: voiceFallbacks(closing: window)))
        worktreeOperationDidEnd()
        evaluateMenuWorktreeClosures()
    }

    /// Every open session: the windows and, while it runs, the Live one.
    var openSessions: [ZenWindowSession] {
        windows + [live.session].compactMap(\.self)
    }

    // MARK: - Voice mode

    /// `window` came to the front: live voice follows it from now on, as
    /// the session it listens for. Live voice that runs for the previous
    /// session stops, and `window`'s model decides whether it starts again.
    /// The UI calls it whenever the app's window becomes the key one or shows
    /// another session; nothing happens for the session live voice follows
    /// already, for a closed one, and after ``shutdown()``. While Live runs
    /// live voice stays on it: the activation only tells where it goes back
    /// to. Returns at once; the switch runs in the order it was asked, after
    /// the voice work asked before it.
    public func windowDidBecomeActive(_ window: ZenWindowSession) {
        guard !isShutDown, !window.isClosed, openSessions.contains(where: { $0 === window }) else { return }
        noteVoiceActivation(of: window)
        guard liveVoiceID == nil || liveVoiceID == window.id else { return }
        voice.sink.post(.activate(window.voiceHost))
    }

    /// Runs `line`, a `/voice` line of `window`: the window becomes the one
    /// voice mode follows first, then the session runs the command. Returns
    /// once it ran. While Live runs, the line of another session changes
    /// nothing and says so.
    func runVoiceCommand(_ line: String, from window: ZenWindowSession) async {
        guard !isShutDown, !window.isClosed else { return }
        guard liveVoiceID == nil || liveVoiceID == window.id else {
            await window.appendLocal(.local(
                text: "Live is using the voice. Stop Live first to use /voice here.",
                isFailure: true
            ))
            return
        }
        noteVoiceActivation(of: window)
        await voice.sink.perform(.command(line, host: window.voiceHost))
    }

    /// Live started with `session`: voice mode follows it from now on.
    func liveSessionDidStart(_ session: ZenWindowSession) {
        noteVoiceActivation(of: session)
        liveVoiceID = session.id
        voice.sink.post(.liveDidStart(session.voiceHost))
    }

    /// Moves voice mode from `session`, the Live one, back to the most recent
    /// active session, and returns once it did: live voice that loses its
    /// session first would take it for a failure. Whether it runs there is
    /// decided in the voice context (``ZenAppVoice/liveWillEnd(_:fallbacks:)``).
    func liveSessionWillEnd(_ session: ZenWindowSession) async {
        // `perform` posts before it suspends: a session shown from here on
        // takes the voice after Live gave it back.
        liveVoiceID = nil
        await voice.sink.perform(.liveWillEnd(session.voiceHost, fallbacks: voiceFallbacks(closing: session)))
    }

    /// Forgets the activations of `window`, which closes; the active sessions
    /// left, the most recent first.
    private func voiceFallbacks(closing window: ZenWindowSession) -> [ZenWindowVoiceHost] {
        voiceActivations.removeAll { $0 == window.id }
        let open = openSessions.filter { !$0.isClosed }
        return voiceActivations.reversed().compactMap { id in open.first { $0.id == id }?.voiceHost }
    }

    private func noteVoiceActivation(of window: ZenWindowSession) {
        voiceActivations.removeAll { $0 == window.id }
        voiceActivations.append(window.id)
    }

    /// Follows what the voice context reports.
    private func observeVoice() {
        let updates = voice.sink.updates
        voiceUpdateObservation = Task { [weak self] in
            for await update in updates {
                guard let self else { return }
                switch update {
                case let .speaking(isSpeaking):
                    if self.isVoiceSpeaking != isSpeaking {
                        self.isVoiceSpeaking = isSpeaking
                    }
                case let .mode(state, windowID):
                    if self.voiceSessionState != state {
                        self.voiceSessionState = state
                    }
                    if self.activeVoiceWindowID != windowID {
                        self.activeVoiceWindowID = windowID
                    }
                }
            }
        }
    }
}

extension VoiceModeSessionState {
    /// The state the app shows: this one, from the session's stream, with
    /// what the controller reports about a spoken answer applied. It starts from a
    /// copy, so every field the app does not present itself is kept: a state
    /// rebuilt field by field loses what a later version of the runtime adds.
    func presented(isSpeaking: Bool) -> VoiceModeSessionState {
        var presented = self
        let speaking = isOn && isSpeaking
        presented.isSpeaking = speaking
        presented.isStarting = isStarting && !speaking
        return presented
    }
}
