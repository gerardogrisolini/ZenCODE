//
//  ZenCODEACPBridge+AdditionalDirectories.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 13/12/26.
//
//  The standard ACP `additionalDirectories` of `session/new`, `session/load`,
//  and `session/resume`: the workspace roots a client adds to a session next to
//  its `cwd`. The session's workspace is `[cwd] + additionalDirectories`; `cwd`
//  stays its main directory and the base of every relative path. The roots
//  belong to the live incarnation only: they are never saved and never restored
//  from a saved session, so the client sends the complete list again at every
//  open.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// The answer to the restore of a live session whose workspace roots
    /// change while a prompt (or another reconfiguration) holds it.
    static let liveSessionAdditionalDirectoriesBusyMessage =
        "Cannot change the additional directories of the session while a prompt is running."

    /// The workspace roots `params.additionalDirectories` adds to the session,
    /// as ACP specifies them: an array of absolute paths.
    ///
    /// - Absent, `null`, or empty: no additional root, `[]`.
    /// - An array of strings that are all absolute: the roots, in the client's
    ///   order, normalized as the session's own `cwd` is
    ///   (`AgentConfiguration.resolvedWorkingDirectory(rawValue:applyLaunchDirectoryFallback:)`
    ///   without the launch-directory fallback: standardized, symlinks
    ///   resolved), without duplicates. The directories are not required to
    ///   exist: ACP does not ask for it, and a root that is missing grants
    ///   nothing until it is created. The list may still hold the session's own
    ///   `cwd`, which the handler removes once it knows it
    ///   (``additionalDirectories(_:excluding:)``).
    ///
    /// Any other shape (a value that is not an array, an element that is not a
    /// string, a path that is empty, relative, or `~`-relative, a path with a
    /// NUL character) is `ACPError.invalidParams` (`-32602`). Handlers read it
    /// before they create, register, or load anything.
    static func additionalDirectories(from params: [String: Any]) throws -> [URL] {
        guard let value = params["additionalDirectories"], !(value is NSNull) else {
            return []
        }
        guard let entries = value as? [Any] else {
            throw invalidAdditionalDirectoriesError
        }
        var directories: [URL] = []
        var seenPaths: Set<String> = []
        for entry in entries {
            guard let path = entry as? String,
                  path.hasPrefix("/"),
                  !path.contains("\0") else {
                throw invalidAdditionalDirectoriesError
            }
            let directory = AgentConfiguration.resolvedWorkingDirectory(
                rawValue: path,
                applyLaunchDirectoryFallback: false
            )
            if seenPaths.insert(directory.path).inserted {
                directories.append(directory)
            }
        }
        return directories
    }

    private static var invalidAdditionalDirectoriesError: ACPError {
        ACPError.invalidParams(
            "additionalDirectories must be an array of absolute path strings."
        )
    }

    /// `directories` without `workingDirectory`, the main directory of the
    /// session: what the session keeps as its additional roots.
    static func additionalDirectories(
        _ directories: [URL],
        excluding workingDirectory: URL
    ) -> [URL] {
        let mainPath = workingDirectory.standardizedFileURL.path
        return directories.filter { $0.standardizedFileURL.path != mainPath }
    }

    /// The model's view of the roots: a section of the dynamic context, which
    /// is session-specific and never part of the cacheable system prefix; `nil`
    /// without roots, so a session without them composes exactly the sections
    /// it always did. The text is trimmed, as the session configuration trims
    /// the context it holds, so it stays comparable with it.
    static func additionalDirectoriesSection(_ directories: [URL]) -> String? {
        guard !directories.isEmpty else {
            return nil
        }
        let lines = [
            "Additional workspace roots (the client added them to this session's workspace, "
                + "next to the working directory; relative paths still resolve against the working directory):"
        ] + directories.map { "- \($0.path)" }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `dynamicContext` with the roots' section after it and a blank line; the
    /// section alone when the context is blank.
    static func appending(
        additionalDirectories directories: [URL],
        toDynamicContext dynamicContext: String
    ) -> String {
        guard let section = additionalDirectoriesSection(directories) else {
            return dynamicContext
        }
        return dynamicContext.nilIfBlank == nil
            ? section
            : dynamicContext + "\n\n" + section
    }

    /// `dynamicContext` as the saved session records it: without the roots'
    /// section, which is never saved, so a saved session loads (in the
    /// terminal, by `/sessions`) with the context ZenCODE composes. The
    /// context of a session whose text does not end with the section is
    /// unchanged.
    static func persistedDynamicContext(
        _ dynamicContext: String?,
        removing directories: [URL]
    ) -> String? {
        guard let dynamicContext,
              let section = additionalDirectoriesSection(directories) else {
            return dynamicContext
        }
        if dynamicContext == section {
            return nil
        }
        let suffix = "\n\n" + section
        guard dynamicContext.hasSuffix(suffix) else {
            return dynamicContext
        }
        return String(dynamicContext.dropLast(suffix.count))
    }

    /// The roots the tool layer receives while a turn of `session` runs, or
    /// `nil` when the session has none.
    static func workspaceRoots(of session: SessionState) -> SessionWorkspaceRoots? {
        session.additionalDirectories.isEmpty
            ? nil
            : SessionWorkspaceRoots(
                sessionID: session.id,
                additionalDirectories: session.additionalDirectories
            )
    }

    /// Runs `body`, the turn of an ACP session, inside what the client gives
    /// the tool layer while it runs: its text file system
    /// (`ClientTextFileSystem.current`) and the workspace roots it added
    /// (``SessionWorkspaceRoots``). Both are task-local, inherited by the
    /// tasks the turn creates, and never saved. The editor's prompts and the
    /// turns of the slot's Telegram channel both run in it, so the session's
    /// workspace is the same whichever channel starts the turn.
    static func withTurnScope<Result>(
        clientFiles: ClientTextFileSystem?,
        workspaceRoots: SessionWorkspaceRoots?,
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> Result
    ) async throws -> Result {
        try await SessionWorkspaceRoots.$current.withValue(workspaceRoots) {
            try await ClientTextFileSystem.$current.withValue(clientFiles) {
                try await body()
            }
        }
    }

    /// Applies the roots that the restore of the live incarnation `epoch` of
    /// `sessionID` brings. ACP has the client send the complete list at every
    /// `session/load` and `session/resume`, so `requested` (what
    /// ``additionalDirectories(from:)`` read, `[]` when the request has none)
    /// replaces the incarnation's roots: the omission removes them. A list
    /// equal to the session's changes nothing and reserves nothing.
    /// Otherwise it is a reconfiguration reserved in the host so that no
    /// prompt runs meanwhile (answered
    /// ``liveSessionAdditionalDirectoriesBusyMessage`` while one does): the
    /// prompt sections are composed again with the new roots, a new revision,
    /// and the runner's history, and the runner session is created again from
    /// the configuration, so the session keeps its history, epoch, controller,
    /// and title. A failed creation is logged only: the next turn creates it
    /// from the same configuration.
    ///
    /// A `session/close`, a replacement of the id, or a shutdown that lands
    /// meanwhile fences it with `lifecycleOperationFenceError()`.
    func reconcileLiveSessionAdditionalDirectories(
        _ requested: [URL],
        sessionID: String,
        epoch: UInt64,
        operation: UInt64
    ) async throws {
        guard let session = liveSession(id: sessionID, epoch: epoch) else {
            return
        }
        let directories = Self.additionalDirectories(requested, excluding: URL(fileURLWithPath: session.cwd))
        guard directories.map(\.path) != session.additionalDirectories.map(\.path) else {
            return
        }
        let (reservation, _) = try await reserveReconfiguration(
            of: session,
            busyMessage: Self.liveSessionAdditionalDirectoriesBusyMessage
        )
        do {
            try ensureLifecycleOperationLive(operation)
            // The history the runner holds now, the turns another channel of
            // the slot ran included: the reservation keeps every turn out.
            let snapshot = await sessionRunner.snapshotSession(id: sessionID)
            try ensureLifecycleOperationLive(operation)
            guard var current = liveSession(id: sessionID, epoch: epoch) else {
                throw lifecycleOperationFenceError()
            }
            current.additionalDirectories = directories
            let configuration = reconfiguredLiveSessionConfiguration(
                of: current,
                allowedToolNames: current.configuration.allowedToolNames,
                history: snapshot?.history ?? current.configuration.history
            )
            // Written while the reservation keeps every prompt out: the next
            // one reads the new roots and the context that names them.
            updateLiveSession(id: sessionID, epoch: epoch) { live in
                live = sessionState(
                    configuration: configuration,
                    selectedAgent: live.selectedAgent,
                    inheriting: live
                )
                live.additionalDirectories = directories
            }
            // Only a runner that holds the session is told: an entry without
            // a runner session gets one from its first turn.
            if snapshot != nil {
                do {
                    try await sessionRunner.createSession(configuration: configuration)
                } catch {
                    ZenLogger.warning(
                        .viewModelRuntime,
                        "ACP session \(sessionID) keeps its workspace roots for its next turn: \(error.localizedDescription)"
                    )
                }
                try await ensureLifecycleOperationLiveAfterSessionWrite(
                    operation,
                    sessionID: sessionID
                )
            }
            guard await host.releaseReconfiguration(reservation) else {
                throw lifecycleOperationFenceError()
            }
        } catch {
            await host.releaseReconfiguration(reservation)
            throw error
        }
    }
}
