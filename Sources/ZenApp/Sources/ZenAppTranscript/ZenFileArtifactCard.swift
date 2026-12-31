//
//  ZenFileArtifactCard.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  One file artifact as a card of the artifacts sidebar, like the file rows
//  of Xcode's navigators: the file name and its folder, the counts, and the
//  explanation and diff behind a disclosure, collapsed at first. A card the
//  operator did not open yet stands out until it opens.
//

import Foundation
import SwiftUI
import ToolCore
import ZenAppTheme

/// One file artifact of the artifacts sidebar. The header shows the
/// disclosure chevron, the status icon, the file name with its folder dimmed
/// after it, and the line counts (or `binary`); the agent that produced the
/// artifact follows when it was a sub-agent. The card starts collapsed: the
/// header reveals the explanation and the diff, or why there is no diff (every
/// card opens). While the card is unread (`readed` is `false`) it carries a
/// border in the soft orange of the composer's, and `Unread` as its accessibility
/// value; opening it is what reads it, and the card tells its owner through
/// `onOpen`.
public struct ZenFileArtifactCard: View {
    private let artifact: FileChangeArtifact
    private let agentID: String?
    private let readed: Bool
    private let onOpen: (() -> Void)?

    @State private var isExpanded = false
    @Environment(\.zenPalette) private var palette

    /// - Parameters:
    ///   - artifact: The file artifact.
    ///   - agentID: The sub-agent that produced the artifact, or `nil` for
    ///     the coordinator.
    ///   - readed: Whether the operator opened the artifact. `true` by
    ///     default: a card whose owner does not track reading never shows as
    ///     unread. The card does not remember it: the owner passes it.
    ///   - onOpen: Runs each time the card goes from closed to open, not when
    ///     it closes; the owner marks the artifact read in it.
    public init(
        artifact: FileChangeArtifact,
        agentID: String?,
        readed: Bool = true,
        onOpen: (() -> Void)? = nil
    ) {
        self.artifact = artifact
        self.agentID = agentID
        self.readed = readed
        self.onOpen = onOpen
    }

    public var body: some View {
        let explanation = ZenFileArtifactPresentation.explanation(of: artifact)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    ZenFileArtifactPresentation.toggle(&isExpanded, onOpen: onOpen)
                }
            } label: {
                header
            }
            .buttonStyle(.plain)
            .help(artifact.absolutePath)
            .accessibilityValue(Text(ZenFileArtifactPresentation.accessibilityValue(readed: readed)))

            if let agent = agentID.flatMap({ ZenTranscriptText.inline($0, limit: 120) }) {
                Text(AttributedString.zen([
                    ZenTextRun(text: "agent: ", color: palette.textMuted),
                    ZenTextRun(text: agent, color: palette.inlineCodeForeground),
                ]))
                .font(ZenFonts.transcript)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.leading, Self.detailIndent)
            }

            if isExpanded {
                ZenFileArtifactDetails(artifact: artifact, explanation: explanation)
                    .padding(.leading, Self.detailIndent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .zenContentCard(cornerRadius: 10, padding: 10)
        .overlay {
            // The border of an unread card, in the composer's color, over the
            // card's own: the only mark of the unread state, so it moves
            // nothing.
            if !readed {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.promptBorder.opacity(0.6), lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(.snappy(duration: 0.2), value: readed)
    }

    /// The indent of the lines under the header: past the disclosure
    /// chevron.
    private static let detailIndent: CGFloat = 18

    /// The header row: the disclosure chevron, the status icon, the name and
    /// folder on one line, and the counts.
    private var header: some View {
        let path = Self.nameAndDirectory(of: ZenFileChangeFormatting.displayPath(of: artifact))
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            ZenDisclosureChevron(isExpanded: isExpanded)
            ZenFileArtifactStatusIcon(status: artifact.status)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(ZenTranscriptText.inline(path.name, limit: 1_000) ?? "")
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.filePath)
                    .layoutPriority(1)
                if let directory = path.directory.flatMap({ ZenTranscriptText.inline($0, limit: 1_000) }) {
                    Text(directory)
                        .foregroundStyle(palette.textMuted)
                }
            }
            .font(ZenFonts.transcript)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            if artifact.hasLineCounts {
                Text(AttributedString.zen([
                    ZenTextRun(text: "+\(artifact.additions)", color: palette.fileAddition),
                    ZenTextRun(text: " −\(artifact.deletions)", color: palette.fileDeletion),
                ]))
                .font(ZenFonts.transcript)
                .fixedSize()
            }
            if artifact.isBinary {
                Text("binary")
                    .font(ZenFonts.transcript)
                    .foregroundStyle(palette.fileMetadata)
                    .fixedSize()
            }
        }
        .contentShape(Rectangle())
    }

    /// The file name of `path` (its last component) and the folder before
    /// it; `nil` folder for a bare name. A path without a name (`/`) is the
    /// name itself.
    static func nameAndDirectory(of path: String) -> (name: String, directory: String?) {
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != "/" else { return (path, nil) }
        let directory = (path as NSString).deletingLastPathComponent
        return (name, directory.isEmpty ? nil : directory)
    }
}

/// A 32-line Swift file for the preview, `line` being its sixteenth line.
private func previewLongFile(changing line: String) -> String {
    var lines = (1...29).map { "    var value\($0) = \($0)" }
    lines.insert(line, at: 14)
    return (["struct Settings {"] + lines + ["}"]).joined(separator: "\n") + "\n"
}

#Preview("File artifact cards") {
    VStack(alignment: .leading, spacing: 12) {
        ZenFileArtifactCard(
            artifact: FileChangeArtifact(
                absolutePath: "/tmp/project/Sources/App/App.swift",
                displayPath: "Sources/App/App.swift",
                status: .modified,
                additions: 1,
                deletions: 1,
                oldText: "let a = 1\nlet b = 2\nlet c = 3\n",
                newText: "let a = 1\nlet b = 20\nlet c = 3\n",
                explanation: "Raised the default."
            ),
            agentID: nil
        )
        ZenFileArtifactCard(
            artifact: FileChangeArtifact(
                absolutePath: "/tmp/project/Sources/App/Settings.swift",
                displayPath: "Sources/App/Settings.swift",
                status: .modified,
                additions: 1,
                deletions: 1,
                // A long file with one changed line in the middle: its card
                // offers the whole-file button.
                oldText: previewLongFile(changing: "    var retries = 3"),
                newText: previewLongFile(changing: "    var retries = 5"),
                explanation: "Raised the retry count."
            ),
            agentID: nil
        )
        ZenFileArtifactCard(
            artifact: FileChangeArtifact(
                absolutePath: "/tmp/project/README.md",
                displayPath: "README.md",
                status: .added,
                additions: 2,
                newText: "# Project\nNotes\n"
            ),
            agentID: "agent_132dd052"
        )
        ZenFileArtifactCard(
            artifact: FileChangeArtifact(
                absolutePath: "/tmp/project/Assets/logo.png",
                displayPath: "Assets/logo.png",
                status: .deleted,
                hasLineCounts: false,
                isBinary: true
            ),
            agentID: nil
        )
    }
    .padding()
    .frame(width: 420)
}
