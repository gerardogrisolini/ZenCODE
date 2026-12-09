import FeatureKit
import Foundation
import ToolCore

enum DebugToolsError: LocalizedError, Sendable, Equatable {
    case missingArgument(String)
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
        case let .missingArgument(name):
            return "Missing required argument: \(name)."
        case let .invalidArgument(message):
            return "Invalid argument: \(message)"
        case let .confirmationRequired(tool, reason):
            return "\(tool) requires confirm=true because \(reason). Nothing was started. "
                + "Ask the user for explicit approval first, then retry with confirm=true."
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
    static let hostInvocationTimeoutSeconds = 180.0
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
    static func clamp(_ value: Int?, default fallback: Int, in range: ClosedRange<Int>) -> Int {
        min(max(value ?? fallback, range.lowerBound), range.upperBound)
    }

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

/// Loosely typed tool arguments: accepts camelCase or snake_case keys and
/// numbers or booleans passed as strings.
struct DebugArgs: Decodable, Sendable {
    let values: [String: JSONValue]

    init(_ values: [String: JSONValue] = [:]) {
        self.values = values
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.values = (try? container.decode([String: JSONValue].self)) ?? [:]
    }

    static func snakeCase(_ key: String) -> String {
        var result = ""
        for character in key {
            if character.isUppercase {
                result.append("_")
                result.append(contentsOf: character.lowercased())
            } else {
                result.append(character)
            }
        }
        return result
    }

    func value(_ key: String) -> JSONValue? {
        let found = values[key] ?? values[Self.snakeCase(key)]
        if case .null? = found { return nil }
        return found
    }

    func string(_ key: String) -> String? {
        value(key)?.flexibleStringValue?.nilIfBlank
    }

    func int(_ key: String) -> Int? {
        value(key)?.intValue
    }

    func double(_ key: String) -> Double? {
        value(key)?.doubleValue
    }

    func bool(_ key: String) -> Bool? {
        value(key)?.flexibleBoolValue
    }

    func strings(_ key: String) -> [String]? {
        guard let value = value(key) else { return nil }
        if let array = value.arrayValue {
            return array.compactMap(\.flexibleStringValue)
        }
        if let string = value.stringValue {
            return [string]
        }
        return nil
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

    func requireString(_ key: String) throws -> String {
        guard let value = string(key) else { throw DebugToolsError.missingArgument(key) }
        return value
    }

    func choice(_ key: String, _ allowed: [String]) throws -> String? {
        guard let raw = string(key) else { return nil }
        guard let match = allowed.first(where: { $0.lowercased() == raw.lowercased() }) else {
            throw DebugToolsError.invalidArgument("\(key) must be one of: \(allowed.joined(separator: ", ")).")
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

struct DebugParam: Sendable {
    enum Kind: Sendable { case string, integer, number, boolean, object, stringArray, objectArray }

    let name: String
    let kind: Kind
    let description: String
    let allowed: [String]

    init(_ name: String, _ kind: Kind, _ description: String, allowed: [String] = []) {
        self.name = name
        self.kind = kind
        self.description = description
        self.allowed = allowed
    }

    var schema: [String: Any] {
        var schema: [String: Any] = ["description": description]
        switch kind {
        case .string: schema["type"] = "string"
        case .integer: schema["type"] = "integer"
        case .number: schema["type"] = "number"
        case .boolean: schema["type"] = "boolean"
        case .object: schema["type"] = "object"
        case .stringArray:
            schema["type"] = "array"
            schema["items"] = ["type": "string"]
        case .objectArray:
            schema["type"] = "array"
            schema["items"] = ["type": "object"]
        }
        if !allowed.isEmpty { schema["enum"] = allowed }
        return schema
    }

    static let session = DebugParam(
        "sessionId", .string,
        "Debug session id from debug.start. Optional when exactly one session exists."
    )
    static let confirm = DebugParam(
        "confirm", .boolean,
        "Must be true for gated operations. Ask the user for explicit approval before setting it."
    )
    static let timeout = DebugParam(
        "timeoutSeconds", .number,
        "How long to wait for the next stop or exit, 0-\(Int(DebugLimits.maximumWaitSeconds)) "
            + "(default \(Int(DebugLimits.defaultWaitSeconds))). When it expires the current state is returned without error."
    )
    static let threadId = DebugParam("threadId", .integer, "Thread id. Defaults to the thread of the last stop.")
    static let frames = DebugParam("frames", .integer, "Stack frames shown in a stop summary, 0-20 (default 5).")
    static let locals = DebugParam(
        "includeLocals", .boolean, "Also list the arguments and local variables of the top frame in a stop summary (default false)."
    )
}

struct DebugToolSpec: Sendable {
    let name: String
    let summary: String
    let params: [DebugParam]
    let required: [String]
    let needsSessionProcess: Bool
    let title: String
    let action: String
    let kind: ToolPresentationKind
    let target: [String]

    init(
        _ name: String,
        _ summary: String,
        params: [DebugParam] = [],
        required: [String] = [],
        needsSessionProcess: Bool = true,
        title: String,
        action: String,
        kind: ToolPresentationKind,
        target: [String] = []
    ) {
        self.name = name
        self.summary = summary
        self.params = params
        self.required = required
        self.needsSessionProcess = needsSessionProcess
        self.title = title
        self.action = action
        self.kind = kind
        self.target = target
    }

    var description: String { summary }

    var inputSchema: String {
        var properties: [String: Any] = [:]
        for param in params { properties[param.name] = param.schema }
        var schema: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        let data = (try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    var presentation: ToolPresentationDefinition {
        .standard(title: title, action: action, kind: kind, targetKeyPaths: target)
    }
}
