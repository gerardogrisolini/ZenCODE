//
//  ZenSidebarProjectGroup.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  One project of the sidebar: its header, the rows of its open sessions, and
//  the rows of its saved ones.
//

import AppKit
import Foundation
import SwiftUI
import ZenAppControls
import ZenAppSession
import ZenAppTheme
import ZenCODECore

/// The disclosure group of one project in the sidebar: the sessions of the
/// window in its folder or in a ZenCODE worktree of its repository, then its
/// saved sessions.
struct ZenSidebarProjectGroup: View {
    let window: ZenWorkspaceWindow
    let project: ZenSidebarProject
    /// The selected session of the window.
    let session: ZenWindowSession?
    /// The filter is not blank.
    let isFiltering: Bool
    @Binding var isExpanded: Bool
    /// The saved sessions marked for deletion, of this project or another.
    @Binding var selection: ZenSavedSessionSelection?
    @Binding var pendingDeletion: ZenSavedSessionSelection?
    /// The folder of the project the sidebar asks to confirm the removal of.
    @Binding var pendingRemoval: URL?

    @Environment(\.zenPalette) private var palette

    var body: some View {
        let sessionsByTitle = Dictionary(grouping: project.sessions) { $0.sessionTitle ?? "New session" }
        let loadedNames = Set(project.sessions.compactMap { $0.currentSavedSessionName })
        let currentName = project.sessions.contains { $0 === session } ? session?.currentSavedSessionName : nil
        let deletionBlock = project.deletionBlock
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(project.sessions) { openSession in
                let title = openSession.sessionTitle ?? "New session"
                ZenOpenSessionRow(
                    session: openSession,
                    title: title,
                    worktreeName: window.worktreeName(of: openSession),
                    showsIdentifier: openSession.sessionTitle == nil || (sessionsByTitle[title]?.count ?? 0) > 1,
                    isCurrent: openSession === session,
                    focus: { window.select(openSession) },
                    // Through `/exit`, as the File menu does, so a session that
                    // is running a turn refuses it.
                    close: { openSession.run(ZenAppCommands.exit.command) }
                )
            }
            ForEach(project.saved, id: \.name) { summary in
                savedRow(
                    summary,
                    isLoaded: loadedNames.contains(summary.name),
                    isCurrent: summary.name == currentName,
                    deletionBlock: deletionBlock
                )
            }
            if project.sessions.isEmpty, project.saved.isEmpty {
                Text(isFiltering ? "No matching saved sessions" : "No sessions")
                    .font(ZenFonts.text)
                    .foregroundStyle(palette.textMuted)
            }
        } label: {
            header
        }
    }

    // MARK: - Header

    /// The folder's name, with its path when another project shares the name,
    /// and the + whose menu opens a new session there: New Session, or New
    /// Session with Worktree. The context menu of the header removes the
    /// project. For accessibility it is one element that reads the folder,
    /// with both new sessions as named actions: the + is hidden there, so
    /// pressing the header opens nothing.
    private var header: some View {
        let name = project.workspace.lastPathComponent
        let path = ZenWindowRoot.abbreviatedPath(of: project.workspace)
        let newSession = "New session in \(name)"
        return HStack(spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(ZenFonts.text)
                        .lineLimit(1)
                    if project.sharesName {
                        Text(path)
                            .font(ZenFonts.small)
                            .foregroundStyle(palette.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            } icon: {
                Image(systemName: "folder")
                    .foregroundStyle(palette.accent)
            }
            .help(path)
            Spacer(minLength: 4)
            Menu {
                Button("New Session") {
                    Task { await window.openNewSession(in: project.workspace) }
                }
                Button("New Session with Worktree") {
                    window.requestWorktreeSession(from: project.workspace)
                }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            // Not `.borderless`: AppKit draws that menu, and its + is black
            // on the dark sidebar.
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.small)
            .foregroundStyle(palette.textSecondary)
            .fixedSize()
            .help(newSession)
            .disabled(window.isClosed)
            // After `help`, which would else be read with the header.
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        // The action declared last is offered first.
        .accessibilityAction(named: "New session with worktree in \(name)") {
            window.requestWorktreeSession(from: project.workspace)
        }
        .accessibilityAction(named: newSession) {
            guard !window.isClosed else { return }
            Task { await window.openNewSession(in: project.workspace) }
        }
        // The whole row answers a right click, not only what it draws.
        .contentShape(Rectangle())
        .contextMenu {
            Button("Remove Project…", role: .destructive) {
                pendingRemoval = project.workspace
            }
            .disabled(project.removalBlock != nil)
            .help(project.removalBlock ?? "")
        }
    }

    // MARK: - Saved rows

    /// A click loads the saved session; while saved sessions of this project
    /// are selected it marks the row instead, and while those of another one
    /// are, the row waits.
    private func savedRow(
        _ summary: ChatSavedSessionSummary,
        isLoaded: Bool,
        isCurrent: Bool,
        deletionBlock: String?
    ) -> some View {
        let name = summary.name
        let workspace = project.workspace
        let isSelecting = selection?.path == project.path
        let isSelectingElsewhere = selection != nil && !isSelecting
        let isSelected = isSelecting && selection?.names.contains(name) == true
        let canShow = window.canShowSavedSession(named: name, in: workspace)
        return Button {
            if isSelecting {
                selection?.names.formSymmetricDifference([name])
            } else if NSEvent.modifierFlags.contains(.command) {
                // A ⌘-click never loads, also when nothing can be deleted.
                if deletionBlock == nil {
                    selection = ZenSavedSessionSelection(workspace: workspace, names: [name])
                }
            } else {
                window.showSavedSession(named: name, in: workspace)
            }
        } label: {
            HStack(spacing: 8) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isSelected ? palette.accent : palette.textMuted)
                        .accessibilityHidden(true)
                }
                savedLabel(summary, isLoaded: isLoaded, isCurrent: isCurrent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(savedRowHelp(name, canShow: canShow, isSelected: isSelected, deletionBlock: deletionBlock))
        .contextMenu {
            if let selection {
                if isSelected {
                    ZenDeleteSelectedButton(
                        selection: selection,
                        block: deletionBlock,
                        pendingDeletion: $pendingDeletion
                    )
                }
            } else {
                Button("Load") { window.showSavedSession(named: name, in: workspace) }
                Button("Select for Deletion") {
                    self.selection = ZenSavedSessionSelection(workspace: workspace, names: [name])
                }
                .disabled(deletionBlock != nil)
                .help(deletionBlock ?? "")
                Divider()
                Button("Delete…", role: .destructive) {
                    pendingDeletion = ZenSavedSessionSelection(workspace: workspace, names: [name])
                }
                .disabled(deletionBlock != nil)
                .help(deletionBlock ?? "")
            }
        }
        .disabled(isSelectingElsewhere || !canShow)
    }

    private func savedRowHelp(_ name: String, canShow: Bool, isSelected: Bool, deletionBlock: String?) -> String {
        guard canShow else { return ZenSidebarProject.busyHelp }
        if let selection {
            guard selection.path == project.path else { return name }
            return isSelected ? "Deselect \(name)" : "Select \(name)"
        }
        guard deletionBlock == nil else { return "Load \(name)" }
        return "Load \(name) · ⌘-click to select for deletion"
    }

    /// The checkmark tells that a session of the project has it loaded; the
    /// bold name, that the selected one does.
    private func savedLabel(_ summary: ChatSavedSessionSummary, isLoaded: Bool, isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(summary.name)
                    .font(ZenFonts.text)
                    .foregroundStyle(palette.textPrimary)
                    .fontWeight(isCurrent ? .semibold : .regular)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if isLoaded {
                    Image(systemName: "checkmark")
                        .font(ZenFonts.glyph)
                        .foregroundStyle(palette.accent)
                        .accessibilityLabel("Loaded")
                }
            }
            HStack(spacing: 0) {
                Text(summary.savedAt, format: .relative(presentation: .named))
                Text(ZenDotSeparator.text)
                Text(Self.messageCountText(summary.messageCount))
                    .foregroundStyle(palette.toolValue)
                if let modelID = summary.modelID, !modelID.isEmpty {
                    Text(ZenDotSeparator.text)
                    Text(ZenStatusFormatting.modelDisplayName(modelID))
                }
            }
            .font(ZenFonts.small)
            .foregroundStyle(palette.textMuted)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `"1 message"`, `"N messages"`.
    static func messageCountText(_ count: Int) -> String {
        count == 1 ? "1 message" : "\(count) messages"
    }
}

/// One session of a system window, identified independently of its title.
/// The current session shows a checkmark; every other one shows a button that
/// closes it with `/exit`, disabled while the session would refuse the line.
/// A session that another one guides says which, one off screen where live
/// voice listens says so, and one in a ZenCODE worktree names it.
private struct ZenOpenSessionRow: View {
    let session: ZenWindowSession
    let title: String
    /// The worktree the session works in; `nil` when it is in none.
    let worktreeName: String?
    let showsIdentifier: Bool
    let isCurrent: Bool
    let focus: () -> Void
    let close: () -> Void

    @Environment(\.zenPalette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            Button(action: focus) {
                HStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .foregroundStyle(isCurrent ? palette.accent : palette.textMuted)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(ZenFonts.text)
                            .foregroundStyle(palette.textPrimary)
                            .fontWeight(isCurrent ? .semibold : .regular)
                            .lineLimit(1)
                        if let detail {
                            Text(detail)
                                .font(ZenFonts.small)
                                .foregroundStyle(palette.textMuted)
                                .lineLimit(1)
                                // Keeps the identifier after a long name.
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(title)
            if let guide = session.guidingSession {
                let help = "Guided by \(Self.name(of: guide))"
                Image(systemName: "link")
                    .font(ZenFonts.glyph)
                    .foregroundStyle(palette.textMuted)
                    .accessibilityLabel(help)
                    .help(help)
            }
            if !isCurrent {
                ZenSessionVoiceMark(session: session)
            }
            if isCurrent {
                Image(systemName: "checkmark")
                    .font(ZenFonts.glyph)
                    .foregroundStyle(palette.accent)
                    .accessibilityLabel("Current session")
            } else {
                closeButton
            }
            ZenSessionActivityMark(session: session)
        }
    }

    /// The secondary line: the worktree, then the identifier that tells the
    /// session apart; `nil` when it needs neither.
    private var detail: String? {
        let parts = [
            worktreeName.map { "Worktree \($0)" },
            showsIdentifier ? Self.identifier(of: session) : nil
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: ZenDotSeparator.text)
    }

    private static func identifier(of session: ZenWindowSession) -> String {
        "Session \(String(session.id.uuidString.prefix(8)))"
    }

    /// `session` as a tooltip names it: its title, else what the row of an
    /// untitled session reads.
    private static func name(of session: ZenWindowSession) -> String {
        if let title = session.sessionTitle {
            return "“\(title)”"
        }
        return "“New session” (\(identifier(of: session)))"
    }

    /// Closes the session with `/exit`. The session is not the one on show, so
    /// a refusal would land in a transcript nobody sees: the button is disabled
    /// while the session would refuse the line (a turn is running).
    private var closeButton: some View {
        let refuses = session.refusesNow(ZenAppCommands.exit.command)
        return Button(action: close) {
            Image(systemName: "xmark")
                .font(ZenFonts.glyph)
                .frame(width: 12, height: 12)
        }
        .buttonStyle(.zenGlass(palette.textMuted))
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .accessibilityLabel("Close session")
        .disabled(refuses)
        .help(refuses
            ? "Wait for the current line to finish before closing this session"
            : "Close this session (/exit)")
    }
}

/// In the row of a session live voice follows, paused or not: the symbol of
/// the status bar. A view of its own, so the changes of the voice run its body
/// alone, not the sidebar's.
private struct ZenSessionVoiceMark: View {
    let session: ZenWindowSession

    @Environment(\.zenPalette) private var palette

    var body: some View {
        if session.hasLiveVoice,
           let indicator = ZenStatusFormatting.fragments(for: ZenStatusBarState(voice: session.voiceState))
               .lazy.compactMap(\.voiceIndicator).first {
            let help = indicator == .paused
                ? "Live voice is paused in this session"
                : "Live voice listens in this session"
            Image(systemName: indicator.symbolName)
                .font(ZenFonts.glyph)
                .foregroundStyle(indicator.style == .voiceActive ? palette.statusActive : palette.statusInactive)
                .accessibilityLabel(help)
                .help(help)
        }
    }
}

/// At the end of a session's row: it waits for the operator, or works.
private struct ZenSessionActivityMark: View {
    let session: ZenWindowSession

    @Environment(\.zenPalette) private var palette

    var body: some View {
        if session.pendingRequest != nil {
            Image(systemName: "exclamationmark.bubble")
                .foregroundStyle(palette.accent)
                .accessibilityLabel("Waiting for input")
                .help("Waiting for input")
        } else if session.isGenerating || session.isBusy {
            ProgressView()
                .controlSize(.small)
                .tint(palette.accent)
                .scaleEffect(0.7)
                .frame(width: 14, height: 14)
                .accessibilityLabel(session.isGenerating ? "Generating" : "Working")
        }
    }
}
