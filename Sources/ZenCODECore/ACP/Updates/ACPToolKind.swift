//
//  ACPToolKind.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/12/26.
//

import ToolCore
import ZenCODERuntime

/// The ACP `kind` of a tool call: what the call does, as ACP v1 names it, the
/// same for every client.
///
/// A call that changes files of the project, and names at least one of them,
/// is `edit`, `delete`, or `move`. Every other call takes its kind from the one
/// its tool declares in the presentation (``ToolPresentationKind``): `read`,
/// `search`, or `execute` (a command or code that runs: a shell, Git, a build,
/// a test), and `fetch` for a read whose target is a URL. Everything else is
/// `other`: a mutation that changes no file of the project (a task graph, a
/// memory entry, a browser page, a directory) and a call without a
/// presentation. One rule,
/// ``of(_:hasFileLocations:)``, gives the kind that the `tool_call`, its
/// completion, and the replay share.
enum ACPToolKind: String, Sendable {
    case read
    case search
    case execute
    case fetch
    case edit
    case delete
    case move
    case other

    /// Whether a call of this kind changes files of the project it names.
    var changesFiles: Bool {
        switch self {
        case .edit, .delete, .move: true
        case .read, .search, .execute, .fetch, .other: false
        }
    }

    /// The kind of `toolCall`, given the locations its arguments name.
    ///
    /// A call changes files of the project when it is a core file tool
    /// (``coreFileEditingToolNames``), or a tool whose file access
    /// (``ToolCallPresentation/fileAccess(for:)``: its host contract's) says so
    /// (`editsFilesWhen`: an empty list for every call, otherwise only a call
    /// whose listed arguments are all true). With a location, such a call is
    /// `delete` or `move` when its tool declares that, and `edit` otherwise.
    /// Without one it claims no file, so a client never builds an artifact that
    /// does not exist. A read needs no location.
    static func of(_ toolCall: DirectAgentToolCall, hasFileLocations: Bool) -> ACPToolKind {
        let declared = declaredKind(of: toolCall)
        if hasFileLocations, changesProjectFiles(toolCall) {
            return switch declared {
            case .delete: .delete
            case .move: .move
            default: .edit
            }
        }
        switch declared {
        case .read, .inspect:
            return toolCall.presentation?.target?.format == .url ? .fetch : .read
        case .search:
            return .search
        case .execute:
            return .execute
        case .create, .edit, .delete, .move, .communicate, .manage, .other, nil:
            return .other
        }
    }

    /// Whether `toolCall` removes a directory: a deletion with `recursive`,
    /// without which `local.delete` refuses one.
    ///
    /// Such a call names no file location, so it is `other`, like the creation
    /// of a directory. Xcode 27.3 looks the path of a file operation up in the
    /// groups of the project, and aborts (`[self isValid]`) on the group of a
    /// directory that was just removed. The arguments decide, not the disk: the
    /// directory is gone when the call completes or is replayed.
    static func removesDirectory(_ toolCall: DirectAgentToolCall) -> Bool {
        declaredKind(of: toolCall) == .delete
            && toolCall.argumentsObject.bool("recursive") == true
            && changesProjectFiles(toolCall)
    }

    private static func declaredKind(of toolCall: DirectAgentToolCall) -> ToolPresentationKind? {
        toolCall.presentation?.kind ?? coreFileRemovalKinds[toolCall.name]
    }

    private static func changesProjectFiles(_ toolCall: DirectAgentToolCall) -> Bool {
        guard !coreFileEditingToolNames.contains(toolCall.name) else { return true }
        guard let conditions = ToolCallPresentation.fileAccess(for: toolCall)?.editsFilesWhen else { return false }
        let arguments = toolCall.argumentsObject
        return conditions.allSatisfy { arguments.bool($0) == true }
    }

    /// The core tools that change files of the project: every write,
    /// replacement, patch, deletion, and move of a file. A directory is not a
    /// file the client tracks, so `local.mkdir` is not here.
    private static let coreFileEditingToolNames: Set<String> = [
        "local.write", "local.append", "local.replace",
        "local.edit", "local.multiEdit", "local.applyPatch",
        "local.delete", "local.move",
    ]

    /// What the core tools that remove or rename a file declare, for a call
    /// that carries no presentation.
    private static let coreFileRemovalKinds: [String: ToolPresentationKind] = [
        "local.delete": .delete,
        "local.move": .move,
    ]
}
