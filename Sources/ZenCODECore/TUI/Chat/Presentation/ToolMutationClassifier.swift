//
//  ToolMutationClassifier.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

/// Classifies tool names by whether they change files, so the terminal can
/// show the source of a change, and by whether they may have changed the
/// working tree, so the terminal and the macOS app refresh the git summary.
public enum ToolMutationClassifier {
    /// Whether `toolName` (surrounding whitespace ignored) is a tool that
    /// writes, edits, moves, or deletes files.
    public static func isFileMutationTool(_ toolName: String) -> Bool {
        switch normalizedMutationToolName(toolName) {
        case "local.write", "local.append", "local.replace",
             "local.edit", "local.multiEdit", "local.applyPatch",
             "local.delete", "local.move", "local.mkdir":
            return true
        default:
            return false
        }
    }

    /// Whether the working tree may differ after `toolName` (surrounding
    /// whitespace ignored) ran, so the git summary must be read again: every
    /// tool except the core ones that only read. A command (`local.exec`,
    /// `exec.job`), a feature or MCP tool, a sub-agent tool, and an unknown
    /// name may all have changed files, as for the live file artifacts of the
    /// turn.
    public static func mayChangeWorkingTree(_ toolName: String) -> Bool {
        !DirectToolCatalog.coreReadOnlyToolNames.contains(normalizedMutationToolName(toolName))
    }

    static func normalizedMutationToolName(_ toolName: String) -> String {
        toolName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
