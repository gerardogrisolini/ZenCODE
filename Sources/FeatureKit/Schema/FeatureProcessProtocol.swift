import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The canonical command line protocol implemented by feature executables.
///
/// Feature hosts invoke executables with `--list-tools`, `--invoke`, or, for a
/// tool that requires it, `--preflight`.
/// Keeping the argument parsing and JSON envelopes here ensures FeatureKit
/// runners and generated FeatureKit-based scaffolds produce the same wire
/// format.
public enum FeatureProcessProtocol {
    public enum Command: Sendable {
        case listTools
        case invoke(toolName: String, workingDirectory: URL?)
        case usage
    }

    /// Parses arguments after the executable name.
    public static func parse(arguments: [String]) -> Command {
        guard let first = arguments.first else {
            return .usage
        }

        switch first {
        case "--list-tools":
            return .listTools
        case "--invoke":
            guard arguments.count >= 2 else {
                return .usage
            }
            return .invoke(
                toolName: arguments[1],
                workingDirectory: workingDirectory(in: arguments)
            )
        default:
            return .usage
        }
    }

    /// Returns true only for the private, opt-in session transport. Keeping it
    /// outside `Command` avoids adding an enum case that would source-break
    /// existing feature binaries which exhaustively switch over public
    /// one-shot commands.
    public static func isPersistentService(arguments: [String]) -> Bool {
        arguments == ["--serve"]
    }

    /// A one-shot `--preflight <tool-name> [--working-directory <path>]`
    /// command. Its input arrives on stdin, as for `--invoke`.
    public struct PreflightCommand: Equatable, Sendable {
        public let toolName: String
        public let workingDirectory: URL?
    }

    /// The preflight command in `arguments` (after the executable name), if they
    /// are one. Kept outside `Command` for the same reason as
    /// `isPersistentService(arguments:)`.
    public static func preflightCommand(arguments: [String]) -> PreflightCommand? {
        guard arguments.first == "--preflight", arguments.count >= 2 else {
            return nil
        }
        return PreflightCommand(toolName: arguments[1], workingDirectory: workingDirectory(in: arguments))
    }

    /// Encodes values using the stable formatting required by the feature
    /// process protocol.
    public static func renderJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// Writes a JSON response followed by its protocol-required newline.
    public static func emitJSON<T: Encodable>(_ value: T) throws {
        FileHandle.standardOutput.write(try renderJSON(value))
        FileHandle.standardOutput.write(Data("\n".utf8))
    }

    /// The envelope of a successful invocation. `attachments` and `verification`
    /// appear only when there are any.
    public static func renderSuccess(
        outputData: Data,
        attachments: [FeatureInvocationAttachment],
        verification: FeatureInvocationVerification? = nil
    ) throws -> Data {
        var envelope = Data(#"{"ok":true,"output":"#.utf8) + outputData
        if !attachments.isEmpty {
            envelope += Data(",\"attachments\":".utf8) + (try renderJSON(attachments))
        }
        if let verification {
            envelope += Data(",\"verification\":".utf8) + (try renderJSON(verification))
        }
        return envelope + Data("}\n".utf8)
    }

    public static let usageText = """
    Usage:
      feature-binary --list-tools
      feature-binary --invoke <tool-name> [--working-directory <path>]
      feature-binary --preflight <tool-name> [--working-directory <path>]
    """

    public static func terminate(code: Int32) -> Never {
        #if canImport(Darwin) || canImport(Glibc)
        exit(code)
        #else
        fatalError("Feature process terminated with code \(code).")
        #endif
    }

    private static func workingDirectory(in arguments: [String]) -> URL? {
        optionValue("--working-directory", in: arguments).map {
            URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath)
        }
    }

    private static func optionValue(_ option: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: option),
              arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }
}
