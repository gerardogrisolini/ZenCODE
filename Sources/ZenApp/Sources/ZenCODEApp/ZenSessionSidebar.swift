//
//  ZenSessionSidebar.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The sidebar of the window: one group per project, with its open and saved
//  sessions, and New, Add Project and Save in the sidebar's part of the
//  toolbar.
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTheme
import ZenCODECore

/// The projects of the window and their sessions.
struct ZenSessionSidebar: View {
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
            ForEach(projects) { project in
                ZenSidebarProjectGroup(
                    window: window,
                    project: project,
                    session: session,
                    isFiltering: isFiltering,
                    isExpanded: isExpanded(project, isFiltering: isFiltering),
                    selection: $selection,
                    pendingDeletion: $pendingDeletion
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
                expansion[session.workspace.standardizedFileURL.path] = true
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let selection, let project = projects.first(where: { $0.path == selection.path }) {
                selectionBar(selection, in: project, visible: visibleNames[project.path] ?? [])
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(palette.textMuted)
                    .accessibilityHidden(true)
                TextField("Filter sessions...", text: $query)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(palette.surface)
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
    }

    // MARK: - Projects

    /// The projects of the window, with the lists each group shows.
    private var sidebarProjects: [ZenSidebarProject] {
        let workspaces = window.projectWorkspaces
        let namesakes = Dictionary(grouping: workspaces) { $0.lastPathComponent }
        return workspaces.map { workspace in
            let sessions = window.sessions(in: workspace)
            let open = sessions.filter { !$0.isClosed }
            return ZenSidebarProject(
                workspace: workspace,
                path: workspace.standardizedFileURL.path,
                sharesName: (namesakes[workspace.lastPathComponent]?.count ?? 0) > 1,
                sessions: sessions,
                saved: Self.filteredSavedSessions(window.savedSessions(in: workspace), query: query),
                deleter: open.first { $0 === session } ?? open.first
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

    /// New Session, Add Project and Save, as icons in the sidebar's part of
    /// the toolbar: they hide with the sidebar, and the last ones move to the
    /// overflow menu of a narrow one. New Session has a menu, with New Session
    /// with Worktree, which its arrow opens.
    @ToolbarContentBuilder
    private var actions: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("New Session with Worktree") {
                    window.requestWorktreeSession()
                }
            } label: {
                Label("New Session", systemImage: "square.and.pencil")
            } primaryAction: {
                Task { await window.openNewSession() }
            }
            .accessibilityLabel("New Session")
            .help("Start a new session in this window")
            .disabled(window.isClosed || window.newSessionWorkspace == nil)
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
            .disabled(session?.canManageSessions != true)
        }
    }

    // MARK: - Deletion

    /// The bar of a selection, at the bottom of the sidebar. `visible` are the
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
        .buttonStyle(.borderless)
        .fixedSize()
        let delete = ZenDeleteSelectedButton(
            selection: selection,
            block: project.deletionBlock,
            pendingDeletion: $pendingDeletion
        )
        .fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack {
                cancel
                Spacer()
                if !visible.isEmpty {
                    selectAll
                }
                delete
            }
            VStack(alignment: .trailing, spacing: 8) {
                if !visible.isEmpty {
                    selectAll
                }
                HStack {
                    cancel
                    Spacer()
                    delete
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .background(palette.surface)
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
