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

/// A block of model reasoning in the terminal's thinking color, muted and
/// italic, titled "Thinking". An open block shows its reasoning; a closed one
/// shows a one-line preview.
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

    /// - Parameters:
    ///   - text: The reasoning text.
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
        VStack(alignment: .leading, spacing: 4) {
            if let onToggleExpansion {
                Button {
                    onToggleExpansion()
                } label: {
                    title
                }
                .buttonStyle(.plain)
                .accessibilityHint(isExpanded ? "Collapses the reasoning" : "Expands the reasoning")
            } else {
                title
            }

            if isExpanded, !text.isEmpty {
                Text(ZenTranscriptText.bounded(text, limit: ZenTranscriptText.longTextLimit))
                    .italic()
                    .foregroundStyle(palette.thinking)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 18)
            }
        }
    }

    /// The title of the block: the disclosure chevron, "Thinking", the
    /// streaming indicator, and the preview of a closed block.
    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            ZenDisclosureChevron(isExpanded: isExpanded)
            Text("Thinking")
                .fontWeight(.medium)
                .layoutPriority(1)
            if isStreaming {
                ZenStreamingIndicator(color: palette.thinking)
            }
            if !isExpanded, let preview = ZenTranscriptText.firstLinePreview(text) {
                Text(preview)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .italic()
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
