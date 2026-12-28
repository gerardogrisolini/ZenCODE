//
//  ZenThoughtView.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  A block of model reasoning, like the terminal's thinking section.
//

import Foundation
import SwiftUI
import ZenAppTheme
import ZenCODECore

/// A block of model reasoning in the terminal's muted thinking color, titled
/// "Thinking". An open block shows its reasoning; a closed one shows a one-line
/// preview.
///
/// The reasoning is Markdown, as the terminal renders it: its source goes
/// through the shared ``ThinkingMarkdownSource`` (``ThinkingMarkdownSource/normalized(_:)``)
/// and the installed ``ZenMarkdownRenderer`` draws it in the thinking tone
/// (``ZenPalette/thinkingTone``): the Markdown emphasis of a response, with
/// muted colors for headings, links, and code. It is one size smaller than the
/// title (``ZenFonts/detail``), in the preview too. The title is bold, as the
/// name of a tool.
///
/// Which block is open is up to the caller: ``ZenThoughtExpansion`` keeps at
/// most one open per transcript, so a block stays open when its reasoning
/// ends, until a later block opens. The title toggles the block when the
/// caller passes `onToggleExpansion`; without it the title is static.
public struct ZenThoughtView: View {
    private let text: String
    private let isStreaming: Bool
    private let isExpanded: Bool
    private let onToggleExpansion: (() -> Void)?

    @Environment(\.zenPalette) private var palette
    @Environment(\.zenMarkdownRenderer) private var renderer

    /// - Parameters:
    ///   - text: The Markdown source of the reasoning.
    ///   - isStreaming: `true` while the model is still reasoning.
    ///   - isExpanded: `true` while the block shows its reasoning instead of
    ///     the one-line preview.
    ///   - onToggleExpansion: Called when the title is clicked; `nil` leaves
    ///     the title static.
    public init(text: String, isStreaming: Bool, isExpanded: Bool, onToggleExpansion: (() -> Void)? = nil) {
        self.text = text
        self.isStreaming = isStreaming
        self.isExpanded = isExpanded
        self.onToggleExpansion = onToggleExpansion
    }

    public var body: some View {
        let source = ThinkingMarkdownSource.normalized(
            ZenTranscriptText.bounded(text, limit: ZenTranscriptText.longTextLimit)
        )
        let title = self.title(preview: isExpanded ? nil : renderer.preview(source, isStreaming: isStreaming))
        VStack(alignment: .leading, spacing: 4) {
            if let onToggleExpansion {
                Button(action: onToggleExpansion) {
                    title
                }
                .buttonStyle(.plain)
                .accessibilityHint(isExpanded ? "Collapses the reasoning" : "Expands the reasoning")
            } else {
                title
            }

            if isExpanded, !source.isEmpty {
                renderer.render(source, isStreaming: isStreaming)
                    .environment(\.zenPalette, palette.thinkingTone)
                    .environment(\.zenTranscriptFont, ZenFonts.detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 18)
            }
        }
    }

    /// The title of the block: the disclosure chevron, "Thinking", the
    /// streaming indicator, and the preview of a closed block.
    private func title(preview: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            ZenDisclosureChevron(isExpanded: isExpanded)
            Text("Thinking")
                .bold()
                .layoutPriority(1)
            if isStreaming {
                ZenStreamingIndicator(color: palette.thinking)
            }
            if let preview {
                Text(preview)
                    .font(ZenFonts.detail)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // With the spacing of the stack, the two characters of
                    // `ZenFonts.detail` between the name of a tool and its target.
                    .padding(.leading, 8)
            }
        }
        .font(ZenFonts.mono)
        .foregroundStyle(palette.thinking)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

#Preview("Thought") {
    VStack(alignment: .leading, spacing: 16) {
        ZenThoughtView(
            text: "The user wants collapsed tool calls.\nI should check the render coordinator first.",
            isStreaming: true,
            isExpanded: true
        )
        ZenThoughtView(
            text: "The overview is fenced after the final response.\nNothing else to change.",
            isStreaming: false,
            isExpanded: false
        )
    }
    .padding()
    .frame(width: 520)
}
