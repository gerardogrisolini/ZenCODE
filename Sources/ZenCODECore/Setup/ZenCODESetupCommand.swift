//
//  ZenCODESetupCommand.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ZenCODERuntime

/// Interactive `zen --setup` command.
///
/// It is the only way to open the interactive setup: no mode starts it by
/// itself, and every mode except ACP stops with
/// ``ZenCODESetupRequirement/notConfiguredMessage`` while ZenCODE is not
/// configured. It requires an interactive terminal, never starts a chat, and
/// ends when the setup ends; the exit status tells whether ZenCODE is
/// configured.
///
/// Standalone, it accepts no other option. The one exception is the launch of
/// the ACP terminal authentication method (`type: terminal`, `args:
/// ["--setup"]`): a standard client appends the method's `args` to the base
/// launch of its ACP connection, so the process is `zen --acp [base options]
/// --setup`. That form is accepted, and only with `--acp`, together with the
/// options such a base launch carries (``acpBaseValueOptions``), validated like
/// an ACP launch; every other option, and every one of these options without
/// `--acp`, is still refused. A client that predates the standard field
/// launches `zen --setup` alone.
package enum ZenCODESetupCommand {
    package static let option = "--setup"

    /// The option that selects ACP, which the terminal authentication launch
    /// keeps from the base launch of the connection.
    private static let acpOption = "--acp"

    /// The options with a value that a base ACP launch may carry, and that
    /// `--setup --acp` therefore accepts besides `--acp` itself: the agent
    /// profile, the model, the working directory (the setup's memory
    /// maintenance reads it), the initial skills, and the output limits. Any
    /// other option, including the other modes, `--worktree`, and `--jsonl`,
    /// conflicts with `--setup`.
    static let acpBaseValueOptions: Set<String> = [
        "--agent", "--model", "--working-directory", "--skills",
        "--max-tool-rounds", "--max-output-tokens"
    ]

    /// One run of the interactive setup, to its outcome.
    typealias SetupRunner = @Sendable () async throws -> SetupOutcome
    /// Whether ZenCODE is configured now.
    typealias ConfigurationCheck = @Sendable () -> Bool

    /// Whether the sanitized arguments request the setup command.
    package static func shouldRun(arguments: [String]) -> Bool {
        arguments.dropFirst().contains(option)
    }

    /// Checks the arguments of a setup launch (the executable at index 0).
    ///
    /// Standalone, they contain only `--setup`, which may be repeated. With
    /// `--acp` (the base launch of an ACP client plus the appended `--setup`),
    /// they may also contain the options of ``acpBaseValueOptions``, whose
    /// values must be valid as in an ACP launch, in any order and repeated.
    ///
    /// - Throws: `AgentConfigurationError.conflictingOptions("--setup",
    ///   argument)` for the first argument that is not allowed, or the error
    ///   of an invalid or missing option value of the ACP base launch.
    package static func validateArguments(_ arguments: [String]) throws {
        guard ZenCODESetupRequirement.runsACP(arguments: arguments) else {
            if let argument = arguments.dropFirst().first(where: { $0 != option }) {
                throw AgentConfigurationError.conflictingOptions(option, argument)
            }
            return
        }
        try validateACPTerminalAuthenticationArguments(arguments)
    }

    /// The arguments of `zen --acp [base options] --setup`: what the ACP
    /// parser must accept once `--setup` is removed.
    private static func validateACPTerminalAuthenticationArguments(
        _ arguments: [String]
    ) throws {
        var baseLaunch = arguments.prefix(1).map { $0 }
        var requestsSetup = false
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            if argument == option {
                requestsSetup = true
            } else if argument == acpOption {
                baseLaunch.append(argument)
            } else if acpBaseValueOptions.contains(argument) {
                // The next argument is the value, whatever it looks like: a
                // missing one is reported by the ACP parser below.
                baseLaunch.append(argument)
                index += 1
                if index < arguments.count {
                    baseLaunch.append(arguments[index])
                }
            } else {
                throw AgentConfigurationError.conflictingOptions(option, argument)
            }
            index += 1
        }
        // `--setup` was only the value of another option: not a setup request.
        guard requestsSetup else {
            throw AgentConfigurationError.conflictingOptions(option, acpOption)
        }
        try AgentConfiguration.validateArguments(baseLaunch)
    }

    /// Runs the interactive setup until it ends and returns whether ZenCODE is
    /// configured then. A setup that reset the configuration or replaced the
    /// support directory with a backup is opened again, since what it left
    /// must be configured from scratch.
    ///
    /// - Throws: What the setup throws, for example when the terminal is not
    ///   interactive.
    package static func run() async throws -> Bool {
        try await run(
            setupRunner: { try await ZenCODESetupRunner.run() },
            isConfigured: { !ZenCODESetupRequirement.isRequired() },
            releaseEmbeddingLeases: { await LocalEmbeddingClientLeases.shared.releaseAllOnShutdown() }
        )
    }

    /// ``run()`` over `setupRunner` and `isConfigured`, for tests.
    ///
    /// The re-embedding of the memory vectors uses the local provider, so the
    /// setup can be a client of the shared local embedding server: when the
    /// setup ends, however it ends, `releaseEmbeddingLeases` gives up that role,
    /// and the server stops with the last client. A setup that never used the
    /// local provider holds no lease, and this reads memory only.
    static func run(
        setupRunner: SetupRunner,
        isConfigured: ConfigurationCheck,
        releaseEmbeddingLeases: @Sendable () async -> Void = {}
    ) async throws -> Bool {
        let configured: Bool
        do {
            configured = try await runUntilItEnds(setupRunner: setupRunner, isConfigured: isConfigured)
        } catch {
            await releaseEmbeddingLeases()
            throw error
        }
        await releaseEmbeddingLeases()
        return configured
    }

    private static func runUntilItEnds(
        setupRunner: SetupRunner,
        isConfigured: ConfigurationCheck
    ) async throws -> Bool {
        while true {
            switch try await setupRunner() {
            case .configured, .cancelled:
                // A cancelled setup may still leave a valid configuration
                // (for example, one that already existed).
                return isConfigured()
            case .reset, .dataReplaced:
                // A reset removed the active configuration, an imported
                // backup replaced it: offer the setup again in the same
                // process; a cancel then ends it with the check above.
                continue
            }
        }
    }
}
