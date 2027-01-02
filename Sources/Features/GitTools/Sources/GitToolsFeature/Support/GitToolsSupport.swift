import ToolCore
import Foundation
import FeatureKit

/// Input of a git tool. Its `path` argument is a file or pathspec target unless
/// `pathSelectsWorkingDirectory` says it is a working-directory alias.
protocol GitWorkingDirectoryInput: WorkingDirectoryInput {
    static var pathSelectsWorkingDirectory: Bool { get }
}

extension GitWorkingDirectoryInput {
    static var pathSelectsWorkingDirectory: Bool { false }
}

/// A git tool: a read-only subcommand and the validated arguments of its input.
/// `run` is only here, so every tool goes through ``GitToolsSupport``.
protocol GitArgumentTool: FeatureTool where Input: GitWorkingDirectoryInput {
    static var command: FeatureReadOnlyGit.Command { get }
    static func arguments(for input: Input) throws -> [String]
}

extension GitArgumentTool {
    func run(_ input: Input, context: FeatureContext) async throws -> String {
        try await GitToolsSupport.run(Self.command, try Self.arguments(for: input), input: input, context: context)
    }
}

enum GitToolsSupport {
    /// Runs `git <command>` and renders its result. These tools run outside the
    /// sandbox and without consent: ``FeatureReadOnlyGit`` keeps them from
    /// running a program chosen by the repository.
    static func run<T: GitWorkingDirectoryInput>(
        _ command: FeatureReadOnlyGit.Command,
        _ arguments: [String],
        input: T,
        context: FeatureContext
    ) async throws -> String {
        let git = try await FeatureReadOnlyGit(
            workingDirectory: try gitWorkingDirectory(input: input, context: context),
            environment: context.environment,
            timeout: 60
        )
        return try await git.run(command, arguments, timeout: 60).renderedProcessOutput
    }

    /// Resolves and validates the repository directory. Tools whose `path` is a
    /// pathspec target only honour `workingDirectory`; the others treat `path`
    /// as a working-directory alias. A relative value is resolved against the
    /// session working directory; a missing or non-directory value fails with a
    /// clear error instead of silently running in the host working directory.
    static func gitWorkingDirectory<T: GitWorkingDirectoryInput>(input: T, context: FeatureContext) throws -> URL {
        let argumentName: String
        let value: String?
        if T.pathSelectsWorkingDirectory, input.workingDirectory?.nilIfBlank == nil, let path = input.path?.nilIfBlank {
            argumentName = "path"
            value = path
        } else {
            argumentName = "workingDirectory"
            value = input.workingDirectory?.nilIfBlank
        }
        let directory = context.resolvePath(value ?? ".")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) else {
            throw GitToolsFeatureError.invalidWorkingDirectory(
                "Working directory does not exist: \(directory.path) (argument '\(argumentName)')."
            )
        }
        guard isDirectory.boolValue else {
            var message = "Argument '\(argumentName)' must be a directory, got a file: \(directory.path)."
            if argumentName == "path" {
                message += " This tool takes no file pathspec; pass the repository directory in 'workingDirectory'."
            }
            throw GitToolsFeatureError.invalidWorkingDirectory(message)
        }
        return directory
    }

    /// Validates a model-supplied value that becomes a positional git argument.
    /// Rejects blanks, option-like values (leading `-`) and NUL/newline characters.
    static func positional(_ value: String, named name: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitToolsFeatureError.permissionDenied("Argument '\(name)' must not be empty.")
        }
        guard !trimmed.unicodeScalars.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }) else {
            throw GitToolsFeatureError.permissionDenied("Argument '\(name)' must not contain NUL or newline characters.")
        }
        guard !trimmed.hasPrefix("-") else {
            throw GitToolsFeatureError.permissionDenied("Argument '\(name)' must not start with '-' (value would be parsed as a git option).")
        }
        return trimmed
    }
}

enum GitToolsFeatureError: LocalizedError {
    case missingArgument(String)
    case permissionDenied(String)
    case invalidWorkingDirectory(String)

    var errorDescription: String? {
        switch self {
        case let .missingArgument(argument):
            return "Missing required argument: \(argument)"
        case let .permissionDenied(message), let .invalidWorkingDirectory(message):
            return message
        }
    }
}
