//
//  ModelThinkingSupport+MetadataKeys.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

extension ModelThinkingSupport.MetadataDetector {
    func thinkingSelections(
        from value: Any
    ) -> [ThinkingSelection] {
        if let string = value as? String {
            return thinkingSelection(from: string).map { [$0] } ?? []
        }

        if let strings = value as? [String] {
            return strings.compactMap(thinkingSelection)
        }

        if let array = value as? [Any] {
            return array.flatMap(thinkingSelections)
        }

        return []
    }

    func firstThinkingSelection(
        from value: Any
    ) -> ThinkingSelection? {
        thinkingSelections(from: value).first
    }

    func thinkingSelection(
        from value: String
    ) -> ThinkingSelection? {
        let normalizedValue = normalizedToken(value)
        switch normalizedValue {
        case "on", "enabled", "enable", "true", "auto":
            return .enabled
        case "off", "none", "false", "disabled", "disable":
            return .off
        case "max":
            return .max
        default:
            return ThinkingSelection(rawValue: normalizedValue)
        }
    }

    func isEffortSelection(
        _ selection: ThinkingSelection
    ) -> Bool {
        switch selection {
        case .minimal, .low, .medium, .high, .xhigh, .max, .ultra:
            return true
        case .off, .enabled:
            return false
        }
    }

    func isThinkingKey(
        _ key: String
    ) -> Bool {
        let normalizedKey = normalizedToken(key)
        return normalizedKey == "reasoning"
            || normalizedKey == "thinking"
            || normalizedKey == "enablethinking"
            || normalizedKey == "supportsthinking"
            || normalizedKey == "reasoningcontent"
            || normalizedKey == "reasoningdetails"
    }

    func isEffortKey(
        _ key: String
    ) -> Bool {
        let normalizedKey = normalizedToken(key)
        return normalizedKey == "effort"
            || normalizedKey == "efforts"
            || normalizedKey == "supportedefforts"
            || normalizedKey == "reasoningeffort"
            || normalizedKey == "reasoningefforts"
            || normalizedKey == "thinkingeffort"
            || normalizedKey == "thinkingefforts"
            || normalizedKey == "effortlevels"
            || normalizedKey == "reasoningeffortlevels"
            || normalizedKey == "supportsreasoningeffort"
    }

    func isPreserveThinkingKey(
        _ key: String
    ) -> Bool {
        let normalizedKey = normalizedToken(key)
        return normalizedKey == "preservethinking"
            || normalizedKey == "supportspreservethinking"
    }

    func isThinkingSelectionListKey(
        _ key: String
    ) -> Bool {
        let normalizedKey = normalizedToken(key)
        return normalizedKey == "availableselections"
            || normalizedKey == "thinkingselections"
            || normalizedKey == "thinkingoptions"
            || normalizedKey == "options"
            || normalizedKey == "selections"
    }

    func isDefaultThinkingSelectionKey(
        _ key: String
    ) -> Bool {
        let normalizedKey = normalizedToken(key)
        return normalizedKey == "defaultselection"
            || normalizedKey == "defaultthinkingselection"
            || normalizedKey == "defaulteffort"
            || normalizedKey == "defaultreasoningeffort"
            || normalizedKey == "defaultenabled"
            || normalizedKey == "default"
    }

    func isModelIdentifierKey(
        _ key: String
    ) -> Bool {
        let normalizedKey = normalizedToken(key)
        return normalizedKey == "id"
            || normalizedKey == "model"
            || normalizedKey == "modelid"
            || normalizedKey == "name"
            || normalizedKey == "modeltype"
            || normalizedKey == "architectures"
            || normalizedKey == "architecture"
    }

    func isKnownThinkingModelIdentifier(
        _ value: String
    ) -> Bool {
        let normalizedValue = normalizedToken(value)
        return normalizedValue.contains("qwen3")
            || normalizedValue.contains("qwq")
            || normalizedValue.contains("gemma4")
            || normalizedValue.contains("reasoning")
            || normalizedValue.contains("thinking")
            || normalizedValue.contains("deepseekr1")
            || normalizedValue.contains("cosmosreason")
            || normalizedValue.contains("gptoss")
            || normalizedValue.contains("nemotronreasoning")
            || normalizedValue.contains("nemotroncontentreasoning")
            || normalizedValue.contains("nemotronsuper")
            || normalizedValue.contains("nemotronultra")
            || normalizedValue.contains("nemotronnano")
            || normalizedValue.contains("nemotron3super")
            || normalizedValue.contains("nemotron3ultra")
            || normalizedValue.contains("nemotron3nano")
    }

    func containsPreserveThinkingReference(
        _ value: String
    ) -> Bool {
        normalizedToken(value).contains("preservethinking")
    }

    func containsEnableThinkingReference(
        _ value: String
    ) -> Bool {
        normalizedToken(value).contains("enablethinking")
    }

    func truthy(
        _ value: Any
    ) -> Bool {
        let jsonValue = JSONValue(jsonObject: value)

        if let bool = jsonValue.flexibleBoolValue {
            return bool
        }

        if let string = jsonValue.stringValue {
            let normalizedString = normalizedToken(string)
            return normalizedString == "true"
                || normalizedString == "enabled"
                || normalizedString == "supported"
                || normalizedString == "yes"
                || normalizedString == "1"
                || normalizedString.contains("reasoning")
                || normalizedString.contains("thinking")
                || normalizedString.contains("enablethinking")
        }

        if let array = value as? [Any] {
            return !array.isEmpty
        }

        if let dictionary = value as? [String: Any] {
            return !dictionary.isEmpty
        }

        return false
    }

    func normalizedToken(
        _ value: String
    ) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: " ", with: "")
    }
}
