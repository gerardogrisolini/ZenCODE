//
//  DS4GeneratedOutputParser+ToolCalls.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import ToolCore

extension DS4GeneratedOutputParser {
    // MARK: - Tool calls

    func makeToolCalls() -> ([DirectAgentToolCall], [DS4ToolCallReplay]) {
        var toolCalls: [DirectAgentToolCall] = []
        var replays: [DS4ToolCallReplay] = []
        var usedIDs = Set<String>()
        for call in tool.calls {
            var arguments: [String: JSONValue] = [:]
            var ordered: [(key: String, value: JSONValue)] = []
            for argument in call.arguments where arguments[argument.name] == nil {
                let value = argumentValue(argument, toolName: call.name)
                arguments[argument.name] = value
                ordered.append((argument.name, value))
            }
            var id = Self.makeCallID()
            while usedIDs.contains(id) {
                id = Self.makeCallID()
            }
            usedIDs.insert(id)
            toolCalls.append(
                DirectAgentToolCall(
                    id: id,
                    name: call.name,
                    argumentsObject: arguments.mapValues(\.jsonObject),
                    argumentsJSON: JSONValue.object(arguments).compactString(sortedKeys: true)
                )
            )
            replays.append(DS4ToolCallReplay(name: call.name, argumentsJSON: DS4JSONText.object(ordered)))
        }
        return (toolCalls, replays)
    }

    private static func makeCallID() -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "call_" + hex.prefix(16)
    }

    /// Interprets one raw argument value.
    ///
    /// - DSML `string="true"`: text, with the closing-tag escape undone.
    /// - DSML `string="false"` (or missing): JSON when valid, otherwise the raw
    ///   text; a parameter declared `string` keeps text unless the value is a
    ///   JSON string literal.
    /// - GLM/Qwen: text unless the value is a valid non-string JSON value
    ///   (number, boolean, null, object, array) and the parameter is not
    ///   declared `string` (ds4_server.c qwen_param_value_is_json and
    ///   qwen_param_declared_string). Text has the closing-tag escape undone.
    /// - Mistral: a JSON string is its decoded text; any other value is its
    ///   decoded JSON (the raw text when Foundation rejects it), handled like
    ///   DSML `string="false"` for a parameter declared `string`.
    private func argumentValue(_ argument: DS4ToolCallStreamParser.Argument, toolName: String) -> JSONValue {
        let declared = parameterTypes[toolName]?[argument.name]
        switch syntax {
        case .mistral5:
            if argument.markedString {
                return .string(argument.rawValue)
            }
            let decoded = DS4JSONText.decodeValue(argument.rawValue)
            if declared == .string {
                if case let .string(text) = decoded {
                    return .string(text)
                }
                return .string(argument.rawValue)
            }
            return decoded ?? .string(argument.rawValue)
        case .dsml, .dsml41:
            if argument.markedString {
                return .string(DS4ToolTextEscaping.unescape(argument.rawValue, closingTag: syntax.parameterCloseMarker))
            }
            let decoded = DS4JSONText.decodeValue(argument.rawValue)
            if declared == .string {
                if case let .string(text) = decoded {
                    return .string(text)
                }
                return .string(argument.rawValue)
            }
            return decoded ?? .string(argument.rawValue)
        case .glm, .qwen:
            if declared != .string, let decoded = DS4JSONText.decodeValue(argument.rawValue) {
                if case .string = decoded {
                    // A quoted value is text, quotes included.
                } else {
                    return decoded
                }
            }
            return .string(DS4ToolTextEscaping.unescape(argument.rawValue, closingTag: syntax.parameterCloseMarker))
        }
    }
}
