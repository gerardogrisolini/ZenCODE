//
//  TerminalChat+SubAgents+Presentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalChat {
    /// Formats the replaceable reasoning value with the coordinator's Markdown
    /// and muted thinking styles, bounded by the existing overview width.
    nonisolated static func renderSubAgentThinkingMarkdown(
        _ source: String,
        standardErrorIsTerminal: Bool = AgentOutput.standardErrorIsTerminal
    ) -> String? {
        let sanitized = TerminalTranscriptRendering.panelSafeText(source, preservingTabs: true)
        guard !sanitized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        var formatter = TerminalMarkdownStreamFormatter(
            isEnabled: standardErrorIsTerminal,
            renderWidth: TerminalSubAgentOverviewLayout.overviewWrapWidth(indentation: 3),
            removesUnbalancedStrongMarkers: true
        )
        let rendered = formatter.consume(sanitized) + formatter.finish()
        // Markdown entities can decode to controls too. Reapply the safety
        // boundary after parsing, allowing only SGR for the thinking style pass.
        return TerminalChatTextFormatting.renderThoughtMarkdown(
            TerminalTranscriptRendering.panelSafeText(rendered, preservingSGR: true),
            standardErrorIsTerminal: standardErrorIsTerminal
        )
    }
}
