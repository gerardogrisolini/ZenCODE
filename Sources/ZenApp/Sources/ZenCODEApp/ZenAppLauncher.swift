//
//  ZenAppLauncher.swift
//  ZenApp
//
//  Owns the runtime of the app: launches it once, publishes its state to the
//  windows, and shuts it down when the app quits.
//

import AppKit
import Foundation
import Observation
import ZenAppSession
import ZenCODECore

/// The state of the app's runtime, observed by every window.
@MainActor
@Observable
final class ZenAppLauncher {
    /// Where the launch is.
    enum Phase {
        /// The app was opened from its bundle without a workspace: the window
        /// asks for the folder (``chooseWorkspace()``), and the runtime
        /// launches on the folder chosen.
        case choosingWorkspace
        /// ``ZenAppRuntime/launch(arguments:openExternal:openSystemLogViewer:)`` runs.
        case launching
        /// The runtime is up.
        case ready(ZenAppRuntime)
        /// The runtime could not start: why, as the window shows it.
        case failed(ZenAppLaunchFailure)
    }

    /// What ``ZenAppDelegate/applicationShouldTerminate(_:)`` does.
    enum TerminationStep: Equatable {
        /// Nothing to shut down.
        case terminateNow
        /// Shut the runtime down (or wait for the launch), then quit.
        case shutDownFirst
        /// A shutdown already runs: the request is cancelled. The gate of the
        /// first request answers that one; after a worktree decision, the
        /// Worktree window quits when the closing ends.
        case alreadyShuttingDown
        /// The worktree of a `--worktree` launch waits for the operator's
        /// choice: the Worktree window asks it, and the request is
        /// cancelled; the choice quits the app.
        case askWorktreeClosure
    }

    /// Where the closing of the worktree is, as
    /// ``terminationStep(isShuttingDown:launch:worktreeClosure:)`` reads it.
    enum WorktreeClosureState: Equatable {
        /// No worktree to close, or its closing finished.
        case none
        /// The operator has not chosen how to close it.
        case pending
        /// The chosen action runs; the Worktree window quits when it ends.
        case running
    }

    /// Where the launch is, as
    /// ``terminationStep(isShuttingDown:launch:worktreeClosure:)`` reads it.
    enum LaunchState: Equatable {
        /// ``start()`` did not run, or the workspace folder is not chosen yet.
        case notStarted
        /// The launch runs.
        case launching
        /// The runtime is up; `isShutDown` once it shut down.
        case ready(isShutDown: Bool)
        /// The launch failed: there is no runtime.
        case failed
    }

    /// The executable name the configuration is read for, as `zen` does.
    static let executableName = "ZenCODE"

    /// The longest a quit waits for the shutdown: the app quits when the
    /// shutdown ends or when this much time passed, whichever comes first.
    static let terminationTimeout: Duration = .seconds(5)

    private(set) var phase: Phase = .launching

    /// The runtime, once it is up.
    var readyRuntime: ZenAppRuntime? {
        if case let .ready(runtime) = phase { runtime } else { nil }
    }

    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var launchTask: Task<Void, Never>?
    @ObservationIgnored private var shutdownTask: Task<Void, Never>?
    /// The configuration arguments that wait for the workspace folder.
    @ObservationIgnored private var argumentsWithoutWorkspace: [String]?
    /// The panel that asks for the workspace folder, while it is open.
    @ObservationIgnored private var workspacePanel: NSOpenPanel?

    init() {}

    /// Launches the runtime with the options of the command line (the ones
    /// `zen --ui` forwards); later calls do nothing. Opened from its bundle
    /// without `--working-directory`, the app asks for the workspace folder
    /// first (``ZenAppLaunchArguments/asksForWorkspace(configurationArguments:isApplicationBundle:)``):
    /// the window shows the choice and opens the panel.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        let launchArguments = Self.launchArguments(from: CommandLine.arguments)
        if case let .success(arguments) = launchArguments,
           ZenAppLaunchArguments.asksForWorkspace(
               configurationArguments: arguments,
               isApplicationBundle: ZenAppLaunchArguments.isApplicationBundle(Bundle.main.bundleURL)
           ) {
            argumentsWithoutWorkspace = arguments
            phase = .choosingWorkspace
            return
        }
        launch(launchArguments)
    }

    /// Asks for the workspace folder in a panel, or brings forward the panel
    /// already open, while the phase is ``Phase/choosingWorkspace``. The
    /// folder chosen is the workspace of the launch; a cancel leaves the
    /// window on the choice, to choose again or quit.
    func chooseWorkspace() {
        guard case .choosingWorkspace = phase, let arguments = argumentsWithoutWorkspace else { return }
        if let workspacePanel {
            workspacePanel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Open"
        panel.message = "Choose the workspace folder of ZenCODE."
        workspacePanel = panel
        Task { [weak self] in
            let response = await panel.begin()
            guard let self else { return }
            self.workspacePanel = nil
            guard response == .OK, let folder = panel.url, case .choosingWorkspace = self.phase else {
                return
            }
            self.argumentsWithoutWorkspace = nil
            self.phase = .launching
            self.launch(.success(Self.arguments(arguments, workspace: folder)))
        }
    }

    /// `arguments` with the workspace `folder` as their last
    /// `--working-directory`.
    static func arguments(_ arguments: [String], workspace folder: URL) -> [String] {
        arguments + ["--working-directory", folder.standardizedFileURL.path]
    }

    /// Launches the runtime with `launchArguments`, or fails with their
    /// failure.
    private func launch(_ launchArguments: Result<[String], ZenAppLaunchFailure>) {
        launchTask = Task { [weak self] in
            let result: Result<ZenAppRuntime, ZenAppLaunchFailure>
            switch launchArguments {
            case let .success(arguments):
                result = await ZenAppRuntime.launch(
                    arguments: arguments,
                    openExternal: { target in try await ZenExternalOpener.open(target) },
                    openSystemLogViewer: { try await ZenExternalOpener.openSystemLogViewer() }
                )
            case let .failure(failure):
                result = .failure(failure)
            }
            guard let self else { return }
            switch result {
            case let .success(runtime):
                self.phase = .ready(runtime)
            case let .failure(failure):
                self.phase = .failed(failure)
            }
        }
    }

    /// The configuration arguments of `processArguments`
    /// (``ZenAppLaunchArguments``), or the failure the window shows when one
    /// of them has no value.
    static func launchArguments(from processArguments: [String]) -> Result<[String], ZenAppLaunchFailure> {
        do {
            return .success(try ZenAppLaunchArguments.configurationArguments(
                from: processArguments,
                executableName: executableName
            ))
        } catch {
            return .failure(.invalidArguments(error.localizedDescription))
        }
    }

    /// Decides how a quit request proceeds.
    func terminationStep() -> TerminationStep {
        if readyRuntime?.hasMenuWorktreeDialog == true { return .alreadyShuttingDown }
        return Self.terminationStep(
            isShuttingDown: shutdownTask != nil,
            launch: launchState,
            worktreeClosure: worktreeClosureState
        )
    }

    /// Where the closing of the worktree is now.
    var worktreeClosureState: WorktreeClosureState {
        guard let closure = readyRuntime?.worktreeClosure else { return .none }
        switch closure.phase {
        case .choosing:
            return .pending
        case .running:
            return .running
        case .finished:
            return .none
        }
    }

    /// Where the launch is now.
    var launchState: LaunchState {
        switch phase {
        case .choosingWorkspace:
            .notStarted
        case .launching:
            launchTask == nil ? .notStarted : .launching
        case let .ready(runtime):
            .ready(isShutDown: runtime.isShutDown)
        case .failed:
            .failed
        }
    }

    /// How a quit request proceeds: a worktree still to close is asked
    /// first, and one whose closing runs cancels the request (its window
    /// quits when it ends); otherwise a shutdown already running answers it,
    /// a launch in progress or a runtime that is up is shut down first, and
    /// anything else quits at once.
    static func terminationStep(
        isShuttingDown: Bool,
        launch: LaunchState,
        worktreeClosure: WorktreeClosureState
    ) -> TerminationStep {
        switch worktreeClosure {
        case .pending:
            return .askWorktreeClosure
        case .running:
            return .alreadyShuttingDown
        case .none:
            break
        }
        if isShuttingDown {
            return .alreadyShuttingDown
        }
        switch launch {
        case .notStarted, .failed:
            return .terminateNow
        case .launching:
            return .shutDownFirst
        case let .ready(isShutDown):
            return isShutDown ? .terminateNow : .shutDownFirst
        }
    }

    /// Waits for a launch in progress, then shuts the runtime down. Every
    /// call waits for the same shutdown.
    func shutdown() async {
        if let shutdownTask {
            await shutdownTask.value
            return
        }
        let launchTask = launchTask
        let task = Task { [weak self] in
            await launchTask?.value
            guard let self, case let .ready(runtime) = self.phase else { return }
            await runtime.shutdown()
        }
        shutdownTask = task
        await task.value
    }
}

/// Opens the files and URLs of `/open`, and the log viewer of `/tools logs`,
/// with the workspace of the system.
enum ZenExternalOpener {
    /// Why a target could not be opened.
    enum OpenError: LocalizedError, Equatable {
        case invalidURL(String)
        case openFailed(String)

        var errorDescription: String? {
            switch self {
            case let .invalidURL(target):
                "Not a valid URL: \(target)"
            case let .openFailed(target):
                "Could not open \(target)"
            }
        }
    }

    /// The URL of `target`: a file URL for a file, the parsed URL (with a
    /// scheme) for a URL. A kind this version does not know is not opened.
    static func url(for target: ChatOpenTarget) throws -> URL {
        switch target.kind {
        case .file:
            return URL(filePath: target.target)
        case .url:
            guard let url = URL(string: target.target), url.scheme != nil else {
                throw OpenError.invalidURL(target.target)
            }
            return url
        @unknown default:
            throw OpenError.openFailed(target.target)
        }
    }

    /// Opens `target` with its default application.
    @MainActor
    static func open(_ target: ChatOpenTarget) throws {
        let url = try url(for: target)
        guard NSWorkspace.shared.open(url) else {
            throw OpenError.openFailed(target.target)
        }
    }

    /// Opens Console.app, the system log viewer of `/tools logs`, by its
    /// bundle identifier; a launch the system refuses is thrown as it is.
    @MainActor
    static func openSystemLogViewer() async throws {
        let bundleIdentifier = "com.apple.Console"
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            throw OpenError.openFailed("Console (\(bundleIdentifier))")
        }
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
