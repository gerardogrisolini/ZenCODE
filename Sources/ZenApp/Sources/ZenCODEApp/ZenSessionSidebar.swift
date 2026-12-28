//
//  ZenSessionSidebar.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The sidebar of the window: Live, when the app has a live model, then one
//  group per project, with its open and saved sessions, and Add Project and
//  Save in the sidebar's part of the toolbar.
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTheme
import ZenCODECore

/// The projects of the window and their sessions, under the Live row.
struct ZenSessionSidebar: View {
    let runtime: ZenAppRuntime
    let window: ZenWorkspaceWindow
    /// The selected session of the window; `nil` when there is none.
    let session: ZenWindowSession?

    @Environment(\.zenPalette) private var palette
    /// The text that filters the saved sessions by name or model.
    @State private var query = ""
    /// Non-nil while clicks mark saved sessions of one project instead of
    /// loading them.
    @State private var selection: ZenSavedSessionSelection?
    /// A snapshot of what the deletion confirmation asks about.
    @State private var pendingDeletion: ZenSavedSessionSelection?
    /// The folder of the project the removal confirmation asks about.
    @State private var pendingRemoval: URL?
    /// Whether the groups that were opened or closed are expanded, by
    /// standardized folder path.
    @State private var expansion: [String: Bool] = [:]

    var body: some View {
        let isFiltering = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let projects = sidebarProjects
        // The names a selection or a confirmation may keep, by project.
        let visibleNames = Dictionary(
            projects.map { ($0.path, Set($0.saved.map(\.name))) },
            uniquingKeysWith: { $0.union($1) }
        )
        List {
            // The filter is of the sessions: it never hides Live.
            if !runtime.liveModels.models.isEmpty || runtime.live.isActive {
                ZenLiveSidebarRow(window: window, live: runtime.live, liveModels: runtime.liveModels)
            }
            ForEach(projects) { project in
                ZenSidebarProjectGroup(
                    window: window,
                    live: runtime.live,
                    project: project,
                    session: window.isShowingLive ? nil : session,
                    isFiltering: isFiltering,
                    isExpanded: isExpanded(project, isFiltering: isFiltering),
                    selection: $selection,
                    pendingDeletion: $pendingDeletion,
                    pendingRemoval: $pendingRemoval
                )
            }
        }
        .listStyle(.sidebar)
        .onChange(of: visibleNames) { _, names in
            keepOnly(names)
        }
        .onChange(of: session?.id) {
            selection = nil
            pendingDeletion = nil
            if let session {
                expansion[window.projectWorkspace(of: session).standardizedFileURL.path] = true
            }
        }
        // A bar without a background: the rows fade as they scroll under its
        // glass.
        .safeAreaBar(edge: .bottom, spacing: 0) {
            GlassEffectContainer(spacing: 8) {
                VStack(spacing: 8) {
                    if let selection, let project = projects.first(where: { $0.path == selection.path }) {
                        selectionBar(selection, in: project, visible: visibleNames[project.path] ?? [])
                    }
                    filterField
                }
            }
            // The margin a sidebar `List` gives its rows on macOS.
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .toolbar {
            actions
        }
        .confirmationDialog(
            deletionTitle,
            isPresented: isConfirmingDeletion,
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { pending in
            let project = projects.first { $0.path == pending.path }
            Button("Delete", role: .destructive) {
                project?.deleter?.deleteSavedSessions(names: pending.names)
                selection = nil
            }
            .disabled(project?.deleter?.canManageSessions != true)
            .help(project?.deletionBlock ?? "")
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(Self.deletionMessage(pending, in: projects.first { $0.path == pending.path }))
        }
        .confirmationDialog(
            removalTitle,
            isPresented: isConfirmingRemoval,
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { workspace in
            let project = projects.first { $0.path == workspace.standardizedFileURL.path }
            Button("Remove", role: .destructive) {
                window.removeProject(workspace)
            }
            .disabled(project?.canRemove != true)
            .help(project?.removalBlock ?? "")
            Button("Cancel", role: .cancel) {}
        } message: { workspace in
            Text(Self.removalMessage(for: workspace, choices: runtime.projects.choicesAfterRemoving(workspace)))
        }
    }

    /// Filters the saved sessions of every group.
    private var filterField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.textMuted)
                .accessibilityHidden(true)
            ZenFilterField("Filter sessions", placeholder: "Filter sessions...", text: $query)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
    }

    // MARK: - Projects

    /// The projects of the window, with the lists each group shows.
    private var sidebarProjects: [ZenSidebarProject] {
        let groups = window.projectGroups
        let namesakes = Dictionary(grouping: groups) { $0.workspace.lastPathComponent }
        return groups.map { workspace, sessions in
            let open = sessions.filter { !$0.isClosed }
            return ZenSidebarProject(
                workspace: workspace,
                path: workspace.standardizedFileURL.path,
                sharesName: (namesakes[workspace.lastPathComponent]?.count ?? 0) > 1,
                sessions: sessions,
                saved: Self.filteredSavedSessions(window.savedSessions(in: workspace), query: query),
                deleter: open.first { $0 === session } ?? open.first,
                removalBlock: window.projectRemovalBlock(workspace)
            )
        }
    }

    /// The expansion of the group of `project`: as it was left, else open when
    /// the window has a session there. A filter opens every group, and a
    /// selection the one of its project, so no selected row is hidden; neither
    /// changes how the group was left.
    private func isExpanded(_ project: ZenSidebarProject, isFiltering: Bool) -> Binding<Bool> {
        let isHeldOpen = isFiltering || selection?.path == project.path
        return Binding(
            get: { isHeldOpen || expansion[project.path] ?? !project.sessions.isEmpty },
            set: { isExpanded in
                if !isHeldOpen {
                    expansion[project.path] = isExpanded
                }
            }
        )
    }

    // MARK: - Toolbar

    /// Add Project and Save, as icons in the sidebar's part of the toolbar:
    /// they hide with the sidebar, and the last one moves to the overflow menu
    /// of a narrow one. New sessions open from the + of a project. Save is of
    /// the session on screen, and Live is not saved.
    @ToolbarContentBuilder
    private var actions: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                ZenFolderPanel.addProject(to: window)
            } label: {
                Label("Add Project", systemImage: "folder.badge.plus")
            }
            .help("Add a project to this window")
            .disabled(window.isClosed)
            Button {
                session?.saveSession()
            } label: {
                Label("Save", systemImage: "square.and.arrow.down")
            }
            .help("Save the current session (/sessions save)")
            .disabled(window.isShowingLive || session?.canManageSessions != true)
        }
    }

    // MARK: - Deletion

    /// The buttons of a selection, above the filter field. `visible` are the
    /// saved sessions the group of `project` shows. One row when it fits, else
    /// Select All on a row of its own above the others; no title truncates.
    private func selectionBar(
        _ selection: ZenSavedSessionSelection,
        in project: ZenSidebarProject,
        visible: Set<String>
    ) -> some View {
        let allSelected = selection.names == visible
        let cancel = Button("Cancel") { self.selection = nil }
            .fixedSize()
        let selectAll = Button(allSelected ? "Deselect All" : "Select All") {
            self.selection?.names = allSelected ? [] : visible
        }
        .fixedSize()
        let delete = ZenDeleteSelectedButton(
            selection: selection,
            block: project.deletionBlock,
            pendingDeletion: $pendingDeletion
        )
        .fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                cancel
                Spacer(minLength: 0)
                if !visible.isEmpty {
                    selectAll
                }
                delete
            }
            VStack(alignment: .trailing, spacing: 8) {
                if !visible.isEmpty {
                    selectAll
                }
                HStack(spacing: 8) {
                    cancel
                    Spacer(minLength: 0)
                    delete
                }
            }
        }
        .buttonStyle(.zenGlass)
    }

    /// Drops from the selection and the confirmation the names their group no
    /// longer shows (filtered out, or deleted elsewhere). Both go with their
    /// group.
    private func keepOnly(_ visibleNames: [String: Set<String>]) {
        if let selection {
            if let visible = visibleNames[selection.path] {
                self.selection?.names.formIntersection(visible)
            } else {
                self.selection = nil
            }
        }
        if let pendingDeletion,
           !pendingDeletion.names.isSubset(of: visibleNames[pendingDeletion.path] ?? []) {
            self.pendingDeletion = nil
        }
    }

    /// What the confirmation says of `pending`. Folders of the same name share
    /// their saved sessions, so it says when `project` has such a namesake.
    private static func deletionMessage(
        _ pending: ZenSavedSessionSelection,
        in project: ZenSidebarProject?
    ) -> String {
        let removed = pending.names.count == 1
            ? "The saved session is removed"
            : "The selected saved sessions are removed"
        let place = if let project, project.sharesName {
            "from every folder named “\(project.workspace.lastPathComponent)”, which share their saved sessions"
        } else {
            "from this workspace"
        }
        return "\(removed) \(place). The current conversation is not affected."
    }

    private var deletionTitle: String {
        guard let names = pendingDeletion?.names else { return "Delete the saved session?" }
        if names.count == 1, let name = names.first { return "Delete the saved session “\(name)”?" }
        return "Delete \(names.count) saved sessions?"
    }

    private var isConfirmingDeletion: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { isPresented in
                if !isPresented {
                    pendingDeletion = nil
                }
            }
        )
    }

    // MARK: - Removal

    /// What the confirmation says of the removal of the project of
    /// `workspace`, after what becomes of its agents and subscription accounts
    /// (``ZenProjectRegistry/choicesAfterRemoving(_:)``).
    private static func removalMessage(
        for workspace: URL,
        choices: ZenProjectRegistry.RemovedChoices
    ) -> String {
        let kept = "The folder, its saved sessions, and its memory are not deleted."
        let chosen = "The agents and subscription accounts chosen for the project"
        let name = workspace.lastPathComponent
        let outcome = switch choices {
        case .forgotten:
            "are forgotten, also in the terminal and for any other folder named “\(name)” "
                + "that the app does not list."
        case .keptForNamesake:
            "stay: another folder named “\(name)” uses them."
        case .keptUnread:
            "stay: the app cannot tell which folders use them."
        }
        return "\(kept) \(chosen) \(outcome)"
    }

    private var removalTitle: String {
        guard let name = pendingRemoval?.lastPathComponent else { return "Remove the project?" }
        return "Remove the project “\(name)”?"
    }

    private var isConfirmingRemoval: Binding<Bool> {
        Binding(
            get: { pendingRemoval != nil },
            set: { isPresented in
                if !isPresented {
                    pendingRemoval = nil
                }
            }
        )
    }

    // MARK: - Filtering

    /// The saved sessions matching `query` by name or model. A blank query
    /// does not filter. The runtime lists them most recently saved first and
    /// the filter keeps that order.
    static func filteredSavedSessions(
        _ sessions: [ChatSavedSessionSummary],
        query: String
    ) -> [ChatSavedSessionSummary] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sessions }
        return sessions.filter { summary in
            summary.name.localizedStandardContains(query)
                || summary.modelID?.localizedStandardContains(query) == true
        }
    }
}
