//
//  DirectSubAgentRuntime+Parsing.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

private struct RequestedAgentPayloadSignature: Equatable {
    let name: String
    let profileReference: String?
    let taskID: String?
    let prompt: String?
    let modelID: String?
    let workingDirectory: String?
    let profileRole: AgentProfileRole?
    let complexity: Int?
    let isCoordinator: Bool

    init(_ payload: DirectSubAgentRuntime.RequestedAgentPayload) {
        name = payload.name
        profileReference = payload.profileReference.map(AgentProfileStore.profileReferenceKey)
        taskID = payload.taskID
        prompt = payload.prompt
        modelID = payload.requestedModelID?.lowercased()
        workingDirectory = payload.workingDirectory
        profileRole = payload.profileRole
        complexity = payload.complexity
        isCoordinator = payload.isCoordinator
    }
}

extension DirectSubAgentRuntime {
    /// Production resolver. Missing or invalid persisted profiles fail closed;
    /// the prompt builder applies the same rule and therefore exposes the same
    /// profile set the runtime accepts.
    public static func liveProfileResolver(
        for payload: RequestedAgentPayload
    ) -> AgentProfile? {
        let agents = (try? AgentProfileStore.loadRequired()) ?? []
        return agentProfile(matching: payload, in: agents)
    }

    public static func agentProfile(
        matching payload: RequestedAgentPayload,
        in agents: [AgentProfile]
    ) -> AgentProfile? {
        guard let profileReference = payload.profileReference?.nilIfBlank else {
            return nil
        }
        return AgentProfileStore.agent(matching: profileReference, in: agents)
    }

    public static func backendContext(
        for payload: RequestedAgentPayload,
        profile: AgentProfile?
    ) -> BackendContext {
        BackendContext(
            requestedName: payload.name,
            profile: profile,
            modelBinding: payload.modelBinding,
            modelSelection: payload.modelSelection,
            modelID: payload.requestedModelID,
            swiftFeatureRuntime: nil
        )
    }

    public static func requestedAgentPayloads(
        from arguments: [String: JSONValue]
    ) throws -> [RequestedAgentPayload] {
        try rejectToolOverrides(in: arguments)
        if let values = try requestedAgentBatch(from: arguments) {
            if try containsRootAgentArguments(in: arguments) {
                throw DirectSubAgentRuntimeError.invalidArgument(
                    "agent.create cannot mix root agent fields with the agents batch; "
                        + "put every agent field inside agents"
                )
            }
            return try values.enumerated().map { offset, value in
                try requestedAgentPayload(from: value, fallbackIndex: offset)
            }
        }

        guard !arguments.isEmpty else {
            throw DirectSubAgentRuntimeError.missingArgument("prompt or agents")
        }

        return [
            try requestedAgentPayload(
                from: .object(arguments),
                fallbackIndex: 0
            )
        ]
    }

    public static func requestedAgentPayload(
        from value: JSONValue,
        fallbackIndex: Int
    ) throws -> RequestedAgentPayload {
        guard case let .object(object) = value else {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "every agent.create agents item must be an object"
            )
        }
        try rejectToolOverrides(in: object)

        return RequestedAgentPayload(
            name: try resolvedAgentString(
                ["name", "title"],
                field: "name",
                in: object
            ) ?? "sub-agent-\(fallbackIndex + 1)",
            profileReference: try resolvedAgentString(
                [
                    "profile", "agent", "agentName", "agent_name", "agentID", "agent_id",
                    "profileName", "profile_name",
                ],
                field: "profile",
                in: object,
                comparisonKey: AgentProfileStore.profileReferenceKey
            ),
            taskID: try resolvedAgentString(
                ["taskID", "task_id"],
                field: "taskID",
                in: object
            ),
            prompt: try resolvedAgentString(
                ["prompt", "message", "initialPrompt", "initial_prompt"],
                field: "prompt",
                in: object
            ),
            modelID: try resolvedAgentString(
                ["model", "modelID", "model_id"],
                field: "model",
                in: object,
                comparisonKey: { $0.lowercased() }
            ),
            workingDirectory: try resolvedAgentString(
                ["workingDirectory", "working_directory"],
                field: "workingDirectory",
                in: object
            ),
            profileRole: try resolvedAgentProfileRole(in: object),
            complexity: try resolvedAgentComplexity(in: object),
            coordinator: try resolvedAgentCoordinator(in: object)
        )
    }

    /// Parses `coordinator` with ``firstBool(_:in:)``, like the other boolean
    /// arguments of the sub-agent tools: a boolean, a string such as `true`,
    /// `1`, `yes`, `false`, `0`, `no`, or a number (nonzero is true). An absent
    /// key is `false`; a present key that ``firstBool(_:in:)`` cannot interpret
    /// (`null`, an array, an object, any other string) is rejected so the flag
    /// that grants the delegated coordinator role never falls back to `false`
    /// silently. An empty or blank string (`"coordinator": ""`) is one of
    /// those: it is rejected, not read as `false`.
    private static func resolvedAgentCoordinator(
        in arguments: [String: JSONValue]
    ) throws -> Bool {
        guard arguments["coordinator"] != nil else {
            return false
        }
        guard let coordinator = firstBool(["coordinator"], in: arguments) else {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "agent.create coordinator must be a boolean"
            )
        }
        return coordinator
    }

    /// Parses `profileRole` (or `profile_role`) into one of the fixed
    /// ``AgentProfileRole`` cases. Matching is case-insensitive; unknown values
    /// are rejected so a typo cannot silently fall back to another role.
    private static func resolvedAgentProfileRole(
        in arguments: [String: JSONValue]
    ) throws -> AgentProfileRole? {
        guard let value = try resolvedAgentString(
            ["profileRole", "profile_role"],
            field: "profileRole",
            in: arguments,
            comparisonKey: { $0.lowercased() }
        ) else {
            return nil
        }
        guard let role = AgentProfileRole(rawValue: value.lowercased()) else {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "agent.create profileRole must be one of: "
                    + AgentProfileRole.allowedValuesDescription
            )
        }
        return role
    }

    /// Parses `complexity` as an integer within `TaskRecord.complexityRange`
    /// (1 to 10). A blank string counts as absent, like the other optional agent
    /// fields; any other value that is not an integer in range is rejected.
    private static func resolvedAgentComplexity(
        in arguments: [String: JSONValue]
    ) throws -> Int? {
        guard let rawValue = arguments["complexity"] else {
            return nil
        }
        if case let .string(string) = rawValue, string.nilIfBlank == nil {
            return nil
        }
        let range = TaskRecord.complexityRange
        guard let number = firstNumber(["complexity"], in: arguments),
              let complexity = Int(exactly: number),
              range.contains(complexity) else {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "agent.create complexity must be an integer from "
                    + "\(range.lowerBound) to \(range.upperBound)"
            )
        }
        return complexity
    }

    /// Resolves the canonical `agents` batch and its legacy `items` alias
    /// without making dictionary-order-dependent choices. Object values retain
    /// the historical single-item batch compatibility.
    private static func requestedAgentBatch(
        from arguments: [String: JSONValue]
    ) throws -> [JSONValue]? {
        var candidates: [(key: String, values: [JSONValue])] = []
        for key in ["agents", "items"] {
            guard let value = arguments[key] else {
                continue
            }
            guard let values = agentBatchValues(from: value) else {
                throw DirectSubAgentRuntimeError.invalidArgument(
                    "agent.create \(key) must be an array of agent objects"
                )
            }
            candidates.append((key, values))
        }
        guard let selected = candidates.first else {
            return nil
        }
        let selectedSignatures = try agentBatchSignatures(for: selected.values)
        for candidate in candidates.dropFirst() {
            guard try agentBatchSignatures(for: candidate.values) == selectedSignatures else {
                throw DirectSubAgentRuntimeError.invalidArgument(
                    "Conflicting values for agent.create batch aliases: agents, items. "
                        + "Provide one batch or matching aliases."
                )
            }
        }
        return selected.values
    }

    private static func agentBatchSignatures(
        for values: [JSONValue]
    ) throws -> [RequestedAgentPayloadSignature] {
        try values.enumerated().map { offset, value in
            RequestedAgentPayloadSignature(
                try requestedAgentPayload(from: value, fallbackIndex: offset)
            )
        }
    }

    private static func agentBatchValues(from value: JSONValue) -> [JSONValue]? {
        switch value {
        case let .array(values):
            return values
        case let .object(object):
            return [.object(object)]
        default:
            return nil
        }
    }

    private static func containsRootAgentArguments(
        in arguments: [String: JSONValue]
    ) throws -> Bool {
        let rootKeys = [
            "name", "title",
            "profile", "agent", "agentName", "agent_name", "agentID", "agent_id",
            "profileName", "profile_name",
            "taskID", "task_id",
            "prompt", "message", "initialPrompt", "initial_prompt",
            "model", "modelID", "model_id",
            "profileRole", "profile_role",
            "complexity",
            "workingDirectory", "working_directory",
            "coordinator",
        ]
        for key in rootKeys {
            guard let value = arguments[key] else {
                continue
            }
            // `coordinator` is a boolean, not a string: whatever value it
            // carries (even false or null) is an item field misplaced at the
            // root of a batch call.
            if key == "coordinator" {
                return true
            }
            guard let string = stringValue(from: value) else {
                throw DirectSubAgentRuntimeError.invalidArgument(
                    "agent.create \(key) must be a string-compatible value"
                )
            }
            if string.nilIfBlank != nil {
                return true
            }
        }
        return false
    }

    private static func rejectToolOverrides(
        in arguments: [String: JSONValue]
    ) throws {
        let toolOverrideKeys = [
            "allowedTools", "allowed_tools", "toolNames", "tool_names",
            "toolKinds", "tool_kinds", "tools",
        ]
        if let key = toolOverrideKeys.first(where: { arguments[$0] != nil }) {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "\(key) is not supported by agent.create; delegated tools are "
                    + "resolved from the selected profile, or inherited from the "
                    + "coordinator's effective session allowlist for the same profile"
            )
        }
    }

    /// Finds a canonical field or one of its wire-compatibility aliases.
    /// Blank values are ignored so they cannot shadow an informative alias.
    /// Multiple nonblank values must have the same semantic comparison key.
    private static func resolvedAgentString(
        _ keys: [String],
        field: String,
        in arguments: [String: JSONValue],
        comparisonKey: (String) -> String = { $0 }
    ) throws -> String? {
        var candidates: [(key: String, value: String)] = []
        for key in keys {
            guard let rawValue = arguments[key] else {
                continue
            }
            guard let rawString = stringValue(from: rawValue) else {
                throw DirectSubAgentRuntimeError.invalidArgument(
                    "agent.create \(key) must be a string-compatible value"
                )
            }
            guard let value = rawString.nilIfBlank else {
                continue
            }
            candidates.append((key, value))
        }
        guard let selected = candidates.first else {
            return nil
        }
        guard candidates.dropFirst().allSatisfy({
            comparisonKey($0.value) == comparisonKey(selected.value)
        }) else {
            throw DirectSubAgentRuntimeError.invalidArgument(
                "Conflicting values for agent.create \(field) aliases: "
                    + candidates.map(\.key).joined(separator: ", ")
                    + ". Provide one value or matching aliases."
            )
        }
        return selected.value
    }

    public static func normalizedToolRequest(
        for toolCall: DirectAgentToolCall
    ) -> ToolRequest {
        let request = ToolRequest(
            name: toolCall.name,
            arguments: jsonArguments(from: toolCall.argumentsObject)
        )
        return SubAgentToolRequestCompatibility.normalize(request) ?? request
    }

    public static func jsonArguments(
        from object: [String: Any]
    ) -> [String: JSONValue] {
        object.mapValues(jsonValue(from:))
    }

    public static func jsonValue(from value: Any) -> JSONValue {
        JSONValue(jsonObject: value)
    }

    static let singularAgentIdentifierKeys = [
        "id", "agentID", "agent_id", "taskID", "task_id", "name", "agent"
    ]
    static let pluralAgentIdentifierKeys = ["ids", "agentIDs", "agent_ids", "names"]

    public static func requestedAgentIdentifiers(
        from arguments: [String: JSONValue]
    ) -> [String] {
        var identifiers: [String] = []
        if let id = firstString(singularAgentIdentifierKeys, in: arguments)?.nilIfBlank {
            identifiers.append(id)
        }
        identifiers.append(contentsOf: firstStringList(pluralAgentIdentifierKeys, in: arguments) ?? [])

        var seen = Set<String>()
        return identifiers.compactMap { identifier in
            let trimmedIdentifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedIdentifier.isEmpty,
                  seen.insert(trimmedIdentifier).inserted else {
                return nil
            }
            return trimmedIdentifier
        }
    }

    public static func firstString(
        _ keys: [String],
        in arguments: [String: JSONValue]
    ) -> String? {
        DirectArgumentValues.firstString(keys, in: arguments, convert: stringValue(from:))
    }

    private static func stringValue(from value: JSONValue) -> String? {
        switch value {
        case let .string(string):
            return string
        case let .number(number):
            // Render whole numbers without a trailing ".0" so an id like
            // 3 becomes "3" instead of "3.0".
            if number.isFinite,
               number == number.rounded(),
               let integer = Int64(exactly: number) {
                return String(integer)
            }
            return String(number)
        case let .bool(bool):
            return bool ? "true" : "false"
        default:
            return nil
        }
    }

    public static func firstNumber(
        _ keys: [String],
        in arguments: [String: JSONValue]
    ) -> Double? {
        for key in keys {
            guard let value = arguments[key] else {
                continue
            }
            switch value {
            case let .number(number):
                return number.isFinite ? number : nil
            case let .string(string):
                guard let number = Double(string.trimmingCharacters(in: .whitespacesAndNewlines)),
                      number.isFinite else {
                    continue
                }
                return number
            default:
                continue
            }
        }
        return nil
    }

    public static func firstBool(
        _ keys: [String],
        in arguments: [String: JSONValue]
    ) -> Bool? {
        for key in keys {
            guard let value = arguments[key] else {
                continue
            }
            switch value {
            case let .bool(bool):
                return bool
            case let .string(string):
                switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "true", "1", "yes":
                    return true
                case "false", "0", "no":
                    return false
                default:
                    continue
                }
            case let .number(number):
                guard number.isFinite else { continue }
                return number != 0
            default:
                continue
            }
        }
        return nil
    }

    public static func firstStringList(
        _ keys: [String],
        in arguments: [String: JSONValue]
    ) -> [String]? {
        DirectArgumentValues.firstStringList(keys, in: arguments) { value in
            if case let .string(string) = value { return string }
            return nil
        }
    }
}
