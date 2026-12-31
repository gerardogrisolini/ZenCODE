//
//  ZenFileArtifactPresentation.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The presentation the sidebar's artifact cards share: the status icon, the
//  disclosure, what it reveals (explanation and diff, or why there is no
//  diff), and how an unread card shows.
//

import Foundation
import SwiftUI
import ToolCore
import ZenAppTheme
import ZenCODECore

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

    /// What the detail says in place of a diff the artifact does not have, as
    /// the terminal's artifacts panel words it
    /// (``FileChangePresentationText/diffUnavailableMessage(for:)``).
    static func diffUnavailableMessage(for artifact: FileChangeArtifact) -> String {
        FileChangePresentationText.diffUnavailableMessage(for: artifact)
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
/// (``ZenFileChangeFormatting/sourceLanguage(of:)``). A button above the diff
/// switches between the changed lines with their context and the whole file
/// with its changes highlighted, read from disk when the button is pressed
/// (``FileChangeArtifactDiff/readingWholeFile(of:)``). The choice is the card's own: it is not
/// saved, it lasts while the card stays open, and the card opens on the
/// changed lines.
struct ZenFileArtifactDetails: View {
    let artifact: FileChangeArtifact
    /// The explanation (``ZenFileArtifactPresentation/explanation(of:)``).
    let explanation: String?

    /// Whether the card shows the whole file rather than the changed lines.
    @State private var showsWholeFile = false
    /// The whole file as read when it was asked for; `nil` when there is no
    /// file to read.
    @State private var readWholeFile: ZenArtifactDiff?
    @Environment(\.zenPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let explanation {
                Text(ZenTranscriptText.bounded(explanation, limit: 4_000))
                    .font(ZenFonts.transcript)
                    .foregroundStyle(palette.textSecondary)
                    .textSelection(.enabled)
            }
            let language = ZenFileChangeFormatting.sourceLanguage(of: artifact)
            let isWholeFile = showsWholeFile && readWholeFile != nil
            wholeFileToggle
            switch isWholeFile ? readWholeFile : ZenFileChangeFormatting.artifactDiff(artifact) {
            case let .hunks(hunks):
                ZenDiffRowsView(hunks: hunks, language: language, lineNumbers: .source)
                    // Each view starts at its preview (the rows view keeps its
                    // own "Show more" state), so the file never opens expanded.
                    .id(isWholeFile)
            case let .patch(lines):
                ZenPatchLinesView(lines: lines, language: language)
            case nil:
                Text(ZenFileArtifactPresentation.diffUnavailableMessage(for: artifact))
                    .font(ZenFonts.transcript)
                    .foregroundStyle(palette.textMuted)
            }
        }
        .onChange(of: artifact) { updateReadWholeFile() }
    }

    /// Reads the whole file while it is asked for, and drops it otherwise.
    private func updateReadWholeFile() {
        guard showsWholeFile, let complete = FileChangeArtifactDiff.readingWholeFile(of: artifact) else {
            readWholeFile = nil
            return
        }
        readWholeFile = .hunks([FileChangeLineDiff.rows(
            old: complete.oldText ?? "", new: complete.newText ?? "",
            lineLimit: ZenToolCallFormatting.diffLineLimit
        )])
    }

    /// The button above the diff that switches between the whole file and
    /// the changed lines: it names the view it switches to, in the caption
    /// style of "Show more".
    private var wholeFileToggle: some View {
        let title = showsWholeFile ? "Changes only" : "Whole file"
        let hint = showsWholeFile
            ? "Show only the changed lines with their context"
            : "Show the whole file with its changes highlighted"
        return Button {
            showsWholeFile.toggle()
            updateReadWholeFile()
        } label: {
            Label(title, systemImage: showsWholeFile ? "text.alignleft" : "doc.text")
                .font(ZenFonts.transcript.weight(.medium))
                .foregroundStyle(palette.accentCount)
        }
        .buttonStyle(.plain)
        .help(hint)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
    }
}
