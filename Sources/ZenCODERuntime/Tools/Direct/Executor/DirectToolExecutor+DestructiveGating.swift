//
//  DirectToolExecutor+DestructiveGating.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//
//  The consent of the local tools that change files: only for a path that
//  escapes the session's workspace. Every other tool is gated by what its feature
//  declares (see DirectToolExecutor+ConsentGate.swift).
//

import FeatureKit
import Foundation
import LocalToolsSupport
import ToolCore

extension DirectToolExecutor {
    /// Builds the authorization request for a call that changes files, or nil for
    /// any other tool, for arguments the tool will refuse by itself, and when every
    /// path is inside the session's workspace: its `workingDirectory` and the
    /// `additionalWorkspaceRoots` the session's client added to it
    /// (``SessionWorkspaceRoots``; see
    /// ``isInsideWorkspace(_:workingDirectory:additionalRoots:)``).
    ///
    /// Throws, without a request, when the call would touch a file no local tool
    /// may touch (``SensitiveManifestFiles``).
    static func fileMutationAuthorizationRequest(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        additionalWorkspaceRoots: [URL] = [],
        delegatedIdentity: AgentToolAuthorizationRequest.DelegatedIdentity? = nil
    ) throws -> AgentToolAuthorizationRequest? {
        guard LocalFeatureTools.isMutating(toolNamed: toolCall.name) else { return nil }
        let mutation: LocalFileMutation?
        do {
            mutation = try LocalProtectedFiles.$current.withValue(SensitiveManifestFiles.protection()) {
                try LocalFeatureTools.mutation(
                    byToolNamed: toolCall.name,
                    inputData: Data(toolCall.argumentsJSON.utf8),
                    context: FeatureContext(workingDirectory: workingDirectory, environment: [:])
                )
            }
        } catch let refusal as LocalProtectedFileError {
            throw refusal
        } catch {
            // Let the tool itself raise the error of its arguments.
            return nil
        }
        // Changing files inside the workspace the session already owns is the
        // ordinary edit surface, so it needs no consent. Only a path that escapes
        // it (an absolute path, `..` traversal, or a symlink) is gated.
        guard let mutation else { return nil }
        let outside = mutation.targets.filter {
            !isInsideWorkspace($0, workingDirectory: workingDirectory, additionalRoots: additionalWorkspaceRoots)
        }
        guard !outside.isEmpty else { return nil }
        let (title, command) = consentText(for: mutation, outside: outside)
        return AgentToolAuthorizationRequest(
            sessionID: sessionID,
            toolCallID: toolCall.id,
            toolName: toolCall.name,
            title: title,
            kind: "destructive",
            command: command,
            workingDirectory: workingDirectory.path,
            delegatedIdentity: delegatedIdentity
        )
    }

    /// The operation and where it lands, never what is written. The command is
    /// also what an "always" decision remembers, for every session and folder, so
    /// it has the whole absolute paths and everything that makes the operation a
    /// different one: a recursive deletion, a move that replaces its destination,
    /// both ends of a move whichever is outside, the files a patch deletes.
    private static func consentText(
        for mutation: LocalFileMutation,
        outside: [LocalFileMutation.Target]
    ) -> (title: String, command: String) {
        func paths(_ targets: [LocalFileMutation.Target]) -> [String] {
            targets.map { FeatureShellQuoting.quoted($0.resolvedPath) }
        }
        func command(_ operation: String, _ paths: [String]) -> String {
            ([operation] + paths).joined(separator: " ")
        }
        func text(_ title: String, _ operation: String) -> (title: String, command: String) {
            let paths = paths(outside)
            return ("\(title) \(paths.joined(separator: ", "))", command(operation, paths))
        }
        switch mutation.operation {
        case .write:
            return text("Write", "write")
        case .append:
            return text("Append to", "append")
        case .edit:
            return text("Edit", "edit")
        case .makeDirectory:
            return text("Create directory", "mkdir")
        case let .delete(recursive):
            return text("Delete", recursive ? "delete -r" : "delete")
        case let .move(overwriting):
            let ends = paths(mutation.targets)
            return (
                "Move \(ends.joined(separator: " to "))",
                command(overwriting ? "move -f" : "move", ends)
            )
        case .applyPatch:
            let changed = paths(outside.filter { $0.access == .contents })
            let deleted = paths(outside.filter { $0.access == .entry })
            return (
                "Apply patch to \((changed + deleted).joined(separator: ", "))",
                command("apply patch:", changed) + (deleted.isEmpty ? "" : " " + command("--delete", deleted))
            )
        }
    }

    /// Whether the change of `target` stays inside the session's workspace: its
    /// working directory or one of `additionalRoots`, the directories its
    /// client added.
    ///
    /// What counts is where the change lands: the path the file tools resolved,
    /// with its symlinks followed, against each root with its symlinks followed,
    /// so a path that reaches outside through a symlink is not inside, and a
    /// workspace opened through a symlink is the same workspace by either path.
    /// Deleting or moving an entry only affects that entry, so a symlink inside a
    /// root is safe to remove, and a root itself is not considered inside; writing
    /// goes through the last symlink too. Paths are compared by components. The
    /// target must be inside one root as a whole, never partly in one and partly
    /// in another.
    ///
    /// The support directory is never part of a workspace that contains it, such
    /// as the home directory. A workspace inside it, such as a worktree, is a
    /// workspace like any other.
    static func isInsideWorkspace(
        _ target: LocalFileMutation.Target,
        workingDirectory: URL,
        additionalRoots: [URL] = []
    ) -> Bool {
        let resolvedPath = target.resolvedPath
        let resolvedURL = URL(fileURLWithPath: resolvedPath)
        // What the operation needs to own: the entry's directory, or the file.
        let owned = target.access == .entry ? resolvedURL.deletingLastPathComponent().path : resolvedPath
        let supportDirectory = LocalPathResolution.resolved(AppStorageDirectory.appSupportDirectoryURL().path)
        let isInSupportDirectory = LocalPathResolution.isPath(
            resolvedPath, insideOrEqualTo: supportDirectory, ignoringLetterCase: true
        )
        return ([workingDirectory] + additionalRoots).contains { workspaceRoot in
            let resolvedRoot = LocalPathResolution.resolved(workspaceRoot.standardizedFileURL.path)
            return LocalPathResolution.isPath(owned, insideOrEqualTo: resolvedRoot, ignoringLetterCase: false)
                && !(isInSupportDirectory
                    && LocalPathResolution.isPath(
                        supportDirectory, insideOrEqualTo: resolvedRoot, ignoringLetterCase: true
                    ))
        }
    }
}
