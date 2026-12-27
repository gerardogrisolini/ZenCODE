//
//  ZenAppWorkspaceLauncher.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 27/12/26.
//

#if os(macOS)
import AppKit
import Darwin
import Foundation

/// Opens `ZenCODE.app` through LaunchServices, which never runs two instances
/// of it (`LSMultipleInstancesProhibited`): `launch` starts the app when it is
/// not running, `open` gives a workspace to the running one. The app never
/// belongs to the terminal, so it outlives it.
enum ZenAppWorkspaceLauncher {
    /// Whether an app with `bundleIdentifier` runs in this login session. An
    /// app started from its bare executable has no identifier, so it does not
    /// count.
    static func isRunning(
        bundleIdentifier: String = ZenAppInstallation.applicationBundleIdentifier
    ) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    /// Starts `bundle` with `arguments` and the environment of `zen`, then
    /// watches it as `ZenAppProcessLauncher.launch` does. The app writes its
    /// standard output and error to `logFile` itself: LaunchServices cannot
    /// redirect them.
    ///
    /// - Throws: `LaunchError.startFailed` when it cannot be started, and
    ///   `LaunchError.exitedRightAfterStarting` (with the end of the log) when
    ///   it exits while it is watched.
    static func launch(bundle: URL, arguments: [String], logFile: URL) async throws {
        try ZenAppProcessLauncher.prepareLogFile(logFile, application: bundle)
        let configuration = openConfiguration()
        configuration.arguments = arguments
        let pid: pid_t
        do {
            pid = try await NSWorkspace.shared
                .openApplication(at: bundle, configuration: configuration)
                .processIdentifier
        } catch {
            throw ZenAppProcessLauncher.LaunchError.startFailed(
                path: bundle.path,
                reason: error.localizedDescription
            )
        }
        try await ZenAppProcessLauncher.watchStartup(logFile: logFile) {
            // The app is a child of launchd, so there is no status to wait
            // for. It has no process identifier once it has exited.
            let hasExited = pid <= 0 || (kill(pid, 0) != 0 && errno == ESRCH)
            return hasExited ? "exit status not available" : nil
        }
    }

    /// Opens `workspace` in the running app of `bundle` and brings it to the
    /// front.
    static func open(workspace: URL, bundle: URL) async throws {
        func failure(_ reason: String) -> ZenAppProcessLauncher.LaunchError {
            .openFailed(workspace: workspace.path, reason: reason)
        }
        // LaunchServices would report the app as the missing item.
        guard FileManager.default.fileExists(atPath: workspace.path) else {
            throw failure("the folder does not exist")
        }
        do {
            _ = try await NSWorkspace.shared.open(
                [workspace],
                withApplicationAt: bundle,
                configuration: openConfiguration()
            )
        } catch {
            throw failure(error.localizedDescription)
        }
    }

    /// Errors are reported by `zen`, not in a dialog. The environment can hold
    /// API keys: it is passed here only, never as arguments of a process,
    /// which every user can read.
    private static func openConfiguration() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.promptsUserIfNeeded = false
        configuration.environment = applicationEnvironment(ProcessInfo.processInfo.environment)
        return configuration
    }

    /// `environment` without the variables that tell the system which app or
    /// service a process belongs to: those of the terminal are not the app's.
    static func applicationEnvironment(_ environment: [String: String]) -> [String: String] {
        environment.filter { key, _ in key != "__CFBundleIdentifier" && !key.hasPrefix("XPC_") }
    }
}
#endif
