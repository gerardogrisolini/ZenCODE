//
//  ACPToolKind.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/12/26.
//

import ToolCore
import ZenCODERuntime

/// The ACP `kind` of a tool call: `edit` only for a call that changes files of
/// the project, which the client tracks as modified, and `other` for
/// everything else.
///
/// The kind is not a classification of the tool. Xcode draws a label of its
/// own for every kind other than `other` and ignores the `title` we send: a
/// `search` row reads `AgentSearch`, a `read` row is the chip of the file it
/// names (and is not shown at all when it names none), and an `execute` row
/// reads `Terminal Command`. With
/// `other` it shows our title (``ZenCODEACPBridge/toolTitle(for:)``), which
/// names the tool. Only `edit` together with the `locations` of the changed
/// files buys something the title cannot: the artifact of the changed file and
/// its diff badge. The kind is therefore one bit, decided by the one rule
/// ``of(_:hasFileLocations:)``, which the `tool_call` and its completion share.
enum ACPToolKind: String, Sendable {
    /// A call that changes files of the project, which the client tracks as
    /// modified.
    case edit
    /// Every other call: the open kind, whose row shows the title.
    case other

    /// The kind of `toolCall`, given the locations its arguments name.
    ///
    /// `edit` if and only if the call names a location and it changes files of
    /// the project: a core file tool (``coreFileEditingToolNames``), or a tool
    /// whose file access (``ToolCallPresentation/fileAccess(for:)``: its host
    /// contract's) says so (`editsFilesWhen`: an empty list for every call,
    /// otherwise only a call whose listed arguments are all true); `other`
    /// otherwise. A mutation that changes no file of the project — a task
    /// graph, a memory entry, a sub-agent, a feature package, a repository
    /// index, a browser page — is therefore `other` even when its arguments
    /// name a path, so a client never builds an artifact that does not exist.
    static func of(_ toolCall: DirectAgentToolCall, hasFileLocations: Bool) -> ACPToolKind {
        guard hasFileLocations, changesProjectFiles(toolCall) else { return .other }
        return .edit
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
}
