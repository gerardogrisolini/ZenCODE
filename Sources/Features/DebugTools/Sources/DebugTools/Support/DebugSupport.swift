import FeatureKit
import Foundation
import ToolCore

enum DebugToolsError: LocalizedError, Sendable, Equatable {
    case invalidArgument(String)
    case confirmationRequired(tool: String, reason: String)
    case persistentSessionRequired(tool: String)
    case adapterUnavailable(String)
    case sessionNotFound(String)
    case tooManySessions(limit: Int)
    case adapter(command: String, message: String)
    case transport(String)
    case unsupported(String)
    case invalidState(String)

    var errorDescription: String? {
        switch self {
        case let .invalidArgument(message):
            return "Invalid argument: \(message)"
        case let .confirmationRequired(tool, reason):
            return "\(tool) requires confirm=true because \(reason). Nothing was started. "
                + "Retry with confirm=true: ZenCODE asks the user for approval before it runs the call."
        case let .persistentSessionRequired(tool):
            return "\(tool) needs the persistent debug-tools process (feature manifest supportsPersistentSession=true, "
                + "started by the host with --serve). This call ran one-shot, so a debug session would be lost "
                + "as soon as the call returned. Nothing was started."
        case let .adapterUnavailable(message):
            return message
        case let .sessionNotFound(message):
            return message
        case let .tooManySessions(limit):
            return "Too many debug sessions: the limit is \(limit). Close one with debug.stop (see debug.sessions)."
        case let .adapter(command, message):
            return "Debug adapter rejected \(command): \(message)"
        case let .transport(message):
            return "Debug adapter connection failed: \(message)"
        case let .unsupported(message):
            return message
        case let .invalidState(message):
            return message
        }
    }
}

/// Limits shared by every tool. The host kills a persistent request after the
/// manifest's `invocationTimeoutSeconds` (180 here; the host default is 60), so
/// setup plus the longest wait must stay well below it.
enum DebugLimits {
    static let defaultWaitSeconds = 30.0
    static let maximumWaitSeconds = 120.0
    static let requestTimeoutSeconds = 15.0
    static let setupBudgetSeconds = 30.0
    static let maximumSessions = 4
    static let idleTimeoutSeconds = 30.0 * 60.0
    static let outputBufferBytes = 256 * 1024
    static let defaultOutputBytes = 8 * 1024
    static let maximumOutputBytes = 24 * 1024
    static let defaultOutputLines = 200
    static let maximumResultBytes = 30_000

    static func waitSeconds(_ requested: Double?) -> Double {
        guard let requested, requested.isFinite else { return defaultWaitSeconds }
        return min(max(requested, 0), maximumWaitSeconds)
    }
}

enum DebugText {
    /// Cuts text to a byte and line budget at a character boundary and says so.
    static func truncate(_ text: String, maxBytes: Int, maxLines: Int = .max) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var notes: [String] = []
        if lines.count > maxLines {
            let dropped = lines.count - maxLines
            lines = Array(lines.prefix(maxLines))
            notes.append("\(dropped) more lines")
        }
        var result = lines.joined(separator: "\n")
        if result.utf8.count > maxBytes {
            let total = result.utf8.count
            var cut = ""
            var used = 0
            for character in result {
                let size = String(character).utf8.count
                if used + size > maxBytes { break }
                cut.append(character)
                used += size
            }
            result = cut
            notes.append("\(total - used) more bytes")
        }
        if !notes.isEmpty {
            result += "\n… [truncated: \(notes.joined(separator: ", "))]"
        }
        return result
    }

    static func oneLine(_ text: String, max: Int = 200) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: "\\n")
        return flat.count > max ? String(flat.prefix(max)) + "…" : flat
    }
}

extension FeatureArguments {
    /// An array of strings kept as they are, or a single string.
    func stringList(_ key: String) -> [String]? {
        guard let value = value(key) else { return nil }
        if let array = value.arrayValue {
            return array.compactMap(\.flexibleStringValue)
        }
        return value.stringValue.map { [$0] }
    }

    /// A JSON object, also accepted as a JSON-encoded string.
    func object(_ key: String) throws -> [String: JSONValue]? {
        guard let value = value(key) else { return nil }
        if let object = value.objectValue { return object }
        if let text = value.stringValue,
           let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
           let object = decoded.objectValue {
            return object
        }
        throw DebugToolsError.invalidArgument("\(key) must be a JSON object.")
    }

    func objects(_ key: String) throws -> [[String: JSONValue]]? {
        guard var value = value(key) else { return nil }
        if let text = value.stringValue,
           let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) {
            value = decoded
        }
        guard let array = value.arrayValue else {
            throw DebugToolsError.invalidArgument("\(key) must be an array of objects.")
        }
        return try array.map { element in
            guard let object = element.objectValue else {
                throw DebugToolsError.invalidArgument("\(key) must be an array of objects.")
            }
            return object
        }
    }

    /// One of `allowed` in its own spelling, compared ignoring case.
    func option(_ key: String, _ allowed: [String]) throws -> String? {
        guard let raw = string(key) else { return nil }
        guard let match = allowed.first(where: { $0.lowercased() == raw.lowercased() }) else {
            throw FeatureArgumentError.invalid("\(key) must be one of: \(allowed.joined(separator: ", ")).")
        }
        return match
    }

    var waitSeconds: Double { DebugLimits.waitSeconds(double("timeoutSeconds")) }
}

extension JSONValue {
    subscript(key: String) -> JSONValue? {
        guard case let .object(object) = self, let value = object[key] else { return nil }
        if case .null = value { return nil }
        return value
    }

    static func int(_ value: Int) -> JSONValue { .number(Double(value)) }
}

extension FeatureToolParameter {
    static let session = FeatureToolParameter(
        "sessionId", .string,
        "Debug session id from debug.start. Optional when exactly one session exists."
    )
    static let approval = FeatureToolParameter(
        "confirm", .boolean,
        "Must be true for gated operations. ZenCODE asks the user for approval before it runs such a call."
    )
    static let timeout = FeatureToolParameter(
        "timeoutSeconds", .number,
        "How long to wait for the next stop or exit, 0-\(Int(DebugLimits.maximumWaitSeconds)) "
            + "(default \(Int(DebugLimits.defaultWaitSeconds))). When it expires the current state is returned without error."
    )
    static let threadId = FeatureToolParameter("threadId", .integer, "Thread id. Defaults to the thread of the last stop.")
    static let frames = FeatureToolParameter("frames", .integer, "Stack frames shown in a stop summary, 0-20 (default 5).")
    static let locals = FeatureToolParameter(
        "includeLocals", .boolean, "Also list the arguments and local variables of the top frame in a stop summary (default false)."
    )
}
