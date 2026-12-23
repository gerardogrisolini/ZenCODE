//
//  TerminalSubAgentOverviewLayout+Activity.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Activity and detail rows of the terminal's sub-agent overview: the current
//  tool with its canonical rows or the thinking line with its rendered
//  paragraph, and the latest error. The inline activity and the completed
//  Markdown responses live with the layout in ZenCODERuntime.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension TerminalSubAgentOverviewLayout {
    // MARK: - Activity and detail

    static func activityLines(
        _ snapshot: DirectSubAgentRuntime.AgentSnapshot,
        toolPresentation:
            TerminalChatRenderCoordinator.SubAgentToolPresentation? = nil,
        density: Density = .full,
        standardErrorIsTerminal: Bool = AgentOutput.standardErrorIsTerminal
    ) -> [Line] {
        activityLines(
            for: snapshot,
            density: density,
            thinkingParagraphLine: { paragraph in
                TerminalChat.renderSubAgentThinkingMarkdown(paragraph, standardErrorIsTerminal: standardErrorIsTerminal)
                    .map { entryLine($0, density: density) }
            },
            toolLines: toolPresentation.map { presentation in
                { toolLines(presentation, density: density, standardErrorIsTerminal: standardErrorIsTerminal) }
            }
        )
    }

    /// Uses the canonical tool row factory, changing only the available width
    /// and the three-column placement owned by the sub-agent section.
    private static func toolLines(
        _ presentation: TerminalChatRenderCoordinator.SubAgentToolPresentation,
        density: Density,
        standardErrorIsTerminal: Bool
    ) -> [Line] {
        guard !ToolRenderingPolicy.shouldSuppressToolRendering(for: presentation.toolCall.name) else {
            return []
        }
        guard density.usesCanonicalToolRows else {
            return [
                toolFallbackLine(
                    name: presentation.toolCall.name,
                    target: ToolCallPresentation.displayToolTarget(
                        for: presentation.toolCall
                    ),
                    density: density
                )
            ]
        }

        let result: DirectAgentToolResult?
        if case let .completed(completedResult, _) = presentation.lifecycle {
            result = completedResult
        } else {
            result = nil
        }
        let wrapWidth = overviewWrapWidth(indentation: 3)
        let rows = TerminalChat.toolPresentationRows(
            for: presentation.toolCall,
            result: result,
            statusDetail: presentation.lifecycle.compactStatusDetail,
            contentInsetWidth: 0,
            // The canonical renderer reserves its own final safety column.
            columnWidth: wrapWidth + 1
        )
        let reset = TerminalStyle.reset
        var compactRows = rows.compactRows
        if density == .compact, presentation.toolCall.name == "local.multiRead",
           compactRows.count > 2, let title = compactRows.first, let status = compactRows.last {
            // File rows belong to the full overview. Keep the two rows that
            // identify the call and its outcome when the activity space is tight.
            compactRows = [title, status]
        }
        var lines = compactRows.enumerated().map { index, row in
            let text = standardErrorIsTerminal
                ? "\(TerminalChat.renderCompactToolLine(row.plainText, isTitle: index == 0))\(reset)"
                : row.plainText
            return Line.complete(text)
        }
        guard density == .full else {
            return lines
        }

        let codeLanguage = ToolLanguageHint.hint(for: presentation.toolCall)
        lines.append(contentsOf: rows.detailRows.map { row in
            Line.complete(
                standardErrorIsTerminal
                    ? TerminalChat.renderDetailedToolRow(
                        row,
                        codeLanguage: codeLanguage,
                        contentWidth: rows.detailContentWidth
                    ) + reset
                    : row.plainText
            )
        })
        return lines
    }

    static func detailLine(
        _ snapshot: DirectSubAgentRuntime.AgentSnapshot,
        density: Density = .full
    ) -> Line? {
        guard let latestError = snapshot.latestError?.nilIfBlank else {
            return nil
        }
        return entryLine(
            SubAgentPresentation.errorPrefix + InlineTextTruncation.inlineText(latestError),
            density: density
        )
    }
}
