//
//  ThinkingConfiguration+MetadataDetection.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

extension ModelThinkingSupport {
    public static func effortLevels(
        from selections: [ThinkingSelection]
    ) -> [ThinkingSelection] {
        let requestedLevels = Set(selections)
        return [.minimal, .low, .medium, .high, .xhigh, .max, .ultra].filter {
            requestedLevels.contains($0)
        }
    }

    public struct MetadataDetector {
        public var supportsThinking = false
        public var supportsEffort = false
        public var supportsPreserveThinking = false
        public var effortLevels: [ThinkingSelection] = []
        public var defaultSelection: ThinkingSelection?

        public var support: ModelThinkingSupport? {
            guard supportsThinking else {
                return nil
            }

            if supportsEffort {
                let normalizedLevels = ModelThinkingSupport.effortLevels(from: effortLevels)
                let resolvedLevels = normalizedLevels.isEmpty
                    ? [.minimal, .low, .medium, .high, .xhigh, .max]
                    : normalizedLevels
                let availableSelections = [.off] + resolvedLevels
                let resolvedDefaultSelection = defaultSelection.flatMap {
                    availableSelections.contains($0) ? $0 : nil
                } ?? (resolvedLevels.contains(.medium) ? .medium : resolvedLevels[0])

                return ModelThinkingSupport(
                    supportsThinking: true,
                    supportsReasoningEffort: true,
                    supportsPreserveThinking: supportsPreserveThinking,
                    availableSelections: availableSelections,
                    defaultSelection: resolvedDefaultSelection
                )
            }

            let availableSelections: [ThinkingSelection] = [.enabled, .off]
            let resolvedDefaultSelection = defaultSelection.flatMap {
                availableSelections.contains($0) ? $0 : nil
            } ?? .enabled

            return ModelThinkingSupport(
                supportsThinking: true,
                supportsReasoningEffort: false,
                supportsPreserveThinking: supportsPreserveThinking,
                availableSelections: availableSelections,
                defaultSelection: resolvedDefaultSelection
            )
        }

        public mutating func scan(
            _ value: Any,
            keyPath: [String] = []
        ) {
            if case .null = JSONValue(jsonObject: value) {
                return
            }

            if let dictionary = value as? [String: Any] {
                for (key, nestedValue) in dictionary {
                    scanKey(key, value: nestedValue, keyPath: keyPath)
                    scan(nestedValue, keyPath: keyPath + [key])
                }
                return
            }

            if let array = value as? [Any] {
                for item in array {
                    scan(item, keyPath: keyPath)
                }
                return
            }

            if let string = value as? String {
                scanString(string, keyPath: keyPath)
                return
            }

            if JSONValue(jsonObject: value).flexibleBoolValue == true,
               keyPath.contains(where: isThinkingKey) {
                supportsThinking = true
            }
        }

        private mutating func scanKey(
            _ key: String,
            value: Any,
            keyPath: [String]
        ) {
            let normalizedKey = normalizedToken(key)

            if isThinkingKey(normalizedKey), truthy(value) {
                supportsThinking = true
            }

            if isEffortKey(normalizedKey), truthy(value) {
                supportsThinking = true
                supportsEffort = true
                appendEffortLevels(from: value)
            }

            if isPreserveThinkingKey(normalizedKey), truthy(value) {
                supportsThinking = true
                supportsPreserveThinking = true
            }

            if normalizedKey == "supportedparameters"
                || normalizedKey == "supportedparams"
                || normalizedKey == "capabilities"
                || normalizedKey == "features" {
                scanCapabilityList(value)
            }

            if keyPath.contains(where: isThinkingKey),
               isThinkingSelectionListKey(normalizedKey) {
                scanThinkingSelectionList(value)
            }

            if keyPath.contains(where: isThinkingKey),
               isDefaultThinkingSelectionKey(normalizedKey) {
                appendDefaultSelection(from: value)
            }

            if normalizedKey == "chattemplate",
               let template = value as? String,
               template.localizedCaseInsensitiveContains("enable_thinking") {
                supportsThinking = true
            }

            if normalizedKey == "chattemplate",
               let template = value as? String,
               containsPreserveThinkingReference(template) {
                supportsThinking = true
                supportsPreserveThinking = true
            }

            if isModelIdentifierKey(normalizedKey) {
                scanModelIdentifier(value)
            }

            if isThinkingKey(normalizedKey) {
                appendEffortLevels(from: value, explicitOnly: true)
            }
        }

        private mutating func scanModelIdentifier(
            _ value: Any
        ) {
            if let string = value as? String {
                if isKnownThinkingModelIdentifier(string) {
                    supportsThinking = true
                }
                return
            }

            if let strings = value as? [String] {
                for string in strings where isKnownThinkingModelIdentifier(string) {
                    supportsThinking = true
                }
                return
            }

            if let array = value as? [Any] {
                for item in array {
                    scanModelIdentifier(item)
                }
            }
        }

        private mutating func scanCapabilityList(
            _ value: Any
        ) {
            if let strings = value as? [String] {
                for string in strings {
                    scanCapabilityString(string)
                }
                return
            }

            if let array = value as? [Any] {
                for item in array {
                    if let string = item as? String {
                        scanCapabilityString(string)
                    } else {
                        scan(item)
                    }
                }
                return
            }

            if let dictionary = value as? [String: Any] {
                for (key, nestedValue) in dictionary {
                    let normalizedKey = normalizedToken(key)
                    if isThinkingKey(normalizedKey), truthy(nestedValue) {
                        supportsThinking = true
                    }
                    if isEffortKey(normalizedKey), truthy(nestedValue) {
                        supportsThinking = true
                        supportsEffort = true
                        appendEffortLevels(from: nestedValue)
                    }
                    if isPreserveThinkingKey(normalizedKey), truthy(nestedValue) {
                        supportsThinking = true
                        supportsPreserveThinking = true
                    }
                    scan(nestedValue, keyPath: [key])
                }
            }
        }

        private mutating func scanThinkingSelectionList(
            _ value: Any
        ) {
            let selections = thinkingSelections(from: value)
            guard selections.contains(where: \.isEnabled) else {
                return
            }
            supportsThinking = true
            for selection in selections where isEffortSelection(selection) {
                appendEffortSelection(selection)
            }
        }

        private mutating func scanCapabilityString(
            _ string: String
        ) {
            let normalizedString = normalizedToken(string)
            if normalizedString == "reasoning" {
                supportsThinking = true
                supportsEffort = true
            } else if normalizedString.contains("reasoning")
                || normalizedString.contains("thinking")
                || normalizedString.contains("enablethinking") {
                supportsThinking = true
            }

            if normalizedString.contains("preservethinking") {
                supportsThinking = true
                supportsPreserveThinking = true
            }

            if normalizedString.contains("effort") {
                supportsThinking = true
                supportsEffort = true
            }

            appendEffortLevel(from: string)
        }

        private mutating func scanString(
            _ string: String,
            keyPath: [String]
        ) {
            if keyPath.contains(where: isEffortKey) {
                supportsThinking = true
                supportsEffort = true
                appendEffortLevel(from: string)
            }

            if keyPath.contains(where: isThinkingKey),
               truthy(string) {
                supportsThinking = true
            }

            if containsEnableThinkingReference(string) {
                supportsThinking = true
            }

            if containsPreserveThinkingReference(string) {
                supportsThinking = true
                supportsPreserveThinking = true
            }
        }

        /// The effort levels named by `value`: a string or, at any depth, the
        /// strings of an array. Unless `explicitOnly`, any other truthy value
        /// only says that effort is supported.
        private mutating func appendEffortLevels(from value: Any, explicitOnly: Bool = false) {
            if let string = value as? String {
                appendEffortLevel(from: string)
            } else if let array = value as? [Any] {
                for item in array {
                    appendEffortLevels(from: item, explicitOnly: explicitOnly)
                }
            } else if !explicitOnly, truthy(value) {
                supportsEffort = true
            }
        }

        private mutating func appendDefaultSelection(
            from value: Any
        ) {
            if let enabled = JSONValue(jsonObject: value).flexibleBoolValue {
                supportsThinking = true
                defaultSelection = enabled ? .enabled : .off
                return
            }

            guard let selection = firstThinkingSelection(from: value),
                  selection.isEnabled else {
                return
            }
            supportsThinking = true
            defaultSelection = selection
            if isEffortSelection(selection) {
                appendEffortSelection(selection)
            }
        }

        private mutating func appendEffortLevel(
            from value: String
        ) {
            guard let selection = thinkingSelection(from: value),
                  isEffortSelection(selection) else {
                return
            }
            appendEffortSelection(selection)
        }

        private mutating func appendEffortSelection(
            _ selection: ThinkingSelection
        ) {
            guard !effortLevels.contains(selection) else {
                return
            }
            supportsThinking = true
            supportsEffort = true
            effortLevels.append(selection)
        }
    }
}
