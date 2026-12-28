//
//  ZenCODESetupRunner+MemoryCleanupFlow.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 20/10/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    // MARK: - Interactive flow

    /// Lets the operator pick one or more graphs and clean them, or delete the
    /// memory folders of other projects, until they leave. The graph list is a
    /// multiple selection (Space/X ticks, A all, N none); Enter takes the ticked
    /// graphs, or the one under the cursor when none is ticked. Esc on the graph
    /// list returns to Data management. Esc on the action menu, or on a prompt
    /// of an action (`ZenCODESetupError.cancelled`), returns to the graph list;
    /// the graphs of a multiple selection already cleaned or deleted before the
    /// Esc stay so, the others are untouched. A graph list closed by the end of
    /// input returns to Data management as well.
    static func runMemoryCleanupMenu() async throws {
        let supportDirectoryURL = ZenFileService.supportDirectoryURL(fileManager: FileManager.default)
        let workspaceURL = AgentConfiguration.launchWorkingDirectoryURL(
            arguments: ZenCODECommandLineArgumentSanitizer.sanitized(CommandLine.arguments),
            environment: ProcessInfo.processInfo.environment
        )
        while true {
            let inventory = memoryGraphInventory(
                supportDirectoryURL: supportDirectoryURL,
                currentWorkspaceURL: workspaceURL
            )
            guard let first = inventory.first else {
                AgentOutput.standardError.writeString(
                    "No memory graphs found under \(memoryDirectoryURL(supportDirectoryURL: supportDirectoryURL).path).\n\n"
                )
                return
            }

            guard let choice = TerminalCheckboxMenu.selectWithFocus(
                title: "Clean memory: graphs",
                items: memoryGraphMenuItems(inventory),
                selected: [],
                focused: first
            ) else {
                return
            }
            // In inventory order, whatever the order they were ticked in.
            let items = memoryGraphSelection(selected: choice.selected, focused: choice.focused, in: inventory)
            guard !items.isEmpty else {
                return
            }

            let actionItems = memoryCleanupActionItems(for: items)
            guard let action = TerminalCheckboxMenu.selectOne(
                title: memoryCleanupActionTitle(for: items),
                items: actionItems,
                selected: .clean
            ) else {
                continue
            }

            do {
                // What the chosen action opens shows it in its top border.
                try await inSetupFrame(for: action, in: actionItems) {
                    switch action {
                    case .clean:
                        try await runMemoryGraphCleanup(items)
                    case .deleteFolder:
                        try await runMemoryFolderDeletion(items)
                    }
                }
            } catch ZenCODESetupError.cancelled {
                AgentOutput.standardError.writeString(
                    action == .deleteFolder ? "Deletion cancelled.\n\n" : "Cleanup cancelled.\n\n"
                )
                continue
            }
        }
    }

    /// Rules and thresholds, asked once, then for each graph in order its
    /// preview, a confirmation and one atomic cleanup. A "no" skips that graph
    /// and goes on with the next, and so does a graph that fails, which is
    /// reported; Esc (`ZenCODESetupError.cancelled`) stops the whole run,
    /// leaving the graphs already cleaned as they are.
    private static func runMemoryGraphCleanup(
        _ items: [MemoryGraphInventoryItem]
    ) async throws {
        guard let choice = TerminalCheckboxMenu.selectWithFocus(
            title: "Clean memory: rules",
            items: memoryCleanupRuleItems(),
            selected: defaultMemoryCleanupRules,
            focused: nil
        ) else {
            return
        }
        let rules = choice.selected
        guard !rules.isEmpty else {
            AgentOutput.standardError.writeString("No rule selected.\n\n")
            return
        }

        var archivedRetentionDays = MemoryCleanupPolicy.defaultArchivedRetentionDays
        if rules.contains(.removeArchived) {
            archivedRetentionDays = try promptDays(
                "Remove archived entries older than (days)",
                defaultValue: MemoryCleanupPolicy.defaultArchivedRetentionDays,
                minimum: 0
            )
        }
        var staleInactivityDays = MemoryCleanupPolicy.defaultStaleInactivityDays
        if rules.contains(.archiveStale) {
            staleInactivityDays = try promptDays(
                "Archive entries unchanged for at least (days)",
                defaultValue: MemoryCleanupPolicy.defaultStaleInactivityDays,
                minimum: 1
            )
        }
        let policy = memoryCleanupPolicy(
            rules: rules,
            archivedRetentionDays: archivedRetentionDays,
            staleInactivityDays: staleInactivityDays
        )

        for (index, item) in items.enumerated() {
            do {
                try await cleanMemoryGraph(
                    item,
                    policy: policy,
                    heading: items.count > 1
                        ? "[\(index + 1)/\(items.count)] \(item.directoryName)"
                        : nil
                )
            } catch {
                try reportMemoryGraphFailure(error, "Could not clean \(item.directoryName)")
            }
        }
    }

    /// Writes why one graph of a run was not processed, so the run goes on
    /// with the next one. A cancellation, by Esc or of the task, is rethrown:
    /// it stops the whole run.
    private static func reportMemoryGraphFailure(
        _ error: any Error,
        _ message: String
    ) throws {
        if case ZenCODESetupError.cancelled? = error as? ZenCODESetupError {
            throw error
        }
        if error is CancellationError || Task.isCancelled {
            throw error
        }
        AgentOutput.standardError.writeString("\(message): \(error.localizedDescription)\n\n")
    }

    /// Preview, confirmation, then one atomic cleanup of one graph. `heading`
    /// names the graph above its preview when several graphs are cleaned in a
    /// row; it also turns a "no" into a skip instead of a cancellation.
    private static func cleanMemoryGraph(
        _ item: MemoryGraphInventoryItem,
        policy: MemoryCleanupPolicy,
        heading: String?
    ) async throws {
        let store = try await MemoryGraphStoreRegistry.shared.store(graphURL: item.graphURL)
        let preview = try await store.cleanupPreview(policy)
        AgentOutput.standardError.writeString(
            (heading.map { "\n\($0)" } ?? "")
                + "\n"
                + renderMemoryCleanupReport(preview, graphURL: item.graphURL, policy: policy)
                + "\n\n"
        )
        guard !preview.isEmpty else {
            return
        }

        let backup = JSONMemoryPersistence.backupURLs(forGraphAt: item.graphURL)
        let backupPath = backup.graph.path
        guard try promptYesNo(
            "Apply this cleanup to \(item.graphURL.path)?",
            defaultValue: false,
            help: "The current graph is first copied to \(backupPath) and its vectors to \(backup.vectors.lastPathComponent) (replacing any previous copy); the cleanup is one atomic transaction."
        ) else {
            AgentOutput.standardError.writeString(
                heading == nil ? "Cleanup cancelled.\n\n" : "Skipped \(item.directoryName).\n\n"
            )
            return
        }

        let applied = try await store.cleanup(policy)
        var summary = "Cleanup applied.\n"
            + renderMemoryCleanupReport(applied, graphURL: item.graphURL, policy: policy)
            + "\n"
        if !applied.isEmpty {
            summary += "Backup: \(backupPath) and \(backup.vectors.lastPathComponent)\n"
        }
        AgentOutput.standardError.writeString(summary + "\n")
    }

    /// Deletes the whole memory directory of the other projects among `items`,
    /// after one explicit confirmation naming the exact paths. No copy is kept.
    /// The current project's directory is never deleted: it is in use. A
    /// directory that cannot be deleted is reported, and the others still are.
    private static func runMemoryFolderDeletion(_ items: [MemoryGraphInventoryItem]) async throws {
        let targets = items.filter { !$0.isCurrent }
        guard !targets.isEmpty else {
            return
        }
        let directoryLines = targets.map { "  \($0.directoryURL.path)" }.joined(separator: "\n")
        let intro = targets.count == 1
            ? "This removes the directory and every file in it:"
            : "This removes these directories and every file in them:"
        AgentOutput.standardError.writeString(
            """
            \(intro)
            \(directoryLines)
            No copy is kept; export a backup from Data management first if needed.

            """
        )
        let question = targets.count == 1
            ? "Delete this project's memory folder?"
            : "Delete these \(targets.count) memory folders?"
        guard try promptYesNo(question, defaultValue: false) else {
            AgentOutput.standardError.writeString("Deletion cancelled.\n\n")
            return
        }
        for target in targets {
            do {
                try await deleteMemoryFolder(target)
                AgentOutput.standardError.writeString("Deleted \(target.directoryURL.path)\n")
            } catch {
                try reportMemoryGraphFailure(error, "Could not delete \(target.directoryURL.path)")
            }
        }
        AgentOutput.standardError.writeString("\n")
    }

    /// Deletes one graph's directory under the graph's lock: it waits for a
    /// transaction another `zen` is running, and a store left open there starts
    /// empty instead of writing the deleted entries back.
    static func deleteMemoryFolder(_ item: MemoryGraphInventoryItem) async throws {
        await MemoryGraphStoreRegistry.shared.remove(graphURL: item.graphURL)
        try await JSONMemoryPersistence(url: item.graphURL).deleteDirectory()
    }

    /// Asks for a whole number of days, repeating until it is valid.
    private static func promptDays(
        _ label: String,
        defaultValue: Int,
        minimum: Int
    ) throws -> Int {
        while true {
            let rawValue = try promptString(
                label,
                defaultValue: String(defaultValue),
                allowEmpty: false
            )
            if let days = parseCleanupDays(rawValue, minimum: minimum) {
                return days
            }
            AgentOutput.standardError.writeString(
                "Enter a whole number of days, \(minimum) or more.\n"
            )
        }
    }
}
