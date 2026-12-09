import FeatureKit
import Foundation
import ToolCore

/// Loosely typed tool arguments: accepts camelCase or snake_case keys and
/// numbers or booleans passed as strings.
struct GHArgs: Decodable, Sendable {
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

    /// Trimmed, non-empty string.
    func string(_ key: String) -> String? {
        value(key)?.flexibleStringValue?.nilIfBlank
    }

    /// String kept as is, empty included (to clear a field).
    func text(_ key: String) -> String? {
        value(key)?.stringValue
    }

    func int(_ key: String) -> Int? {
        value(key)?.intValue
    }

    func bool(_ key: String) -> Bool? {
        value(key)?.flexibleBoolValue
    }

    /// An array of strings, or a comma-separated string.
    func strings(_ key: String) -> [String]? {
        guard let value = value(key) else { return nil }
        if let array = value.arrayValue {
            return array.compactMap { $0.flexibleStringValue?.nilIfBlank }
        }
        if let string = value.stringValue {
            return string.split(separator: ",").compactMap { String($0).nilIfBlank }
        }
        return nil
    }

    func requireString(_ key: String) throws -> String {
        guard let value = string(key) else { throw GitHubToolsError.missingArgument(key) }
        return value
    }

    func requirePositiveInt(_ key: String) throws -> Int {
        guard let value = int(key) else { throw GitHubToolsError.missingArgument(key) }
        guard value > 0 else { throw GitHubToolsError.invalidArgument("\(key) must be a positive integer.") }
        return value
    }

    func choice(_ key: String, _ allowed: [String], lowercase: Bool = true) throws -> String? {
        guard let raw = string(key) else { return nil }
        let value = lowercase ? raw.lowercased() : raw.uppercased()
        guard allowed.contains(value) else {
            throw GitHubToolsError.invalidArgument("\(key) must be one of: \(allowed.joined(separator: ", ")).")
        }
        return value
    }

    var limit: Int { GitHubText.clamp(int("limit"), default: 30, in: 1...100) }
    var page: Int { max(int("page") ?? 1, 1) }
    var pageQuery: [(name: String, value: String)] {
        [("per_page", String(limit)), ("page", String(page))]
    }
}

struct GHParam: Sendable {
    enum Kind: Sendable { case string, integer, boolean, object, stringArray, objectArray, any }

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
        case .boolean: schema["type"] = "boolean"
        case .object: schema["type"] = "object"
        case .stringArray:
            schema["type"] = "array"
            schema["items"] = ["type": "string"]
        case .objectArray:
            schema["type"] = "array"
            schema["items"] = ["type": "object"]
        case .any: break
        }
        if !allowed.isEmpty { schema["enum"] = allowed }
        return schema
    }

    static let repo = GHParam("repo", .string, "Repository as \"owner/name\". Defaults to the origin remote of the working directory.")
    static let confirm = GHParam("confirm", .boolean, "Must be true to perform the change. Ask the user for explicit approval before setting it.")
    static let limit = GHParam("limit", .integer, "Maximum results per page, 1-100 (default 30).")
    static let page = GHParam("page", .integer, "Result page, starting at 1.")
}

struct GHToolSpec: Sendable {
    static let confirmNotice = " This tool changes state on GitHub: ask the user for explicit approval first, "
        + "then pass confirm=true. Without confirm=true it refuses and sends nothing."

    let name: String
    let summary: String
    let params: [GHParam]
    let required: [String]
    let mutating: Bool
    let usesRepo: Bool
    let outputCeiling: Int
    let title: String
    let action: String
    let kind: ToolPresentationKind
    let target: [String]

    init(
        _ name: String,
        _ summary: String,
        params: [GHParam] = [],
        required: [String] = [],
        mutating: Bool = false,
        usesRepo: Bool = true,
        confirmParam: Bool? = nil,
        outputCeiling: Int = 30_000,
        title: String,
        action: String,
        kind: ToolPresentationKind? = nil,
        target: [String] = []
    ) {
        var allParams = params
        if usesRepo { allParams.append(.repo) }
        if confirmParam ?? mutating { allParams.append(.confirm) }
        self.name = name
        self.summary = summary
        self.params = allParams
        self.required = required
        self.mutating = mutating
        self.usesRepo = usesRepo
        self.outputCeiling = outputCeiling
        self.title = title
        self.action = action
        self.kind = kind ?? (mutating ? .other : .read)
        self.target = target
    }

    var description: String {
        mutating ? summary + Self.confirmNotice : summary
    }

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

/// Everything a tool needs at run time; tests build it with a fake transport.
struct GHRuntime: Sendable {
    let client: GitHubClient
    let originURL: @Sendable () -> String?
    let environment: [String: String]

    static func live(_ context: FeatureContext) -> GHRuntime {
        let environment = context.environment
        let workingDirectory = context.workingDirectory
        return GHRuntime(
            client: GitHubClient(
                token: GitHubTokenResolver.live(environment: environment).resolve(),
                transport: GitHubURLSessionTransport()
            ),
            originURL: { GitHubRepositoryResolver.originURL(workingDirectory: workingDirectory, environment: environment) },
            environment: environment
        )
    }

    func repo(_ args: GHArgs) throws -> GitHubRepository {
        try GitHubRepositoryResolver.resolve(explicit: args.string("repo"), originURL: originURL)
    }

    /// Feature-level gate for state-changing calls: an explicit confirm=true
    /// first, then a token. Both are checked before any network access.
    func authorizeMutation(tool: String, confirm: Bool?) throws {
        guard confirm == true else { throw GitHubToolsError.confirmationRequired(tool: tool) }
        guard client.isAuthenticated else { throw GitHubToolsError.authenticationRequired(tool: tool) }
    }
}

protocol GitHubTool: FeatureTool where Input == GHArgs, Output == String {
    static var spec: GHToolSpec { get }
    func perform(_ args: GHArgs, _ runtime: GHRuntime) async throws -> String
}

extension GitHubTool {
    static var name: String { spec.name }
    static var description: String { spec.description }
    static var inputSchema: String { spec.inputSchema }
    static var presentation: ToolPresentationDefinition { spec.presentation }

    func run(_ input: GHArgs, context: FeatureContext) async throws -> String {
        try await execute(input, runtime: GHRuntime.live(context))
    }

    func execute(_ args: GHArgs, runtime: GHRuntime) async throws -> String {
        if Self.spec.mutating {
            try runtime.authorizeMutation(tool: Self.spec.name, confirm: args.bool("confirm"))
        }
        for key in Self.spec.required where args.value(key) == nil {
            throw GitHubToolsError.missingArgument(key)
        }
        let output = try await perform(args, runtime)
        return runtime.client.redact(GitHubText.clip(output, maxBytes: Self.spec.outputCeiling))
    }
}

/// Builds a JSON object, dropping absent values.
func ghObject(_ pairs: [(String, JSONValue?)]) -> JSONValue {
    var object: [String: JSONValue] = [:]
    for (key, value) in pairs {
        if let value { object[key] = value }
    }
    return .object(object)
}

extension Optional where Wrapped == String {
    var json: JSONValue? { map(JSONValue.string) }
}

extension Optional where Wrapped == Bool {
    var json: JSONValue? { map(JSONValue.bool) }
}

extension Optional where Wrapped == Int {
    var json: JSONValue? { map { JSONValue.number(Double($0)) } }
}

extension Optional where Wrapped == [String] {
    var json: JSONValue? { map { JSONValue.array($0.map(JSONValue.string)) } }
}
