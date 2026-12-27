//
//  ZenAppLauncher.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Owns the runtime of the app and the life of its window: launches the
//  runtime once, publishes its state to the window, opens there the folders
//  macOS hands to the app, and shuts the runtime down when the app quits.
//

import AppKit
import Foundation
import Observation
import ZenAppSession
import ZenCODECore

/// The state of the app's runtime, observed by the app's window, which
/// ``windowLifetime`` follows, and by the Worktree window.
@MainActor
@Observable
final class ZenAppLauncher {
    /// Where the launch is.
    enum Phase {
        /// ``ZenAppRuntime/launch(arguments:openExternal:opensLaunchWorkspace:)``
        /// runs.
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
        /// ``start()`` did not run.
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

    /// The life of the app's window: the open one, or the last one once it
    /// closed. The app stays alive without its window while a worktree waits
    /// to be closed, and a window that opens again gets a new life
    /// (``windowDidAppear(runtime:)``).
    private(set) var windowLifetime = ZenWindowLifetime()
    /// Opens the app's window, or brings it forward when it is open. The menu
    /// commands install it (``ZenMenuCommands``), so it works also before the
    /// window appears and once it closed.
    @ObservationIgnored var showWindow: (@MainActor () -> Void)?
    /// The folders macOS handed to the app that did not open yet.
    @ObservationIgnored private var receivedFolders: [URL] = []
    /// Opens ``receivedFolders``, one after the other.
    @ObservationIgnored private var folderTask: Task<Void, Never>?

    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var launchTask: Task<Void, Never>?
    @ObservationIgnored private var shutdownTask: Task<Void, Never>?

    init() {}

    /// Launches the runtime with the options of the command line (the ones
    /// `zen --ui` forwards); later calls do nothing. Opened from its bundle
    /// without `--working-directory`
    /// (``ZenAppLaunchArguments/launchesWithoutWorkspace(configurationArguments:isApplicationBundle:)``),
    /// the app shows its projects and opens no session: the runtime launches
    /// on the projects directory of the support directory.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        let launchArguments = Self.launchArguments(from: CommandLine.arguments)
        if case let .success(arguments) = launchArguments,
           ZenAppLaunchArguments.launchesWithoutWorkspace(
               configurationArguments: arguments,
               isApplicationBundle: ZenAppLaunchArguments.isApplicationBundle(Bundle.main.bundleURL)
           ) {
            let directory = ZenProjectRegistry.defaultDirectoryURL
            // A failure does not stop the launch, which reports its own.
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            launch(.success(Self.arguments(arguments, workspace: directory)), opensLaunchWorkspace: false)
            return
        }
        launch(launchArguments)
    }

    /// The arguments of a launch without a workspace: `arguments` without
    /// their `--worktree`, with `folder` as their `--working-directory`.
    static func arguments(_ arguments: [String], workspace folder: URL) -> [String] {
        var result = Array(arguments.prefix(1))
        // The arguments are the executable name, then option and value pairs.
        for index in stride(from: 1, to: arguments.count, by: 2) where arguments[index] != "--worktree" {
            result += arguments[index...].prefix(2)
        }
        return result + ["--working-directory", folder.standardizedFileURL.path]
    }

    /// Launches the runtime with `launchArguments`, or fails with their
    /// failure.
    private func launch(
        _ launchArguments: Result<[String], ZenAppLaunchFailure>,
        opensLaunchWorkspace: Bool = true
    ) {
        launchTask = Task { [weak self] in
            let result: Result<ZenAppRuntime, ZenAppLaunchFailure>
            switch launchArguments {
            case let .success(arguments):
                result = await ZenAppRuntime.launch(
                    arguments: arguments,
                    openExternal: { target in try await ZenExternalOpener.open(target) },
                    opensLaunchWorkspace: opensLaunchWorkspace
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

    // MARK: - Window

    /// The app's window shows `runtime`: it opens its first session on the
    /// launch workspace, if any, and the folders received meanwhile. A window
    /// that closed and opens again starts as a new one, without a session of
    /// its own accord. Nothing more happens when the same window appears again.
    func windowDidAppear(runtime: ZenAppRuntime) {
        let isReopened = windowLifetime.isWindowClosed
        if isReopened {
            windowLifetime = ZenWindowLifetime()
        }
        windowLifetime.open(
            runtime: runtime,
            workspace: isReopened ? nil : runtime.launchWorkspace?.standardizedFileURL
        )
        windowLifetime.onWindowWillClose = { [weak self] in
            // They were for this window: none opens when it is opened again.
            self?.receivedFolders = []
            // Asks how to close the worktree of a `--worktree` launch, if it
            // is still to close. From here: the view of the closing window is
            // being torn down, so its own `.onChange` may never run.
            runtime.requestLaunchWorktreeClosure()
        }
        openReceivedFolders()
    }

    /// Opens the folders macOS hands to the app (`zen --ui` while the app is
    /// open) in the app's window, which comes forward, out of the Dock when it
    /// is minimized, and opens again when it was closed. They wait for the
    /// runtime and the window. Anything that is not an existing folder is
    /// ignored, and nothing happens while the app quits.
    func open(_ urls: [URL]) {
        let folders = urls.filter(Self.isFolder)
        guard !folders.isEmpty, !isQuitting else { return }
        receivedFolders += folders.map(\.standardizedFileURL)
        NSApp.activate()
        if !windowLifetime.bringToFront() {
            showWindow?()
        }
        openReceivedFolders()
    }

    /// macOS started the app with a folder: SwiftUI, which takes no folder,
    /// then presents no window by itself.
    func showWindowForReceivedFolders() {
        guard !receivedFolders.isEmpty else { return }
        showWindow?()
    }

    /// Opens the received folders in order, once the runtime is up and the
    /// window is there.
    private func openReceivedFolders() {
        guard folderTask == nil, !receivedFolders.isEmpty else { return }
        folderTask = Task {
            while !isQuitting, !receivedFolders.isEmpty,
                  !windowLifetime.isWindowClosed, let window = windowLifetime.workspaceWindow {
                // The first session may be of the folder received, as when
                // macOS starts the app with it.
                await windowLifetime.waitForFirstSession()
                guard !isQuitting, !window.isClosingWindow else { continue }
                await window.openReceivedFolder(receivedFolders.removeFirst())
            }
            folderTask = nil
        }
    }

    /// The app quits, or the worktree of its launch is being closed, which
    /// ends in quitting.
    private var isQuitting: Bool {
        shutdownTask != nil || readyRuntime?.isShutDown == true || readyRuntime?.worktreeClosure?.isRunning == true
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return url.isFileURL
            && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    // MARK: - Quitting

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

/// Opens the files and URLs of `/open` with the workspace of the system.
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
}
