import Foundation

/// What a process started by a tool, with everything it starts, may write:
/// the workspace, the Git directory it uses, the temporary directories, the
/// caches of the build tools, and the terminal. Reading stays free. There is no
/// network, only the local sockets that have a path (`AF_UNIX`) and, on Linux, a
/// loopback that the processes of one command share with nobody else.
///
/// It turns a command into one that starts this program again as its helper
/// (``FeatureProcessSandboxHelper``). The helper confines itself with the sandbox
/// of the system, which is Seatbelt on macOS, and on Linux a network namespace,
/// Landlock, and a seccomp filter. Then it becomes the command, whose process
/// identifier and process group are therefore those of the process that was
/// started. There is no way to run a command without the sandbox, or with the
/// network: where the sandbox is not available, ``unavailabilityReason()`` says
/// why, and ``launch(executableURL:arguments:)`` throws it. A process that fails
/// to enter it ends with ``failureExitStatus`` without running the command.
///
/// The paths are resolved here, once, and those that every sandbox shares once
/// for the process (``FeatureSandboxSharedPaths``). Keep the value for the
/// commands that share a workspace, instead of creating one for each: what was
/// replaced with a link in the meantime would be followed.
///
/// On macOS the helper starts from its path, so no command can write its file or
/// replace a name on the way to it, also in the workspace: there a command cannot
/// build again the program that runs it. The same holds for the libraries of that
/// program that are not of the system.
///
/// What it does not do:
/// - What a command writes can run later outside the sandbox: the caches hold
///   code too, such as the packages of `npx` and compiled plugins, and Git runs
///   the hooks and what the configuration of its directory names.
/// - A program that accepts requests, already running (a Docker daemon, a `tmux`
///   server, a user `systemd` on Linux) or started by the system when one
///   arrives, works with its own permissions and its own network. On Linux this
///   can be a service that resolves names.
/// - A socket that the started process inherits stays usable.
/// - A command cannot type in the terminal of this process, but can read what is
///   typed there.
/// - Sandboxes do not nest: a command that uses one itself fails, such as
///   `swift build` without `--disable-sandbox` on macOS, and on Linux what needs
///   a user namespace. Programs that change user, such as `sudo`, `ps`, and
///   `crontab`, do not start on macOS, and on Linux run without that change.
/// - On Linux a command knows only its own user and group: the others appear as
///   `nobody` and `nogroup`, and it cannot give them a file. So root has no power
///   over the files of other users.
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
    /// not start the command in it: `EX_OSERR`. The reason is on its standard
    /// error.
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
    ///   - helperExecutable: A program whose `main` calls
    ///     ``FeatureProcessSandboxHelper/runIfRequested()``, as `zen` does; by
    ///     default the running one, if it does.
    package init(
        workspaceRoots: [URL],
        supportDirectory: URL,
        helperExecutable: URL? = nil
    ) {
        self.init(
            workspaceRoots: workspaceRoots,
            supportDirectory: supportDirectory,
            sharedPaths: FeatureSandboxSharedPaths.all,
            helperExecutable: helperExecutable
        )
    }

    /// `sharedPaths` stands for the temporary directories and the caches, which
    /// a test replaces to have somewhere that is not writable.
    init(
        workspaceRoots: [URL],
        supportDirectory: URL,
        sharedPaths: [FeatureSandboxPath],
        helperExecutable: URL?
    ) {
        policy = FeatureSandboxPolicy(
            workspaceRoots: workspaceRoots.map(\.path),
            supportDirectory: supportDirectory.path,
            sharedPaths: sharedPaths
        )
        self.helperExecutable = helperExecutable
    }

    /// Why a command cannot be confined now, or `nil` when it can. To be asked
    /// before every command: no command runs, and only the first answer on Linux
    /// takes the time to start the helper once
    /// (``FeatureProcessSandboxHelper/unavailabilityReason(of:policy:)``).
    ///
    /// ``launch(executableURL:arguments:)`` fails with this same reason. With `nil`
    /// the helper can still fail where only it can know, and then ends with
    /// ``failureExitStatus``.
    package func unavailabilityReason() -> String? {
        #if os(macOS) || os(Linux)
        guard let helper else {
            return "This program cannot start sandboxed commands."
        }
        #if os(macOS)
        // An update can have moved it.
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            return "\(helper.path) is no longer there. Restart ZenCODE."
        }
        return FeatureSeatbelt.unavailabilityReason()
        #else
        return FeatureProcessSandboxHelper.unavailabilityReason(of: helper, policy: policy)
        #endif
        #else
        return "This system has no supported sandbox."
        #endif
    }

    #if os(macOS) || os(Linux)
    private var helper: URL? {
        helperExecutable ?? FeatureProcessSandboxHelper.registeredExecutable
    }
    #endif

    /// The command that runs `executableURL` with `arguments` in the sandbox. The
    /// working directory and the standard streams are those the caller gives to the
    /// process it starts, and so is the environment, which comes from
    /// ``launchEnvironment(_:)``.
    package func launch(
        executableURL: URL,
        arguments: [String]
    ) throws(FeatureProcessSandboxError) -> Launch {
        // `Process` reports this for the command it starts, which is now another.
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw .notExecutable(executableURL.path)
        }
        #if os(macOS) || os(Linux)
        if let reason = unavailabilityReason() {
            throw .unavailable(reason)
        }
        #if os(Linux)
        FeatureSandboxSharedPaths.createUserCache()
        #endif
        return Launch(
            // There is one: without it there is a reason.
            executableURL: helper!,
            arguments: try FeatureProcessSandboxHelper.arguments(policy: policy) + [executableURL.path] + arguments
        )
        #else
        throw .unavailable("This system has no supported sandbox.")
        #endif
    }

    /// The environment to start a ``Launch`` with, for a command that is to have
    /// `environment`. `nil` is the one of this process.
    ///
    /// On macOS it has no `DYLD_` variable. The helper would load the libraries
    /// that these name, which a command can have written, while it is still
    /// outside the sandbox. Nothing changes for the commands: the programs of the
    /// system, as the shells are, discard these variables anyway.
    package static func launchEnvironment(_ environment: [String: String]?) -> [String: String]? {
        #if os(macOS)
        (environment ?? ProcessInfo.processInfo.environment).filter { !$0.key.hasPrefix("DYLD_") }
        #else
        environment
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

    init(workspaceRoots: [String], supportDirectory: String, sharedPaths: [FeatureSandboxPath]) {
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
        for path in sharedPaths where !isProtected(path.real) {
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
