//
//  ZenAppLaunchCommand.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  `zen --ui` (macOS only): validates the options forwarded to the ZenCODE
//  app, builds and installs the app when the running `zen` is new to it (and
//  keeps `ZenCODE.app` in `/Applications` up to date), and opens it, or the
//  workspace in the app already open; the terminal returns at once. The machine
//  work (configuration, `swift`, `codesign`, LaunchServices, the spawn) is
//  injected through `Tools`, so tests never run `swift build`, never touch
//  `/Applications` nor start an app.
//

#if os(macOS)
import Darwin
import Foundation
import ToolCore

package enum ZenAppLaunchCommand {
    /// The option that opens the app.
    package static let option = "--ui"

    /// The options the app accepts, each followed by its value. Keep in sync
    /// with `ZenAppLaunchArguments.forwardedOptions` of the app package
    /// (`Sources/ZenApp/Sources/ZenAppSession/ZenAppLaunchArguments.swift`),
    /// which reads them from the app's command line.
    static let forwardedOptions: Set<String> = [
        "--agent", "--model", "--skills", "--working-directory", "--worktree"
    ]

    /// The forwarded options that only the start of the app applies: an app
    /// already open keeps its agent, model and skills.
    static let startOptions = ["--agent", "--model", "--skills"]

    /// Options of the other modes, refused with `--ui`.
    static let conflictingOptions: Set<String> = [
        "-p", "--prompt", "-f", "--jsonl", "--acp", "--tui", "--telegram", "--session-link",
        "--max-tool-rounds", "--max-output-tokens"
    ]

    /// Whether `arguments` (with the executable at index 0) ask for the app.
    package static func isRequested(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains(option)
    }

    /// The arguments forwarded to the app: every `--agent`, `--model`,
    /// `--skills`, `--working-directory` and `--worktree` with its value, in
    /// order, without the executable and without `--ui` (which may be
    /// repeated).
    ///
    /// - Throws: `AgentConfigurationError.missingValue` for a forwarded option
    ///   without a value, `.conflictingOptions("--ui", option)` for an option of
    ///   another mode, `.unknownArgument` for anything else, and whatever
    ///   `AgentConfiguration.validateArguments` reports for what is kept.
    package static func forwardedArguments(from arguments: [String]) throws -> [String] {
        var kept: [String] = []
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            if argument == option {
                index += 1
            } else if forwardedOptions.contains(argument) {
                guard index + 1 < arguments.count else {
                    throw AgentConfigurationError.missingValue(argument)
                }
                kept.append(argument)
                kept.append(arguments[index + 1])
                index += 2
            } else if conflictingOptions.contains(argument) {
                throw AgentConfigurationError.conflictingOptions(option, argument)
            } else {
                throw AgentConfigurationError.unknownArgument(argument)
            }
        }
        try AgentConfiguration.validateArguments(["zen"] + kept)
        return kept
    }

    /// Opens the app with `forwardedArguments` and returns the exit status of
    /// `zen`: 0 once the app runs, 1 after printing `ZenCODE: <message>` on
    /// standard error:
    ///
    /// 1. prepares the worktree of `--worktree NAME`, if any
    ///    (`AgentWorktreeManager.rewritingArguments`): its directory becomes
    ///    the last `--working-directory`, so it is the workspace;
    /// 2. reads the configuration as the app will (the persisted settings), so
    ///    an unknown agent is reported here and the workspace is known;
    /// 3. builds and installs the app, and renews `ZenCODE.app` in
    ///    `/Applications`, when needed (`preparedApp`);
    /// 4. starts `ZenCODE.app` with `appArguments` (the forwarded options and
    ///    the workspace), or opens the workspace in it when it already runs:
    ///    the app is one instance. Without a usable `ZenCODE.app`, it starts
    ///    the installed executable, each time as another instance;
    /// 5. prints `Started the ZenCODE app in <workspace>.`, or what
    ///    `alreadyOpenMessage` says.
    ///
    /// Steps 3 and 4 hold the install lock, so two runs started together do
    /// not both find the app closed, and neither opens a bundle that the other
    /// is replacing.
    package static func run(forwardedArguments: [String]) async -> Int32 {
        let tools = Tools.live
        do {
            let arguments = try await AgentWorktreeManager.rewritingArguments(
                ["zen"] + forwardedArguments,
                environment: ProcessInfo.processInfo.environment
            )
            let forwardedArguments = Array(arguments.dropFirst())
            let configuration = try tools.configuration(arguments)
            let layout = ZenAppInstallation.Layout(supportDirectory: tools.supportDirectory())
            let workspace = PathPresentation.abbreviatedHome(
                configuration.workingDirectory.path,
                homeDirectory: tools.homeDirectory()
            )

            let lock = try await ZenAppInstallation.acquireInstallLock(layout: layout)
            defer { ZenAppInstallation.releaseInstallLock(lock) }
            let app = try await preparedApp(tools: tools, layout: layout)
            if let bundle = app.bundle, tools.appIsRunning() {
                try await tools.openWorkspace(configuration.workingDirectory, bundle)
                tools.writeOutput(
                    alreadyOpenMessage(
                        workspace: workspace,
                        forwardedArguments: forwardedArguments,
                        appWasUpdated: app.wasUpdated
                    )
                )
                return 0
            }
            let startArguments = appArguments(
                forwardedArguments: forwardedArguments,
                workspace: configuration.workingDirectory
            )
            if let bundle = app.bundle {
                try await tools.launchBundle(bundle, startArguments, layout.logFile)
            } else {
                _ = try await tools.launch(layout.installedExecutable, startArguments, layout.logFile)
            }
            tools.writeOutput("Started the ZenCODE app in \(workspace).\n")
            return 0
        } catch {
            tools.writeError("ZenCODE: \(error.localizedDescription)\n")
            return 1
        }
    }

    /// What `zen` prints after opening `workspace` in the running app: the
    /// options that only a start applies (`startOptions`), when some were
    /// given, and that the open app is the previous build when this run
    /// updated it.
    static func alreadyOpenMessage(
        workspace: String,
        forwardedArguments: [String],
        appWasUpdated: Bool
    ) -> String {
        var message = "The ZenCODE app is already open: opened \(workspace) in it.\n"
        let given = stride(from: 0, to: forwardedArguments.count, by: 2).map { forwardedArguments[$0] }
        let ignored = startOptions.filter(given.contains)
        if let last = ignored.last {
            message += ignored.count == 1
                ? "\(last) was not applied: it takes effect when the app starts.\n"
                : "\(ignored.dropLast().joined(separator: ", ")) and \(last) were not applied: "
                    + "they take effect when the app starts.\n"
        }
        if appWasUpdated {
            message += "The open app is the previous build: quit it and open it again to use the new one.\n"
        }
        return message
    }

    /// The arguments the app starts with: `forwardedArguments` (option and
    /// value pairs) without any `--working-directory`, followed by
    /// `--working-directory <workspace>`. The app then opens the workspace that
    /// `zen` resolved and prints: LaunchServices starts it in `/`, where a
    /// relative path, or none, would mean another folder.
    static func appArguments(forwardedArguments: [String], workspace: URL) -> [String] {
        stride(from: 0, to: forwardedArguments.count, by: 2)
            .map { forwardedArguments[$0..<min($0 + 2, forwardedArguments.count)] }
            .filter { $0.first != "--working-directory" }
            .flatMap { $0 } + ["--working-directory", workspace.path]
    }

    /// The app ready to open.
    struct PreparedApp: Equatable {
        /// `ZenCODE.app`, a copy of the installed app; `nil` when it cannot be
        /// used, and the installed executable is started instead.
        var bundle: URL?
        /// Whether this run built the app or replaced a `ZenCODE.app` of an
        /// earlier build: an app that is open is then the previous one.
        var wasUpdated: Bool
    }

    /// Builds and installs the app when the installed one does not match the
    /// running `zen` (`ZenAppInstallation.decision`), then renews `ZenCODE.app`
    /// when it is not a copy of the installed app. Only under the install
    /// lock: a run that waited for another one building the same app finds it
    /// installed, and the leftovers of an interrupted install are removed
    /// first.
    static func preparedApp(
        tools: Tools,
        layout: ZenAppInstallation.Layout
    ) async throws -> PreparedApp {
        let sourcePackage = try tools.sourcePackage()
        let stamp = try ZenAppInstallation.BuildStamp.current(
            zenExecutable: try tools.zenExecutable(),
            sourcePackage: sourcePackage
        )
        ZenAppInstallation.removeInstallLeftovers(layout: layout)
        let builds = ZenAppInstallation.decision(layout: layout, currentStamp: stamp) == .build
        if builds {
            tools.writeOutput(
                "Building the ZenCODE app (first use or after a ZenCODE update, this can take a few minutes)…\n"
            )
            let binDirectory = try await build(sourcePackage: sourcePackage, layout: layout, tools: tools)
            try ZenAppInstallation.install(
                binDirectory: binDirectory,
                stamp: stamp,
                layout: layout
            )
            tools.writeOutput("Installed the ZenCODE app in \(layout.currentDirectory.path).\n")
        }

        guard let applications = tools.applicationsDirectory() else {
            if builds {
                tools.writeOutput(
                    "ZenCODE.app was not added to /Applications: \(AppStorageDirectory.supportDirectoryEnvironmentKey) "
                        + "selects a support directory other than ~/.zencode.\n"
                )
            }
            return PreparedApp(bundle: nil, wasUpdated: builds)
        }
        let bundle = applications.appendingPathComponent(
            ZenAppInstallation.applicationBundleName,
            isDirectory: true
        )
        if !builds, ZenAppInstallation.isApplicationBundle(at: bundle, of: stamp) {
            return PreparedApp(bundle: bundle, wasUpdated: false)
        }
        guard let result = await addApplicationBundle(bundle, tools: tools, layout: layout, stamp: stamp) else {
            return PreparedApp(bundle: nil, wasUpdated: builds)
        }
        return PreparedApp(bundle: bundle, wasUpdated: builds || result.replaced)
    }

    /// Adds `ZenCODE.app` at `destination`, or replaces the one of an earlier
    /// build there (`ZenAppInstallation.installApplicationBundle`). It never
    /// fails the run: a failure is reported as a warning and returned as
    /// `nil`, and the app is started from `current`.
    static func addApplicationBundle(
        _ destination: URL,
        tools: Tools,
        layout: ZenAppInstallation.Layout,
        stamp: ZenAppInstallation.BuildStamp
    ) async -> ZenAppInstallation.ApplicationBundleInstall? {
        let executable = layout.installedExecutable
        do {
            let result = try await ZenAppInstallation.installApplicationBundle(
                from: layout.currentDirectory,
                to: destination,
                layout: layout,
                stamp: stamp,
                writeIcon: { icon in try await tools.writeAppIcon(executable, icon) },
                sign: { bundle in
                    let fingerprint = tools.signingCertificate()
                    if fingerprint != nil {
                        tools.writeOutput(signingRequestMessage)
                    }
                    return try await tools.signAppBundle(bundle, fingerprint)
                }
            )
            if case let .adHoc(identityFailure?) = result.signature {
                tools.writeError(
                    "ZenCODE: \(destination.path) is signed ad hoc, not with the signing identity of zen "
                        + "(\(identityFailure)). It works, but macOS takes it for a new app and may ask for "
                        + "its permissions again.\n"
                )
            }
            if let iconFailure = result.iconFailure {
                tools.writeError(
                    "ZenCODE: \(destination.path) has the generic icon: its icon could not be written (\(iconFailure)).\n"
                )
            }
            tools.writeOutput(
                result.replaced
                    ? "Updated \(destination.path).\n"
                    : "Added \(destination.path): open it to work on your projects.\n"
            )
            return result
        } catch {
            tools.writeError("ZenCODE: \(error.localizedDescription)\n")
            return nil
        }
    }

    /// Printed before the app is signed with the local identity, when macOS
    /// asks the user to confirm. `Scripts/signing-support.sh` says the same for
    /// `zen`.
    static let signingRequestMessage = """
        Signing ZenCODE.app with the signing identity of zen. macOS asks to use its key: enter the password \
        of the keychain (normally the one of your Mac) and choose "Allow", not "Always Allow", which would \
        let any program sign a fake zen and read your saved tokens.

        """

    /// Runs the release build, then asks SwiftPM for its bin directory.
    static func build(
        sourcePackage: URL,
        layout: ZenAppInstallation.Layout,
        tools: Tools
    ) async throws -> URL {
        let writeOutput = tools.writeOutput
        let result: ZenAppInstallation.SwiftRunResult
        do {
            result = try await tools.runSwift(
                ZenAppInstallation.buildArguments(sourcePackage: sourcePackage, layout: layout),
                sourcePackage,
                ZenAppInstallation.defaultBuildTimeout,
                { elapsedSeconds in
                    writeOutput("Still building the ZenCODE app… \(elapsedSeconds)s elapsed.\n")
                }
            )
        } catch {
            throw ZenAppInstallation.InstallationError.swiftUnavailable(error.localizedDescription)
        }
        guard !result.timedOut else {
            throw ZenAppInstallation.InstallationError.buildTimedOut(
                seconds: Int(ZenAppInstallation.defaultBuildTimeout),
                output: ZenAppInstallation.usefulOutput(result)
            )
        }
        guard result.exitCode == 0 else {
            throw ZenAppInstallation.InstallationError.buildFailed(
                status: result.exitCode,
                output: ZenAppInstallation.usefulOutput(result)
            )
        }

        let binPath: ZenAppInstallation.SwiftRunResult
        do {
            binPath = try await tools.runSwift(
                ZenAppInstallation.binPathArguments(sourcePackage: sourcePackage, layout: layout),
                sourcePackage,
                ZenAppInstallation.binPathTimeout,
                nil
            )
        } catch {
            throw ZenAppInstallation.InstallationError.swiftUnavailable(error.localizedDescription)
        }
        guard !binPath.timedOut,
              binPath.exitCode == 0,
              let binDirectory = ZenAppInstallation.binDirectory(fromShowBinPathOutput: binPath.stdout) else {
            let output = ZenAppInstallation.usefulOutput(binPath)
            let summary = binPath.timedOut
                ? "it did not finish within \(Int(ZenAppInstallation.binPathTimeout)) seconds"
                : "it exited with status \(binPath.exitCode)"
            throw ZenAppInstallation.InstallationError.binPathUnavailable(
                output.isEmpty ? summary : "\(summary)\n\(output)"
            )
        }
        return binDirectory
    }
}

// MARK: - Tools

extension ZenAppLaunchCommand {
    /// Runs `swift` with arguments in a working directory, within a timeout,
    /// and calls `progress` with the elapsed seconds every
    /// `ZenAppInstallation.buildProgressIntervalSeconds` while it runs.
    typealias SwiftRunner = @Sendable (
        _ arguments: [String],
        _ workingDirectory: URL,
        _ timeout: TimeInterval,
        _ progress: (@Sendable (_ elapsedSeconds: Int) -> Void)?
    ) async throws -> ZenAppInstallation.SwiftRunResult

    /// Everything `zen --ui` takes from the machine, so tests can run it
    /// without a configuration, a toolchain, a build or an app.
    struct Tools: Sendable {
        /// The configuration for `arguments` (`zen` plus the forwarded
        /// options), read with the persisted settings.
        var configuration: @Sendable (_ arguments: [String]) throws -> AgentConfiguration
        /// The support directory the app is installed under.
        var supportDirectory: @Sendable () -> URL
        /// The package to build (`<checkout>/Sources/ZenApp`).
        var sourcePackage: @Sendable () throws -> URL
        /// The running `zen` executable, for the stamp (which resolves its
        /// symbolic links).
        var zenExecutable: @Sendable () throws -> URL
        /// The home directory, abbreviated to `~` in the printed workspace.
        var homeDirectory: @Sendable () -> String
        var runSwift: SwiftRunner
        /// Starts the installed executable detached and returns its process id.
        var launch: @Sendable (_ executable: URL, _ arguments: [String], _ logFile: URL) async throws -> pid_t
        /// Whether `ZenCODE.app` runs (`ZenAppWorkspaceLauncher.isRunning`).
        var appIsRunning: @Sendable () -> Bool
        /// Starts `ZenCODE.app` (`ZenAppWorkspaceLauncher.launch`).
        var launchBundle: @Sendable (_ bundle: URL, _ arguments: [String], _ logFile: URL) async throws -> Void
        /// Opens a workspace in the running `ZenCODE.app`
        /// (`ZenAppWorkspaceLauncher.open`).
        var openWorkspace: @Sendable (_ workspace: URL, _ bundle: URL) async throws -> Void
        /// The directory of `ZenCODE.app`, or `nil` when it is not added
        /// (`ZenAppInstallation.applicationsDirectory`).
        var applicationsDirectory: @Sendable () -> URL?
        /// Writes the icon of `ZenCODE.app` to `icon` with the installed app
        /// `executable` (`ZenAppInstallation.writeApplicationIcon`).
        var writeAppIcon: @Sendable (_ executable: URL, _ icon: URL) async throws -> Void
        /// The certificate `zen` is signed with, if any
        /// (`ZenCodeSigning.runningCertificateFingerprint`).
        var signingCertificate: @Sendable () -> String?
        /// Signs `ZenCODE.app` in place, with the identity of the certificate
        /// or else ad hoc (`ZenAppInstallation.signApplicationBundle`).
        var signAppBundle: @Sendable (
            _ bundle: URL,
            _ fingerprint: String?
        ) async throws -> ZenAppInstallation.ApplicationBundleSignature
        var writeOutput: @Sendable (String) -> Void
        var writeError: @Sendable (String) -> Void

        static let live = Tools(
            configuration: { try AgentConfiguration(arguments: $0) },
            supportDirectory: { AppStorageDirectory.appSupportDirectoryURL() },
            sourcePackage: {
                try ZenAppInstallation.sourcePackageURL(
                    checkouts: ZenAppInstallation.defaultSourceCheckouts()
                )
            },
            zenExecutable: { try ZenAppInstallation.runningZenExecutableURL() },
            homeDirectory: { UserHomeDirectory.current().path },
            runSwift: { arguments, workingDirectory, timeout, progress in
                try await ZenAppLaunchCommand.runSwift(
                    arguments: arguments,
                    workingDirectory: workingDirectory,
                    timeout: timeout,
                    progress: progress
                )
            },
            launch: { executable, arguments, logFile in
                try await ZenAppProcessLauncher.launch(
                    executable: executable,
                    arguments: arguments,
                    logFile: logFile
                )
            },
            appIsRunning: { ZenAppWorkspaceLauncher.isRunning() },
            launchBundle: { bundle, arguments, logFile in
                try await ZenAppWorkspaceLauncher.launch(bundle: bundle, arguments: arguments, logFile: logFile)
            },
            openWorkspace: { workspace, bundle in
                try await ZenAppWorkspaceLauncher.open(workspace: workspace, bundle: bundle)
            },
            applicationsDirectory: {
                ZenAppInstallation.applicationsDirectory(
                    supportDirectory: AppStorageDirectory.appSupportDirectoryURL(),
                    defaultSupportDirectory: AppStorageDirectory.defaultSupportDirectoryURL()
                )
            },
            writeAppIcon: { executable, icon in
                try await ZenAppInstallation.writeApplicationIcon(executable: executable, icon: icon)
            },
            signingCertificate: { ZenCodeSigning.runningCertificateFingerprint() },
            signAppBundle: { bundle, fingerprint in
                try await ZenAppInstallation.signApplicationBundle(
                    bundle,
                    fingerprint: fingerprint,
                    keychain: ProcessInfo.processInfo.environment[ZenCodeSigning.keychainEnvironmentKey]?.nilIfBlank
                )
            },
            writeOutput: { AgentOutput.standardOutput.writeString($0) },
            writeError: { AgentOutput.standardError.writeString($0) }
        )
    }

    /// The real `swift`: the toolchain found like `SwiftFeatureRuntime` does,
    /// the developer environment with the toolchain first on `PATH`, a timeout,
    /// and a periodic progress call.
    private static func runSwift(
        arguments: [String],
        workingDirectory: URL,
        timeout: TimeInterval,
        progress: (@Sendable (_ elapsedSeconds: Int) -> Void)?
    ) async throws -> ZenAppInstallation.SwiftRunResult {
        let baseEnvironment = ProcessInfo.processInfo.environment
        let swiftExecutableURL = try SwiftFeatureRuntime.swiftExecutableURL(
            fileManager: .default,
            environment: baseEnvironment
        )
        var environment = DeveloperToolEnvironment.processEnvironment(base: baseEnvironment)
        let swiftBinPath = swiftExecutableURL.deletingLastPathComponent().path
        let searchPaths = environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        if !searchPaths.contains(swiftBinPath) {
            environment["PATH"] = ([swiftBinPath] + searchPaths).joined(separator: ":")
        }

        let ticker = progress.map { progress in
            let interval = ZenAppInstallation.buildProgressIntervalSeconds
            return Task(name: "ZenCODE app SwiftPM build progress") {
                var elapsedSeconds = interval
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(interval))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    progress(elapsedSeconds)
                    elapsedSeconds += interval
                }
            }
        }
        defer { ticker?.cancel() }

        let result = try await AsyncProcessRunner.run(
            executableURL: swiftExecutableURL,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            timeout: timeout
        )
        return ZenAppInstallation.SwiftRunResult(
            exitCode: result.exitCode,
            timedOut: result.timedOut,
            stdout: result.stdout,
            stderr: result.stderr
        )
    }
}
#endif
