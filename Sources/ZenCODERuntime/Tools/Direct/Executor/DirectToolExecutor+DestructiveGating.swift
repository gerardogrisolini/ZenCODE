//
//  DirectToolExecutor+DestructiveGating.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//
//  The consent `local.delete` needs: only for a target that escapes the
//  session's workspace. Every other tool is gated by what its feature declares
//  (see DirectToolExecutor+ConsentGate.swift).
//

import FeatureKit
import Foundation
import ToolCore

extension DirectToolExecutor {
    /// Builds the authorization request for a `local.delete` call, or nil for any
    /// other tool and for a target inside the session's workspace: its
    /// `workingDirectory` and the `additionalWorkspaceRoots` the session's client
    /// added to it (``SessionWorkspaceRoots``; see
    /// ``deleteTargetIsInsideWorkingDirectory(_:workingDirectory:additionalRoots:)``).
    static func deleteAuthorizationRequest(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        additionalWorkspaceRoots: [URL] = [],
        delegatedIdentity: AgentToolAuthorizationRequest.DelegatedIdentity? = nil
    ) -> AgentToolAuthorizationRequest? {
        guard toolCall.name == "local.delete" else {
            return nil
        }
        let arguments = toolCall.argumentsObject
        guard let path = arguments.string("path", "file_path")?.nilIfBlank else {
            // Let the tool itself raise the missing-argument error.
            return nil
        }
        // Deleting inside the workspace the session already owns, its working
        // directory and the directories its client added, is the ordinary edit
        // surface, so it needs no consent. Only a target that escapes every one
        // of them (an absolute path, `..` traversal, or a parent reached through
        // a symlink) is gated.
        guard !deleteTargetIsInsideWorkingDirectory(
            path,
            workingDirectory: workingDirectory,
            additionalRoots: additionalWorkspaceRoots
        ) else {
            return nil
        }
        let recursive = arguments.bool("recursive") == true
        return AgentToolAuthorizationRequest(
            sessionID: sessionID,
            toolCallID: toolCall.id,
            toolName: toolCall.name,
            title: "Delete \(path)",
            kind: "destructive",
            command: "delete\(recursive ? " -r" : "") \(FeatureShellQuoting.quoted(path))",
            workingDirectory: workingDirectory.path,
            delegatedIdentity: delegatedIdentity
        )
    }

    /// Whether deleting `path` stays inside the session's workspace: its
    /// working directory or one of `additionalRoots`, the directories its
    /// client added.
    ///
    /// The path is resolved the way the file tools resolve it (tilde expansion,
    /// absolute paths kept, relative paths appended to the working directory,
    /// which stays the base of every relative path whatever the roots) and
    /// standardized, so `..` traversal cannot masquerade as a child. The
    /// parent directory is also resolved through symlinks: deleting an entry
    /// only affects that entry, so a symlink inside a root is safe to remove,
    /// while a path that reaches outside through a symlinked parent is not.
    /// Every root follows the same rule, compared by path components, and a
    /// root itself is not considered inside: deleting an authorized root is
    /// still gated. The target must be inside one root as a whole, never
    /// partly in one and partly in another.
    static func deleteTargetIsInsideWorkingDirectory(
        _ path: String,
        workingDirectory: URL,
        additionalRoots: [URL] = []
    ) -> Bool {
        let expanded = NSString(string: path).expandingTildeInPath
        let candidate = expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded).standardizedFileURL
            : workingDirectory.appendingPathComponent(expanded).standardizedFileURL
        let resolvedParent = candidate.deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .standardizedFileURL
        return ([workingDirectory] + additionalRoots).contains { workspaceRoot in
            let root = workspaceRoot.standardizedFileURL
            let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
            return isPath(resolvedParent, inside: resolvedRoot)
                && isPath(candidate, inside: root)
        }
    }

    /// Whether `candidate` is `root` or one of its descendants, comparing path
    /// components so siblings with a common textual prefix do not match.
    static func isPath(_ candidate: URL, inside root: URL) -> Bool {
        let candidatePath = candidate.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        if rootPath == "/" {
            return candidatePath.hasPrefix("/")
        }
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }
}
