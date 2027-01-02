import Foundation

/// `git` for the reads made outside the sandbox and without consent: it starts
/// no program chosen by the configuration or the files of a repository, which a
/// command in the sandbox can write.
///
/// A value serves the commands of one operation in one directory. The
/// configuration is read once, when the value is made, and is not kept longer
/// because it may change. Known limit: filters and configured hooks are listed
/// before git runs, so a process rewriting the configuration in between wins
/// that race.
public struct FeatureReadOnlyGit: Sendable {
    public enum Command: String, Sendable {
        case status, diff, log, show, blame
        case revParse = "rev-parse"
        case checkAttributes = "check-attr"
        case listTree = "ls-tree"

        /// The options that keep this subcommand from running a program the
        /// repository chooses.
        var protectiveOptions: [String] {
            // Git reads a dirty submodule, and shows its diff, with the
            // configuration of the submodule, which is not checked here.
            let status = ["--ignore-submodules=dirty"]
            let diff = status + ["--submodule=short", "--no-ext-diff", "--no-textconv"]
            // `log.showSignature`, and a `%G?` in `format.pretty`, run `gpg.program`.
            let history = diff + ["--no-show-signature"]
            switch self {
            case .status: return status
            case .diff: return diff
            case .log: return history
            case .show: return history + ["--pretty=medium"]
            case .blame: return ["--no-textconv"]
            case .revParse, .checkAttributes, .listTree: return []
            }
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static let globalOptions = [
        "--no-pager",
        "--no-optional-locks",
        "-c", "core.fsmonitor=false",
        // Even `git diff` refreshes the index, which runs `post-index-change`.
        "-c", "core.hooksPath=/dev/null"
    ]

    /// The filters of the repository that are switched off: a file one of them
    /// covers can show as modified.
    public private(set) var disabledFilters: Set<String> = []

    private let executableURL: URL
    private let leadingArguments: [String]
    private let workingDirectory: URL?
    private var environment: [String: String]

    /// Reads the configuration git uses in `workingDirectory`; throws when it
    /// cannot, so that no read runs unprotected.
    ///
    /// - Parameters:
    ///   - executableURL: The git to run; `nil` looks `git` up in `PATH`.
    ///   - workingDirectory: Where git runs; `nil` is the current directory.
    ///   - environment: The environment to start from.
    ///   - timeout: The time limit of the configuration read.
    public init(
        executableURL: URL? = nil,
        workingDirectory: URL?,
        environment: [String: String],
        timeout: TimeInterval
    ) async throws {
        self.executableURL = executableURL ?? URL(fileURLWithPath: "/usr/bin/env")
        leadingArguments = executableURL == nil ? ["git"] : []
        self.workingDirectory = workingDirectory
        self.environment = try Self.protected(environment)
        try await disableRepositoryPrograms(timeout: timeout)
    }

    /// Runs `git <command> <arguments>` without the shell. The paths given to
    /// ``Command/listTree`` are taken literally.
    public func run(
        _ command: Command,
        _ arguments: [String],
        timeout: TimeInterval,
        stdinData: Data? = nil,
        stdoutLineLimit: Int? = nil,
        maximumOutputBytesPerStream: Int = FeatureProcessRunner.defaultMaximumOutputBytesPerStream
    ) async throws -> FeatureProcessResult {
        try await git(
            (command == .listTree ? ["--literal-pathspecs"] : [])
                + [command.rawValue] + command.protectiveOptions + arguments,
            timeout: timeout,
            stdinData: stdinData,
            stdoutLineLimit: stdoutLineLimit,
            maximumOutputBytesPerStream: maximumOutputBytesPerStream
        )
    }

    private func git(
        _ arguments: [String],
        timeout: TimeInterval,
        stdinData: Data? = nil,
        stdoutLineLimit: Int? = nil,
        maximumOutputBytesPerStream: Int = FeatureProcessRunner.defaultMaximumOutputBytesPerStream
    ) async throws -> FeatureProcessResult {
        try await FeatureProcessRunner.run(
            executableURL: executableURL,
            arguments: leadingArguments + Self.globalOptions + arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            stdinData: stdinData,
            timeout: timeout,
            stdoutLineLimit: stdoutLineLimit,
            maximumOutputBytesPerStream: maximumOutputBytesPerStream
        )
    }

    /// The child environment. Git must never block on a credential or
    /// passphrase prompt on the controlling terminal (a caller's value is
    /// kept), nor fetch the missing objects of a partial clone: the remote and
    /// its transport are programs the repository names.
    private static func protected(_ base: [String: String]) throws -> [String: String] {
        var environment = base
        if environment["GIT_TERMINAL_PROMPT"] == nil {
            environment["GIT_TERMINAL_PROMPT"] = "0"
        }
        environment["GIT_NO_LAZY_FETCH"] = "1"
        // Empty: no transport protocol is allowed.
        environment["GIT_ALLOW_PROTOCOL"] = ""
        // An empty or relative entry is looked up in the repository.
        let path = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }
        guard !path.isEmpty else {
            throw Failure(errorDescription: "PATH has no absolute directory, so git was not run.")
        }
        environment["PATH"] = path.joined(separator: ":")
        return environment
    }

    /// Git has no option to ignore the configuration of a repository, so the
    /// filters and hooks it defines are listed and then switched off by name.
    /// The overrides go through the environment, which, unlike `-c`, also takes
    /// a name containing `=`. The user's own configuration is left alone.
    private mutating func disableRepositoryPrograms(timeout: TimeInterval) async throws {
        let listing = try await git(["config", "--list", "--show-scope", "--name-only", "-z"], timeout: timeout)
        guard listing.exitCode == 0, !listing.timedOut, !listing.stdoutWasTruncated else {
            throw Failure(errorDescription: "Could not read the git configuration, so git was not run: \(listing.stderr)")
        }
        var hooks = Set<String>()
        // The listing is `scope\0name\0…`.
        let fields = listing.stdout.split(separator: "\0", omittingEmptySubsequences: false)
        for index in stride(from: 0, to: fields.count - 1, by: 2)
        where !["system", "global", "command"].contains(fields[index]) {
            let key = fields[index + 1]
            // git-lfs, usually a filter of the user, runs the extensions it
            // finds in the repository configuration.
            if key.lowercased().hasPrefix("lfs.extension.") {
                disabledFilters.insert("lfs")
                continue
            }
            guard let first = key.firstIndex(of: "."), let last = key.lastIndex(of: "."), first < last else {
                continue
            }
            let name = String(key[key.index(after: first)..<last])
            switch key[..<first] {
            case "filter": disabledFilters.insert(name)
            case "hook": hooks.insert(name)
            default: break
            }
        }
        let overrides = disabledFilters.flatMap { name in
            [
                ("filter.\(name).clean", ""),
                ("filter.\(name).smudge", ""),
                ("filter.\(name).process", ""),
                ("filter.\(name).required", "false")
            ]
        } + hooks.map { ("hook.\($0).enabled", "false") }
        var count = Int(environment["GIT_CONFIG_COUNT"]?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        for (key, value) in overrides {
            environment["GIT_CONFIG_KEY_\(count)"] = key
            environment["GIT_CONFIG_VALUE_\(count)"] = value
            count += 1
        }
        environment["GIT_CONFIG_COUNT"] = String(count)
    }
}
