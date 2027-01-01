import Foundation

/// What a process started by a tool, with everything it starts, may write:
/// the workspace, the Git directory it uses, the temporary directories, the
/// caches of the build tools, and the terminal. Reading and the network stay
/// free.
///
/// It turns a command into the command that runs it inside the sandbox of the
/// system: Seatbelt (`sandbox-exec`) on macOS, Landlock on Linux. Both replace
/// themselves with the command, so its process identifier and process group are
/// those of the process that was started. There is no way to run a command
/// without the sandbox: where it is not available, ``launch(executableURL:arguments:)``
/// throws, or the started process ends with ``failureExitStatus`` without
/// running the command.
///
/// The paths are resolved here, once. Keep the value for the commands that share
/// a workspace, instead of creating one for each: what was replaced with a link
/// in the meantime would be followed.
///
/// What it does not do:
/// - What a command writes can run later outside the sandbox: the caches hold
///   code too, such as the packages of `npx` and compiled plugins, and Git runs
///   the hooks and what the configuration of its directory names.
/// - A program that accepts requests, already running (a Docker daemon, a `tmux`
///   server, a user `systemd` on Linux) or started by the system when one
///   arrives, works with its own permissions.
/// - A command cannot type in the terminal of this process, but can read what is
///   typed there.
/// - Sandboxes of macOS do not nest: a command that uses one itself fails, such
///   as `swift build` without `--disable-sandbox`. Programs that change user,
///   such as `sudo`, `ps`, and `crontab`, do not start on macOS, and on Linux
///   run without that change.
/// - Landlock does not cover the metadata of a file (mode, owner, times, and
///   extended attributes), which Seatbelt does.
/// - On Linux a directory that contains the support directory is writable only
///   in part (``FeatureLandlock``), and a workspace inside another writable
///   directory, such as a temporary one, can be moved and replaced with a link.
///   On macOS only a command with another workspace can do it.
package struct FeatureProcessSandbox: Sendable, Equatable {
    /// The command to start in place of the one given to
    /// ``FeatureProcessSandbox/launch(executableURL:arguments:)``.
    package struct Launch: Sendable, Equatable {
        package let executableURL: URL
        package let arguments: [String]
    }

    /// The exit status of a process that could not enter the sandbox, or could
    /// not start the command in it: the one `sandbox-exec` uses. The reason is on
    /// its standard error.
    package static let failureExitStatus: Int32 = 71

    let policy: FeatureSandboxPolicy
    private let helperExecutable: URL?

    /// - Parameters:
    ///   - workspaceRoots: The workspaces of the session. For each one the Git
    ///     directory it uses is writable too, when it lies outside of it
    ///     (``FeatureSandboxGitDirectory``).
    ///   - supportDirectory: The ZenCODE support directory. It is never writable,
    ///     not even when another path here contains it, except for a workspace
    ///     inside it, such as a worktree.
    ///   - helperExecutable: Linux only. A program whose `main` calls
    ///     `FeatureProcessSandboxHelper.runIfRequested()`, as `zen` does; by
    ///     default the running one, if it does.
    package init(
        workspaceRoots: [URL],
        supportDirectory: URL,
        helperExecutable: URL? = nil
    ) {
        self.init(
            workspaceRoots: workspaceRoots,
            supportDirectory: supportDirectory,
            sharedPaths: FeatureSandboxSharedPaths.all(),
            helperExecutable: helperExecutable
        )
    }

    /// `sharedPaths` stands for the temporary directories and the caches, which
    /// a test replaces to have somewhere that is not writable.
    init(
        workspaceRoots: [URL],
        supportDirectory: URL,
        sharedPaths: [String],
        helperExecutable: URL?
    ) {
        policy = FeatureSandboxPolicy(
            workspaceRoots: workspaceRoots.map(\.path),
            supportDirectory: supportDirectory.path,
            sharedPaths: sharedPaths
        )
        self.helperExecutable = helperExecutable
    }

    /// The command that runs `executableURL` with `arguments` in the sandbox. The
    /// working directory, the environment, and the standard streams are those the
    /// caller gives to the process it starts.
    package func launch(
        executableURL: URL,
        arguments: [String]
    ) throws(FeatureProcessSandboxError) -> Launch {
        // `Process` reports this for the command it starts, which is now another.
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw .notExecutable(executableURL.path)
        }
        #if os(macOS)
        guard FileManager.default.isExecutableFile(atPath: FeatureSeatbelt.executable) else {
            throw .unavailable("\(FeatureSeatbelt.executable) is missing.")
        }
        return Launch(
            executableURL: URL(fileURLWithPath: FeatureSeatbelt.executable),
            arguments: FeatureSeatbelt.arguments(
                policy: policy,
                controllingTerminal: try FeatureSeatbelt.controllingTerminal()
            ) + [executableURL.path] + arguments
        )
        #elseif os(Linux)
        if let reason = FeatureLandlock.unavailabilityReason() {
            throw .unavailable(reason)
        }
        guard let helper = helperExecutable ?? FeatureProcessSandboxHelper.registeredExecutable else {
            throw .unavailable("This program cannot start sandboxed commands.")
        }
        FeatureSandboxSharedPaths.createUserCache()
        return Launch(
            executableURL: helper,
            arguments: try FeatureProcessSandboxHelper.arguments(policy: policy) + [executableURL.path] + arguments
        )
        #else
        throw .unavailable("This system has no supported sandbox.")
        #endif
    }
}

package enum FeatureProcessSandboxError: LocalizedError, Sendable, Equatable {
    /// The system cannot confine the command, for the given reason.
    case unavailable(String)
    case notExecutable(String)

    package var errorDescription: String? {
        switch self {
        case let .unavailable(reason):
            "The command was not run, because the process sandbox is not available. \(reason)"
        case let .notExecutable(path):
            "The command was not run: \(path) does not exist or is not executable."
        }
    }
}

/// The permissions of a ``FeatureProcessSandbox`` as real paths, the form both
/// systems enforce.
struct FeatureSandboxPolicy: Sendable, Equatable, Codable {
    /// Writable with all they contain, apart from the support directory.
    private(set) var writablePaths: [String] = []

    /// The workspaces inside the support directory, the only writable part of it.
    private(set) var workspacesInSupportDirectory: [String] = []

    /// Every name on the way to a writable path, links included, without the path
    /// itself. A link in the place of one would be followed by the next sandbox,
    /// and by everything else that takes the path for writable. Landlock cannot
    /// prevent it.
    private(set) var writablePathEntries: [String] = []

    let supportDirectory: String

    /// Every name on the way to the support directory, links included. None may
    /// be renamed or replaced: that would put another directory in its place.
    let supportDirectoryEntries: [String]

    init(workspaceRoots: [String], supportDirectory: String, sharedPaths: [String]) {
        let support = FeatureSandboxPath(supportDirectory)
        self.supportDirectory = support.real
        supportDirectoryEntries = support.entries

        for root in workspaceRoots {
            let path = FeatureSandboxPath(root)
            let workspace = path.real
            addEntries(of: path)
            if !isProtected(workspace) {
                addWritable(path)
            } else if Self.isNamed(root, as: workspace, inside: support.real),
                      !workspacesInSupportDirectory.contains(workspace) {
                workspacesInSupportDirectory.append(workspace)
            }
            if let gitDirectory = FeatureSandboxGitDirectory.outside(workspace: workspace),
               !isProtected(gitDirectory),
               !FeatureSandboxPath.isPath(support.real, insideOrEqualTo: gitDirectory) {
                addWritable(FeatureSandboxPath(gitDirectory))
            }
        }
        for path in sharedPaths.map(FeatureSandboxPath.init) where !isProtected(path.real) {
            #if os(Linux)
            // A command can put a link in the place of a name in a writable
            // directory. What is really in there is writable already.
            if path.entries.contains(where: isInsideWritablePath) {
                continue
            }
            #endif
            addWritable(path)
        }
    }

    private func isProtected(_ path: String) -> Bool {
        FeatureSandboxPath.isPath(path, insideOrEqualTo: supportDirectory)
    }

    #if os(Linux)
    private func isInsideWritablePath(_ entry: String) -> Bool {
        writablePaths.contains { $0 != entry && FeatureSandboxPath.isPath(entry, insideOrEqualTo: $0) }
    }
    #endif

    private mutating func addWritable(_ path: FeatureSandboxPath) {
        if !writablePaths.contains(path.real) {
            writablePaths.append(path.real)
        }
        addEntries(of: path)
    }

    private mutating func addEntries(of path: FeatureSandboxPath) {
        for entry in path.entries where entry != path.real && !writablePathEntries.contains(entry) {
            writablePathEntries.append(entry)
        }
    }

    /// Whether `root` names `workspace` through the support directory itself. A
    /// workspace elsewhere that became a link to a directory in there does not.
    private static func isNamed(_ root: String, as workspace: String, inside support: String) -> Bool {
        let inner = FeatureSandboxPath.components(of: workspace)
            .dropFirst(FeatureSandboxPath.components(of: support).count)
        let outer = FeatureSandboxPath.components(of: root).dropLast(inner.count)
        return !inner.isEmpty
            && FeatureSandboxPath("/" + outer.joined(separator: "/")).real == support
            && FeatureSandboxPath.components(of: root).suffix(inner.count).elementsEqual(inner)
    }
}
