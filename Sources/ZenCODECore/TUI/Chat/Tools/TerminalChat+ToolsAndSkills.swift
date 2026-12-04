//
//  TerminalChat+ToolsAndSkills.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChat {
    /// `/tools`: `/tools logs` opens the viewer of the recent tool execution
    /// logs (``handleToolLogsCommand()``); everything else
    /// is an adapter of ``ChatSessionController/runToolsCommand(line:)``.
    public func handleToolsCommand(_ command: String) async {
        let rawArguments = Self.slashCommandArguments(
            from: command,
            commandPrefix: "/tools"
        )

        if ChatSessionController.isToolLogsRequest(rawArguments) {
            await handleToolLogsCommand()
            return
        }

        await writeSessionNotices(await chatSession.runToolsCommand(line: command).notices)
    }

    /// Adapter of ``ChatSessionController/applyToolSelectionCommand(keys:)``;
    /// an applied selection has printed the active tools
    /// (``selectionDidApply(_:command:)``).
    public func applyToolSelection(_ selectedKeys: Set<String>) async {
        await writeSessionNotices(
            await chatSession.applyToolSelectionCommand(keys: selectedKeys).notices
        )
    }

    public func printToolSelectionStatus() async {
        await writeSessionNotice(.activeTools(await chatSession.activeToolsSummary()))
    }

    public nonisolated static func toolCheckboxItems(
        items: [TerminalToolSelectionItem]
    ) -> [TerminalCheckboxMenuItem<String>] {
        items.map { item in
            TerminalCheckboxMenuItem(
                value: item.key,
                title: item.title,
                detail: item.detail,
                groupTitle: item.groupTitle
            )
        }
    }

    public func toolSelectionItems(
        additionalDescriptors: [DirectToolDescriptor] = []
    ) async -> [TerminalToolSelectionItem] {
        await chatSession.toolSelectionItems(
            additionalDescriptors: additionalDescriptors
        )
    }

    public func applyInitialAgentSelectionIfNeeded() async {
        await chatSession.applyInitialAgentSelectionIfNeeded()
    }

    public func applyInitialSkillSelectionIfNeeded() throws {
        try chatSession.applyInitialSkillSelectionIfNeeded()
    }
}
