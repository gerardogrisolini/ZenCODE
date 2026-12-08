//
//  TerminalChat+FeatureManagement.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension TerminalChat {
    @discardableResult
    func runFeatureManagementTool(
        name: String,
        arguments: [String: Any]
    ) async -> Bool {
        guard let output = await executeFeatureManagementTool(
            name: name,
            arguments: arguments
        ) else {
            return false
        }
        await writeSystemMessage(Self.renderFeatureManagementToolOutput(name: name, output: output))
        return Self.featureManagementToolSucceeded(name: name, output: output)
    }

    func executeFeatureManagementTool(
        name: String,
        arguments: [String: Any]
    ) async -> String? {
        do {
            return try await featureRuntime.executeManagementTool(
                toolCall: DirectAgentToolCall(
                    id: "terminal-\(name)-\(UUID().uuidString)",
                    name: name,
                    argumentsObject: arguments,
                    argumentsJSON: jsonString(from: arguments)
                )
            )
        } catch {
            await writeFailureMessage("ZenCODE: \(error.localizedDescription)\n")
            return nil
        }
    }

    func promptFeatureYesNo(
        _ label: String,
        defaultValue: Bool
    ) async -> Bool? {
        let suffix = defaultValue ? "Y/n" : "y/N"
        while true {
            await closeDetailPanelForModalInput()
            guard let line = await Self.readLineOffActor(
                reader: interactiveReader,
                prompt: "\(label) [\(suffix)]: "
            ) else {
                return nil
            }
            switch line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "":
                return defaultValue
            case "y", "yes", "true", "1":
                return true
            case "n", "no", "false", "0":
                return false
            default:
                await writeFailureMessage("ZenCODE: answer yes or no.\n")
            }
        }
    }
}
