//
//  ZenFileArtifactPresentation.swift
//  ZenApp
//
//  The presentation the sidebar's artifact cards share: the status icon, the
//  disclosure, what it reveals (explanation and diff, or why there is no
//  diff), and how an unread card shows.
//

import Foundation
import SwiftUI
import ToolCore
import ZenAppTheme

/// The presentation a file artifact's sidebar card shares with its parts: the
/// status icon and its color, and what a disclosure can reveal.
enum ZenFileArtifactPresentation {
    /// The SF Symbol of an artifact status.
    static func icon(for status: FileChangeArtifact.Status) -> String {
        switch status {
        case .added: "plus.square"
        case .modified: "pencil.line"
        case .deleted: "minus.square"
        case .unknown: "questionmark.square.dashed"
        @unknown default: "questionmark.square.dashed"
        }
    }

    /// The palette color of an artifact status icon.
    static func iconColor(for status: FileChangeArtifact.Status, in palette: ZenPalette) -> Color {
        switch status {
        case .added: palette.fileAddition
        case .modified: palette.fileCount
        case .deleted: palette.fileDeletion
        case .unknown: palette.fileMetadata
        @unknown default: palette.fileMetadata
        }
    }

    /// The explanation of an artifact, when it is not blank.
    static func explanation(of artifact: FileChangeArtifact) -> String? {
        ZenTranscriptText.nonBlank(artifact.explanation)
    }

    /// The body of a binary file's detail, as the terminal's artifacts panel
    /// words it.
    static let binaryMessage = "Binary file: no diff to show."
    /// The body of the detail of a file without a diff to show, as the
    /// terminal's artifacts panel words it.
    static let noDiffMessage = "No diff to show for this file."

    /// What the detail says in place of a diff the artifact does not have:
    /// ``binaryMessage`` for a binary file, ``noDiffMessage`` otherwise.
    static func diffUnavailableMessage(for artifact: FileChangeArtifact) -> String {
        artifact.isBinary ? binaryMessage : noDiffMessage
    }

    /// The accessibility value of a card: `Unread` until it was opened,
    /// nothing after.
    static func accessibilityValue(readed: Bool) -> String {
        readed ? "" : "Unread"
    }

    /// Opens a closed disclosure and closes an open one. `onOpen` runs only
    /// when the disclosure goes from closed to open, never when it closes.
    static func toggle(_ isExpanded: inout Bool, onOpen: (() -> Void)?) {
        isExpanded.toggle()
        if isExpanded {
            onOpen?()
        }
    }
}

/// The mark of a card that was not opened yet: a small dot in the accent
/// color, like the unread dot of Mail and of the terminal's artifacts panel
/// (`●`). Decorative: the card carries the state as its accessibility value
/// (``ZenFileArtifactPresentation/accessibilityValue(readed:)``).
struct ZenUnreadDot: View {
    @Environment(\.zenPalette) private var palette

    var body: some View {
        Circle()
            .fill(palette.accent)
            .frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }
}

/// The status icon of a file artifact, in its color.
struct ZenFileArtifactStatusIcon: View {
    let status: FileChangeArtifact.Status

    @Environment(\.zenPalette) private var palette

    var body: some View {
        Image(systemName: ZenFileArtifactPresentation.icon(for: status))
            .foregroundStyle(ZenFileArtifactPresentation.iconColor(for: status, in: palette))
    }
}

/// What the disclosure of a file artifact reveals: its explanation, then the
/// diff its evidence establishes (``ZenFileChangeFormatting/artifactDiff(_:)``),
/// computed only while it shows, or, when it has none, the reason
/// (``ZenFileArtifactPresentation/diffUnavailableMessage(for:)``): every card opens, even
/// one with nothing else to show. As in the terminal, the diff numbers its
/// lines in one column and colors the source in the file's language
/// (``ZenFileChangeFormatting/sourceLanguage(of:)``).
struct ZenFileArtifactDetails: View {
    let artifact: FileChangeArtifact
    /// The explanation (``ZenFileArtifactPresentation/explanation(of:)``).
    let explanation: String?

    @Environment(\.zenPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let explanation {
                Text(ZenTranscriptText.bounded(explanation, limit: 4_000))
                    .font(.callout)
                    .foregroundStyle(palette.textSecondary)
                    .textSelection(.enabled)
            }
            let language = ZenFileChangeFormatting.sourceLanguage(of: artifact)
            switch ZenFileChangeFormatting.artifactDiff(artifact) {
            case let .hunks(hunks):
                ZenDiffRowsView(hunks: hunks, language: language, lineNumbers: .source)
            case let .patch(lines):
                ZenPatchLinesView(lines: lines, language: language)
            case nil:
                Text(ZenFileArtifactPresentation.diffUnavailableMessage(for: artifact))
                    .font(.callout)
                    .foregroundStyle(palette.textMuted)
            }
        }
    }
}
