//
//  TerminalChat+Attachments.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

struct TerminalAttachmentPickerEntry: Hashable, Sendable {
    enum Kind: String, Sendable {
        case directory
        case image
        case video
    }

    let path: String
    let title: String
    let kind: Kind
}

/// What Enter does in the attachment picker once the row under the cursor and
/// the tick marks are known.
enum TerminalAttachmentPickerStep: Equatable, Sendable {
    /// Show another folder (the parent or a subfolder), keeping the ticks.
    case navigate(to: URL)
    /// Leave the picker and attach these files.
    case confirm([URL])
}

extension TerminalChat {
    /// See ``ChatSessionController/consumePendingAttachments()``.
    public func consumePendingAttachmentsForPrompt() -> [AgentRuntimeAttachment] {
        chatSession.consumePendingAttachments()
    }

    nonisolated static func attachmentPickerEntries(
        in directory: URL
    ) -> [TerminalAttachmentPickerEntry] {
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isHiddenKey,
                .localizedNameKey
            ],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return children.compactMap { child in
            let displayValues = try? child.resourceValues(
                forKeys: [.isHiddenKey, .localizedNameKey]
            )
            guard displayValues?.isHidden != true else {
                return nil
            }

            // URLResourceValues describes a symlink itself, not its target. Resolve
            // it before applying the directory/file rules so linked folders remain
            // navigable (for example, a Desktop/Documents redirect).
            let resolvedChild = child.resolvingSymlinksInPath().standardizedFileURL
            let resourceValues = try? resolvedChild.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey]
            )
            let path = resolvedChild.path
            let title = displayValues?.localizedName?.nilIfBlank ?? child.lastPathComponent

            if resourceValues?.isDirectory == true {
                return TerminalAttachmentPickerEntry(
                    path: path,
                    title: title,
                    kind: .directory
                )
            }

            guard resourceValues?.isRegularFile == true,
                  let attachmentKind = try? AgentRuntimeAttachmentStore.attachmentKind(
                      for: resolvedChild
                  ) else {
                return nil
            }

            let kind: TerminalAttachmentPickerEntry.Kind
            switch attachmentKind {
            case .image:
                kind = .image
            case .video:
                kind = .video
            }
            return TerminalAttachmentPickerEntry(path: path, title: title, kind: kind)
        }
        .sorted { lhs, rhs in
            let lhsIsDirectory = lhs.kind == .directory
            let rhsIsDirectory = rhs.kind == .directory
            if lhsIsDirectory != rhsIsDirectory {
                return lhsIsDirectory
            }
            let normalizedLHS = lhs.title.lowercased()
            let normalizedRHS = rhs.title.lowercased()
            return normalizedLHS == normalizedRHS
                ? lhs.title < rhs.title
                : normalizedLHS < normalizedRHS
        }
    }

    nonisolated static func attachmentPickerCanReadDirectory(at directory: URL) -> Bool {
        FileManager.default.isReadableFile(atPath: directory.path)
    }

    /// Key-help line of the attachment picker.
    nonisolated static let attachmentPickerHelpLines = [
        "↑/↓ move · Space/X toggle file · A all · N none · Enter open folder/attach · Esc/Q cancel"
    ]

    /// Title of the attachment picker in `directory`, with the number of files
    /// ticked so far in every folder once there is any.
    nonisolated static func attachmentPickerTitle(
        directory: URL,
        selectedCount: Int
    ) -> String {
        let title = "Attach image or video — \(directory.path)"
        return selectedCount > 0 ? "\(title) · \(selectedCount) selected" : title
    }

    /// Title of the attachment picker while the operator ticks the files of
    /// `directory`: it counts the ticks of the other folders in `selected` and
    /// `folderSelection`, the ticks of the folder shown as they are now, so
    /// the count follows every toggle instead of waiting for a change of
    /// folder.
    nonisolated static func attachmentPickerTitle(
        directory: URL,
        selected: [String],
        folderFilePaths: [String],
        folderSelection: Set<String>
    ) -> String {
        attachmentPickerTitle(
            directory: directory,
            selectedCount: mergedAttachmentSelection(
                selected,
                folderFilePaths: folderFilePaths,
                folderSelection: folderSelection
            ).count
        )
    }

    /// Menu rows of `directory`: the parent (unless in `/`) and the folders,
    /// which can be opened but not ticked, then the image and video files.
    nonisolated static func attachmentPickerItems(
        in directory: URL,
        entries: [TerminalAttachmentPickerEntry]
    ) -> [TerminalCheckboxMenuItem<String>] {
        var items: [TerminalCheckboxMenuItem<String>] = []

        if directory.path != "/" {
            items.append(
                TerminalCheckboxMenuItem(
                    value: directory.deletingLastPathComponent().standardizedFileURL.path,
                    title: "..",
                    detail: "parent directory",
                    isSelectable: false
                )
            )
        }

        items.append(contentsOf: entries.map { entry in
            let isDirectory = entry.kind == .directory
            return TerminalCheckboxMenuItem(
                value: entry.path,
                title: isDirectory ? "\(entry.title)/" : entry.title,
                detail: entry.kind.rawValue,
                isSelectable: !isDirectory
            )
        })
        return items
    }

    /// The ticked files of the folder being shown: the part of `selected`
    /// (the ticks of every folder) the menu starts from.
    nonisolated static func attachmentPickerFolderSelection(
        of selected: [String],
        folderFilePaths: [String]
    ) -> Set<String> {
        Set(selected).intersection(folderFilePaths)
    }

    /// Folds the ticks the operator left on the folder being shown into
    /// `selected` (the ordered ticks of every folder): the files of that
    /// folder that are no longer ticked drop out, the newly ticked ones follow
    /// in the order of the listing, and the ticks of other folders stay where
    /// they are.
    nonisolated static func mergedAttachmentSelection(
        _ selected: [String],
        folderFilePaths: [String],
        folderSelection: Set<String>
    ) -> [String] {
        let folderPaths = Set(folderFilePaths)
        var merged = selected.filter { path in
            !folderPaths.contains(path) || folderSelection.contains(path)
        }
        var present = Set(merged)
        for path in folderFilePaths
        where folderSelection.contains(path) && present.insert(path).inserted {
            merged.append(path)
        }
        return merged
    }

    /// What Enter does on the row `focusedPath` of `directory`: the parent
    /// row and a folder open that folder; a file attaches the files ticked in
    /// every folder (`selected`), or just that file when none is ticked.
    /// `nil` when `focusedPath` is no row of the menu.
    nonisolated static func attachmentPickerStep(
        focusedPath: String,
        in directory: URL,
        entries: [TerminalAttachmentPickerEntry],
        selected: [String]
    ) -> TerminalAttachmentPickerStep? {
        let parentDirectory = directory.deletingLastPathComponent().standardizedFileURL
        if directory.path != "/", focusedPath == parentDirectory.path {
            return .navigate(to: parentDirectory)
        }
        guard let entry = entries.first(where: { $0.path == focusedPath }) else {
            return nil
        }
        if entry.kind == .directory {
            return .navigate(to: URL(fileURLWithPath: entry.path).standardizedFileURL)
        }
        let paths = selected.isEmpty ? [entry.path] : selected
        return .confirm(paths.map { URL(fileURLWithPath: $0).standardizedFileURL })
    }

    /// The terminal attachment picker behind
    /// ``TerminalInteractionHost/pickAttachments(startingAt:)``: it browses
    /// from `startingDirectory` and returns the image or video files the
    /// operator ticked (folder by folder, each in the order of its listing), or the
    /// file under the cursor when Enter confirms with nothing ticked. It
    /// returns `nil` when the operator cancelled or the folder cannot be shown
    /// (after saying why).
    ///
    /// The ticks outlive a change of folder; the menu gets only those of the
    /// folder it shows, so A and N act on that folder alone.
    func selectAttachmentURLsInteractively(startingAt startingDirectory: URL) async -> [URL]? {
        var directory = startingDirectory.standardizedFileURL
        var selectedPaths: [String] = []

        while true {
            guard Self.attachmentPickerCanReadDirectory(at: directory) else {
                await writeSessionNotice(.attachmentDirectoryUnreadable(path: directory.path))
                return nil
            }

            let entries = Self.attachmentPickerEntries(in: directory)
            let items = Self.attachmentPickerItems(in: directory, entries: entries)

            guard !items.isEmpty else {
                await writeSessionNotice(.noAttachableFiles(directoryPath: directory.path))
                return nil
            }

            let folderFilePaths = entries.filter { $0.kind != .directory }.map(\.path)
            let shownDirectory = directory
            let ticksBeforeFolder = selectedPaths

            await closeDetailPanelForModalInput()
            guard let choice = await TerminalCheckboxMenu.selectWithFocusOffActor(
                title: Self.attachmentPickerTitle(
                    directory: directory,
                    selectedCount: selectedPaths.count
                ),
                items: items,
                selected: Self.attachmentPickerFolderSelection(
                    of: selectedPaths,
                    folderFilePaths: folderFilePaths
                ),
                focused: nil,
                helpLines: Self.attachmentPickerHelpLines,
                titleForSelection: { folderSelection in
                    Self.attachmentPickerTitle(
                        directory: shownDirectory,
                        selected: ticksBeforeFolder,
                        folderFilePaths: folderFilePaths,
                        folderSelection: folderSelection
                    )
                },
                reservedBottomRows: await statusBar.reservedRowsForOverlay()
            ) else {
                return nil
            }

            selectedPaths = Self.mergedAttachmentSelection(
                selectedPaths,
                folderFilePaths: folderFilePaths,
                folderSelection: choice.selected
            )
            switch Self.attachmentPickerStep(
                focusedPath: choice.focused,
                in: directory,
                entries: entries,
                selected: selectedPaths
            ) {
            case let .navigate(nextDirectory)?:
                directory = nextDirectory
            case let .confirm(urls)?:
                return urls
            case nil:
                continue
            }
        }
    }
}
