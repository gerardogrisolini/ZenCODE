//
//  OpenRouterToolSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import Synchronization
import ToolCore

/// A small process-wide memo of values derived only from a tool set. Keys are
/// compared exactly; beyond `capacity` entries the oldest one is dropped.
nonisolated final class ToolCatalogMemo<Key: Equatable & Sendable, Value: Sendable>: Sendable {
    private let entries = Mutex<[(key: Key, value: Value)]>([])
    private let capacity = 16

    func value(for key: Key, make: () -> Value) -> Value {
        if let hit = entries.withLock({ list in list.first { $0.key == key }?.value }) {
            return hit
        }
        let value = make()
        entries.withLock { list in
            guard !list.contains(where: { $0.key == key }) else { return }
            list.insert((key, value), at: 0)
            if list.count > capacity { list.removeLast() }
        }
        return value
    }
}

public nonisolated struct RemoteToolWireCatalog: Sendable {
    public nonisolated struct Binding: Sendable {
        public let descriptor: DirectToolDescriptor
        public let wireName: String
        // Built once per catalogue. nonisolated(unsafe): immutable JSON trees, never mutated after init.
        public nonisolated(unsafe) let chatCompletionToolPayload: [String: Any]?
        public nonisolated(unsafe) let responsesToolPayload: [String: Any]?

        init(descriptor: DirectToolDescriptor, wireName: String) {
            self.descriptor = descriptor
            self.wireName = wireName
            chatCompletionToolPayload = Self.chatCompletionToolPayload(descriptor, wireName)
            responsesToolPayload = Self.responsesToolPayload(descriptor, wireName)
        }

        private static func chatCompletionToolPayload(
            _ descriptor: DirectToolDescriptor,
            _ wireName: String
        ) -> [String: Any]? {
            guard let schema = descriptor.schemaObject else {
                return nil
            }
            let sanitized = RemoteToolSchemaCompatibility
                .chatCompletionsFunctionParameters(from: schema)
            return [
                "type": "function",
                "function": [
                    "name": wireName,
                    "description": descriptor.description,
                    "parameters": sanitized
                ]
            ]
        }

        private static func responsesToolPayload(
            _ descriptor: DirectToolDescriptor,
            _ wireName: String
        ) -> [String: Any]? {
            guard let schema = descriptor.schemaObject,
                  let parameters = RemoteToolSchemaCompatibility.responsesFunctionParameters(
                      from: schema
                  ) else {
                return nil
            }
            var payload: [String: Any] = [
                "type": "function",
                "name": wireName,
                "description": descriptor.description,
                "parameters": parameters
            ]
            // Responses may normalize an unspecified strict mode by requiring every
            // property. agent.create requires one selector to be absent, not null.
            if descriptor.name == "agent.create" {
                payload["strict"] = false
            }
            return payload
        }
    }

    public let bindings: [Binding]
    private let localNameLookup: [String: Binding]
    private let wireNameLookup: [String: Binding]
    private let compatibilityNameLookup: [String: Binding]
    private static let cache = ToolCatalogMemo<[DirectToolDescriptor], RemoteToolWireCatalog>()

    /// The catalogue for `descriptors`, built once per distinct tool set.
    public static func cached(descriptors: [DirectToolDescriptor]) -> RemoteToolWireCatalog {
        cache.value(for: descriptors) { RemoteToolWireCatalog(descriptors: descriptors) }
    }

    public init(descriptors: [DirectToolDescriptor]) {
        var usedWireNames: Set<String> = []
        let bindings = descriptors.sorted(by: Self.canonicalDescriptorOrder).map { descriptor in
            Binding(
                descriptor: descriptor,
                wireName: Self.uniqueWireName(
                    for: descriptor.name,
                    usedWireNames: &usedWireNames
                )
            )
        }

        var localLookup: [String: Binding] = [:]
        var wireLookup: [String: Binding] = [:]
        var compatibilityLookup: [String: Binding] = [:]
        localLookup.reserveCapacity(bindings.count * 2)
        wireLookup.reserveCapacity(bindings.count * 2)
        compatibilityLookup.reserveCapacity(bindings.count * 4)
        for binding in bindings {
            Self.insert(
                binding,
                for: binding.descriptor.name,
                into: &localLookup,
                overwrite: true
            )
            Self.insert(
                binding,
                for: binding.wireName,
                into: &wireLookup,
                overwrite: true
            )

            let sanitized = sanitizedRemoteToolWireName(for: binding.descriptor.name)
            Self.insert(binding, for: sanitized, into: &compatibilityLookup)
            if sanitized.hasPrefix("tool_") {
                Self.insert(
                    binding,
                    for: String(sanitized.dropFirst("tool_".count)),
                    into: &compatibilityLookup
                )
            }

            let underscoredName = binding.descriptor.name
                .replacingOccurrences(
                    of: #"[^A-Za-z0-9_]+"#,
                    with: "_",
                    options: .regularExpression
                )
            Self.insert(binding, for: underscoredName, into: &compatibilityLookup)
        }

        self.bindings = bindings
        self.localNameLookup = localLookup
        self.wireNameLookup = wireLookup
        self.compatibilityNameLookup = compatibilityLookup
    }

    private static func canonicalDescriptorOrder(
        _ lhs: DirectToolDescriptor,
        _ rhs: DirectToolDescriptor
    ) -> Bool {
        if lhs.name != rhs.name {
            return lhs.name < rhs.name
        }
        if lhs.description != rhs.description {
            return lhs.description < rhs.description
        }
        return lhs.inputSchema < rhs.inputSchema
    }

    public var responsesToolPayloads: [[String: Any]] {
        bindings.compactMap(\.responsesToolPayload)
    }

    public var chatCompletionToolPayloads: [[String: Any]] {
        bindings.compactMap(\.chatCompletionToolPayload)
    }

    public func wireMessages(from messages: [[String: Any]]) -> [[String: Any]] {
        messages.map(wireMessage)
    }

    public func wireMessage(from message: [String: Any]) -> [String: Any] {
        var message = message
        if let toolCalls = message["tool_calls"] as? [[String: Any]] {
            message["tool_calls"] = toolCalls.map(wireToolCallPayload)
        }
        if remoteToolWireStringValue(message["role"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "tool",
           let toolName = remoteToolWireStringValue(message["name"])?.nilIfBlank {
            message["name"] = wireName(forToolName: toolName)
        }
        return message
    }

    public func wireName(forToolName toolName: String) -> String {
        bindingForLocalToolName(toolName)?.wireName
            ?? sanitizedRemoteToolWireName(for: toolName)
    }

    public func localToolCall(from toolCall: DirectAgentToolCall) -> DirectAgentToolCall {
        guard let binding = bindingForIncomingToolName(toolCall.name) else {
            return toolCall
        }

        return DirectAgentToolCall(
            id: toolCall.id,
            name: binding.descriptor.name,
            argumentsObject: toolCall.argumentsObject,
            argumentsJSON: toolCall.argumentsJSON,
            descriptorTitle: binding.descriptor.title,
            presentation: binding.descriptor.presentation,
            hostContract: binding.descriptor.hostContract
        )
    }

    private func bindingForIncomingToolName(_ toolName: String) -> Binding? {
        // A response name is interpreted in the namespace advertised to the
        // model first. This matters when one tool's canonical name is another
        // tool's generated wire name.
        bindingForWireToolName(toolName)
            ?? bindingForLocalToolName(toolName)
            ?? bindingForCompatibilityName(toolName)
    }

    private func bindingForLocalToolName(_ toolName: String) -> Binding? {
        localNameLookup[toolName]
            ?? localNameLookup[foldedToolWireName(toolName)]
    }

    private func bindingForWireToolName(_ toolName: String) -> Binding? {
        wireNameLookup[toolName]
            ?? wireNameLookup[foldedToolWireName(toolName)]
    }

    private func bindingForCompatibilityName(_ toolName: String) -> Binding? {
        if let binding = compatibilityNameLookup[toolName]
            ?? compatibilityNameLookup[foldedToolWireName(toolName)] {
            return binding
        }

        let sanitizedName = sanitizedRemoteToolWireName(for: toolName)
        return compatibilityNameLookup[sanitizedName]
            ?? compatibilityNameLookup[foldedToolWireName(sanitizedName)]
    }

    private static func uniqueWireName(
        for toolName: String,
        usedWireNames: inout Set<String>
    ) -> String {
        let sanitizedBase = sanitizedRemoteToolWireName(for: toolName)
        var candidate = sanitizedBase
        var suffix = 2

        while usedWireNames.contains(candidate) {
            candidate = "\(sanitizedBase)_\(suffix)"
            suffix += 1
        }

        usedWireNames.insert(candidate)
        return candidate
    }

    private static func insert(
        _ binding: Binding,
        for name: String,
        into lookup: inout [String: Binding],
        overwrite: Bool = false
    ) {
        guard !name.isEmpty else {
            return
        }

        if overwrite || lookup[name] == nil {
            lookup[name] = binding
        }

        let foldedName = foldedToolWireName(name)
        if overwrite || lookup[foldedName] == nil {
            lookup[foldedName] = binding
        }
    }

    private func wireToolCallPayload(_ toolCall: [String: Any]) -> [String: Any] {
        guard var function = toolCall["function"] as? [String: Any],
              let toolName = remoteToolWireStringValue(function["name"])?.nilIfBlank else {
            return toolCall
        }

        var toolCall = toolCall
        function["name"] = wireName(forToolName: toolName)
        toolCall["function"] = function
        return toolCall
    }
}

public enum RemoteToolSchemaCompatibility {
    private static let unsupportedTopLevelKeywords: Set<String> = [
        "oneOf",
        "anyOf",
        "allOf",
        "enum",
        "not"
    ]

    public static func responsesFunctionParameters(from schema: Any) -> [String: Any]? {
        guard var object = schema as? [String: Any] else {
            return [
                "type": "object",
                "properties": [:]
            ]
        }

        var properties = object["properties"] as? [String: Any] ?? [:]
        var required = Set(requiredProperties(from: object["required"]))

        mergeTopLevelObjectSchemas(
            from: object["allOf"],
            into: &properties,
            required: &required,
            includeRequired: true
        )
        mergeTopLevelObjectSchemas(
            from: object["oneOf"],
            into: &properties,
            required: &required,
            includeRequired: false
        )
        mergeTopLevelObjectSchemas(
            from: object["anyOf"],
            into: &properties,
            required: &required,
            includeRequired: false
        )

        object["type"] = "object"
        object["properties"] = properties
        if required.isEmpty {
            object.removeValue(forKey: "required")
        } else {
            object["required"] = required.sorted()
        }
        for keyword in unsupportedTopLevelKeywords {
            object.removeValue(forKey: keyword)
        }
        return object
    }

    private static func mergeTopLevelObjectSchemas(
        from value: Any?,
        into properties: inout [String: Any],
        required: inout Set<String>,
        includeRequired: Bool
    ) {
        guard let schemas = value as? [[String: Any]] else {
            return
        }

        for schema in schemas {
            if let schemaProperties = schema["properties"] as? [String: Any] {
                for (key, value) in schemaProperties where properties[key] == nil {
                    properties[key] = value
                }
            }
            if includeRequired {
                required.formUnion(requiredProperties(from: schema["required"]))
            }
        }
    }

    private static func requiredProperties(from value: Any?) -> [String] {
        guard let values = value as? [Any] else {
            return []
        }
        return values.compactMap { value in
            (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        }
    }

    /// Sanitizes a JSON Schema for `/chat/completions` providers whose strict
    /// Codable decoders reject constructs valid in JSON Schema Draft 7+:
    ///
    /// - Union types (`"type": ["string", "null"]`) are flattened to the first
    ///   non-`null` concrete type.
    /// - Empty schemas (`{}`, valid for "accept anything") default to
    ///   `{"type": "string"}`.
    /// - Object schemas missing `properties` get an empty `properties` map so
    ///   strict decoders can materialize the object.
    ///
    /// These transforms are conservative: they make the schema more specific
    /// without changing the set of JSON values the model can produce.
    public static func chatCompletionsFunctionParameters(from schema: Any) -> Any {
        sanitizeChatCompletionsSchema(schema)
    }

    private static func sanitizeChatCompletionsSchema(_ value: Any) -> Any {
        guard var object = value as? [String: Any] else {
            return value
        }

        // Flatten union type arrays: ["string", "null"] → "string"
        if let typeArray = object["type"] as? [Any] {
            let typeStrings = typeArray.compactMap { $0 as? String }
            let resolved = typeStrings.first(where: { $0 != "null" })
                ?? typeStrings.first
            if let resolved {
                object["type"] = resolved
            }
        }

        // Recurse into nested properties
        if let properties = object["properties"] as? [String: Any] {
            object["properties"] = properties.mapValues {
                sanitizeChatCompletionsSchema($0)
            }
        }

        // Recurse into items (single-schema array form)
        if let items = object["items"] {
            let sanitized = sanitizeChatCompletionsSchema(items)
            if let sanitizedDict = sanitized as? [String: Any],
               sanitizedDict.isEmpty {
                // Empty schema {} is valid JSON Schema (accept anything) but
                // rejected by strict Codable decoders such as Apple Foundation
                // Models. Default to string, which the model can always emit.
                object["items"] = ["type": "string"]
            } else {
                object["items"] = sanitized
            }
        }

        // Fix object schemas missing properties: strict decoders require it
        if object["type"] as? String == "object",
           object["properties"] == nil {
            object["properties"] = [String: Any]()
        }

        return object
    }
}

public nonisolated func sanitizedRemoteToolWireName(
    for appToolName: String
) -> String {
    var body = ""
    var lastCharacterWasSeparator = false

    for scalar in appToolName.unicodeScalars {
        let isAllowed =
            scalar.isASCIILetterOrDigit
            || scalar == "_"
            || scalar == "-"

        if isAllowed {
            body.unicodeScalars.append(scalar)
            lastCharacterWasSeparator = false
        } else if !lastCharacterWasSeparator {
            body.append("_")
            lastCharacterWasSeparator = true
        }
    }

    let trimmedBody = body.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    if trimmedBody.isEmpty {
        return "tool"
    }

    return "tool_\(trimmedBody)"
}

private nonisolated func foldedToolWireName(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
}

private nonisolated func remoteToolWireStringValue(_ value: Any?) -> String? {
    JSONValue(jsonObject: value).flexibleStringValue
}

private extension UnicodeScalar {
    var isASCIILetterOrDigit: Bool {
        (65...90).contains(value)
            || (97...122).contains(value)
            || (48...57).contains(value)
    }
}
