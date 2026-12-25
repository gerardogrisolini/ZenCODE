//
//  ACPV2SessionUpdateEncoder.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

/// Translates the `session/update` payloads the bridge produces, in ACP v1
/// shape, into the ones ACP v2 defines.
///
/// It is pure and idempotent: an update already in v2 shape comes out as it
/// went in. The diffs of a tool call are not translated here, because their v1
/// shape does not say what happened to a file: they are built in v2 shape from
/// the change evidence (``ACPV2FileDiff``).
enum ACPV2SessionUpdateEncoder {
    /// The `planId` of the one plan of a session: its task graph.
    static let taskPlanID = "tasks"

    /// The v2 form of `update`; `nil` for an update v2 does not write.
    static func encode(_ update: JSONValue) -> JSONValue? {
        guard case var .object(fields) = update,
              let kind = fields["sessionUpdate"]?.stringValue else {
            return update
        }
        switch kind {
        case "tool_call", "tool_call_update":
            // v2 has one upsert for a new call and for a change of it.
            fields["sessionUpdate"] = .string("tool_call_update")
            if let locations = fields["locations"] {
                fields["locations"] = withoutMissingLines(locations)
            }
        case "plan":
            fields["sessionUpdate"] = .string("plan_update")
            let entries = fields.removeValue(forKey: "entries") ?? .array([])
            fields["plan"] = .object([
                "type": .string("items"),
                "planId": .string(taskPlanID),
                "entries": entries
            ])
        case "available_commands_update":
            if let availableCommands = fields["availableCommands"] {
                fields["availableCommands"] = commands(availableCommands)
            }
        case "config_option_update":
            if let options = fields["configOptions"] {
                fields["configOptions"] = configOptions(options)
            }
        case "current_mode_update":
            // v2 has no session modes: a mode is a config option.
            return nil
        default:
            return update
        }
        return .object(fields)
    }

    /// The v2 form of an `availableCommands` array: every entry says it is a
    /// `command`, and its input that it takes `text`.
    static func commands(_ commands: JSONValue) -> JSONValue {
        mappingObjects(commands) { command in
            if command["type"] == nil {
                command["type"] = .string("command")
            }
            if case var .object(input)? = command["input"], input["type"] == nil {
                input["type"] = .string("text")
                command["input"] = .object(input)
            }
        }
    }

    /// The v2 form of a `configOptions` array: `configId` and `groupId`
    /// instead of `id` and `group`, a `type` on every option, and the values of
    /// a `thought_level` option from the lowest to the highest.
    static func configOptions(_ options: JSONValue) -> JSONValue {
        mappingObjects(options) { option in
            if let id = option.removeValue(forKey: "id"), option["configId"] == nil {
                option["configId"] = id
            }
            if option["type"] == nil {
                option["type"] = .string(option["currentValue"]?.boolValue == nil ? "select" : "boolean")
            }
            guard let values = option["options"] else { return }
            let grouped = mappingObjects(values) { entry in
                // Only a group holds `options` of its own.
                guard entry["options"] != nil else { return }
                if let id = entry.removeValue(forKey: "group"), entry["groupId"] == nil {
                    entry["groupId"] = id
                }
            }
            option["options"] = option["category"]?.stringValue == "thought_level"
                ? orderedByThinkingLevel(grouped)
                : grouped
        }
    }

    /// The thinking levels from the lowest to the highest
    /// (``AgentThinkingSelection``), whatever order the model's settings list
    /// them in. Values that are not all known levels keep their order.
    private static func orderedByThinkingLevel(_ values: JSONValue) -> JSONValue {
        guard case let .array(entries) = values else { return values }
        let ranked = entries.compactMap { entry -> (rank: Int, entry: JSONValue)? in
            guard let value = entry.objectValue?["value"]?.stringValue,
                  let level = AgentThinkingSelection(rawValue: value),
                  let rank = AgentThinkingSelection.allCases.firstIndex(of: level) else {
                return nil
            }
            return (rank, entry)
        }
        guard ranked.count == entries.count else { return values }
        return .array(ranked.sorted { $0.rank < $1.rank }.map(\.entry))
    }

    /// A v2 `line` starts at 1: a location without a line says none.
    private static func withoutMissingLines(_ locations: JSONValue) -> JSONValue {
        mappingObjects(locations) { location in
            if let line = location["line"]?.numberValue, line < 1 {
                location["line"] = nil
            }
        }
    }

    /// `value` with `transform` applied to every object of the array; anything
    /// else is left as it is.
    private static func mappingObjects(
        _ value: JSONValue,
        _ transform: (inout [String: JSONValue]) -> Void
    ) -> JSONValue {
        guard case let .array(entries) = value else { return value }
        return .array(entries.map { entry in
            guard case var .object(fields) = entry else { return entry }
            transform(&fields)
            return .object(fields)
        })
    }
}
