import Foundation
import ToolCore

/// One declared tool parameter and its JSON schema.
public struct FeatureToolParameter: Sendable {
    public enum Kind: Sendable { case string, integer, number, boolean, object, stringArray, objectArray, any }

    let name: String
    let schema: [String: JSONValue]

    public init(_ name: String, _ kind: Kind, _ description: String, allowed: [String] = []) {
        var schema: [String: JSONValue] = ["description": .string(description)]
        switch kind {
        case .string: schema["type"] = .string("string")
        case .integer: schema["type"] = .string("integer")
        case .number: schema["type"] = .string("number")
        case .boolean: schema["type"] = .string("boolean")
        case .object: schema["type"] = .string("object")
        case .stringArray, .objectArray:
            schema["type"] = .string("array")
            schema["items"] = .object(["type": .string(kind == .stringArray ? "string" : "object")])
        case .any: break
        }
        if !allowed.isEmpty { schema["enum"] = .array(allowed.map(JSONValue.string)) }
        self.name = name
        self.schema = schema
    }

    public static let confirm = FeatureToolParameter(
        "confirm", .boolean, "Must be true to perform the change. ZenCODE asks the user for approval before it runs the call."
    )
    public static let limit = FeatureToolParameter("limit", .integer, "Maximum results per page, 1-100 (default 30).")
    public static let page = FeatureToolParameter("page", .integer, "Result page, starting at 1.")
}

/// Declaration of a tool that reads `FeatureArguments`: what the model sees
/// (name, description, schema) and how the call is presented.
public struct FeatureToolSpec: Sendable {
    public let name: String
    public let description: String
    public let required: [String]
    /// The call changes remote state: the host asks the user to approve it
    /// before it runs, and the feature performs it only with `confirm=true`.
    public let mutating: Bool
    /// Byte limit of the output.
    public let outputCeiling: Int
    public let inputSchema: String
    public let presentation: ToolPresentationDefinition

    public init(
        name: String,
        description: String,
        params: [FeatureToolParameter] = [],
        required: [String] = [],
        mutating: Bool = false,
        outputCeiling: Int = 30_000,
        title: String,
        action: String,
        kind: ToolPresentationKind,
        target: [String] = []
    ) {
        var schema: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(Dictionary(params.map { ($0.name, .object($0.schema)) }) { $1 })
        ]
        if !required.isEmpty { schema["required"] = .array(required.map(JSONValue.string)) }
        self.name = name
        self.description = description
        self.required = required
        self.mutating = mutating
        self.outputCeiling = outputCeiling
        self.inputSchema = (try? JSONValue.object(schema).jsonData(outputFormatting: .sortedKeys))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        self.presentation = .standard(title: title, action: action, kind: kind, targetKeyPaths: target)
    }
}

/// A tool declared by a `FeatureToolSpec`.
public protocol FeatureSpecTool: FeatureTool where Input == FeatureArguments, Output == String {
    static var spec: FeatureToolSpec { get }
}

public extension FeatureSpecTool {
    static var name: String { spec.name }
    static var description: String { spec.description }
    static var inputSchema: String { spec.inputSchema }
    static var presentation: ToolPresentationDefinition { spec.presentation }
    static var hostContract: ToolHostContract? {
        spec.mutating ? ToolHostContract(requiresPreflight: true) : nil
    }

    /// Asks the user to approve every call of a `mutating` tool. A tool that
    /// changes something only for some arguments declares its own
    /// `hostContract` and `preflight`.
    func preflight(_ input: FeatureArguments, context _: FeatureContext) async throws -> FeatureToolPreflight {
        guard Self.spec.mutating else { return FeatureToolPreflight() }
        return try .approval(of: Self.spec, arguments: input)
    }
}

public extension FeatureToolPreflight {
    /// The request for the user's approval of a call of the tool of `spec`.
    static func approval(of spec: FeatureToolSpec, arguments: FeatureArguments) throws -> FeatureToolPreflight {
        try approval(ofTool: spec.name, title: spec.presentation.title ?? spec.name, arguments: arguments)
    }

    /// The same request for a tool that has no `FeatureToolSpec`.
    /// The command is the whole call without `confirm`, which the model sets
    /// itself: it is what the user approves, and what an "always" decision
    /// remembers literally.
    static func approval(
        ofTool name: String,
        title: String,
        arguments: FeatureArguments
    ) throws -> FeatureToolPreflight {
        var values = arguments.values
        values["confirm"] = nil
        let json = try JSONValue.object(values).jsonData(outputFormatting: [.sortedKeys, .withoutEscapingSlashes])
        return FeatureToolPreflight(authorization: .operation(
            title: title,
            command: "\(name) \(String(decoding: json, as: UTF8.self))",
            destructive: true
        ))
    }
}
