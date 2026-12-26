//
//  ZenCODEACPBridge+SessionPersistence.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/11/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The saved session an ACP session is saved as, remembered by the live
/// incarnation (``ZenCODEACPBridge/SessionState/savedSessionLink``) so that
/// every save after the first one writes the same file without reading it
/// again. A same-incarnation reconstruction keeps it; a close, a
/// `session/delete`, and the shutdown drop it with the session's entry.
struct ACPSavedSessionLink: Sendable {
    /// The name of the saved session, stable for the life of the session.
    let name: String
    /// When the saved session was first saved.
    let createdAt: Date
    /// The checkpoint tree of the saved session the incarnation was restored
    /// from, updated by every save (``SessionCheckpointTree/mergingHistory(_:)``);
    /// `nil` for a session that was not restored from a file, whose tree is
    /// built from its history on every save.
    let checkpointTree: SessionCheckpointTree?
}

/// The conversation of every ACP session is kept as a saved session of its
/// project (``TerminalSavedSession``, written by ``TerminalSessionStore``),
/// marked with ``TerminalSavedSession/acpAutosaveChannel``: `/sessions` lists,
/// loads, and deletes it like any other, and a client that reopens it after
/// `zen --acp` restarted (`session/load` or `session/resume` with only
/// `sessionId`, `cwd`, and `mcpServers`, as ACP specifies) finds it again by
/// the session's id.
///
/// The saved `history` is what the model saw, the context Xcode sends before
/// the operator's text included. The saved session is named after, and
/// presents (`transcriptHistory`), the operator's text alone, as the terminal's
/// `/sessions save` presents the conversation it saves: the live session
/// remembers it per prompt (``ZenCODEACPBridge/SessionState/promptDisplayTexts``,
/// registered when the turn is routed, see
/// ``ZenCODEACPBridge/promptDisplayText(of:removingXcodeContext:)``), and a
/// restored session recovers it from the file
/// (``promptDisplayTexts(restoring:)``). A conversation with no such prompt
/// has no `transcriptHistory`.
///
/// A session is saved at the end of every turn of the editor, where the live
/// session adopts the runner's snapshot (`refreshSessionStateIfAvailable`,
/// also after `/plan load`), after every turn the slot's Telegram channel
/// runs (``saveSessionHistoryAfterTurn(of:)``), and as soon as a `/skills` line
/// applies a selection, so that the choice does not wait for a turn (see
/// `routeACPSkillsCommand`). A save is best effort: a
/// failure is logged and never changes a reply, the outcome of a turn, or the
/// session, and the client is told nothing. It runs on the bridge, in order,
/// not in a detached task: what it needs from the runner is read first, then
/// the file is written in one synchronous step, only while the incarnation it
/// was read for is still live, so a save in progress never writes a file
/// after `session/close` or `session/delete`. The saved-session index
/// (`sessions.json`) is not touched: it records the explicit saves.
extension ZenCODEACPBridge {
    /// The saved session that `session/load` or `session/resume` of the
    /// session `sessionID`, which the process does not hold, restores: among
    /// the saved sessions of that id in the project of `workingDirectory`, the
    /// one ACP saved, else the most recently saved; `nil` when there is none
    /// that can be read.
    func savedACPSession(id sessionID: String, workingDirectory: URL) -> TerminalSavedSession? {
        TerminalSessionStore.savedSession(
            sessionID: sessionID,
            workingDirectory: workingDirectory,
            preferringAutosaveChannel: TerminalSavedSession.acpAutosaveChannel
        )
    }

    /// Saves the live incarnation `epoch` of `sessionID` with `snapshot`, the
    /// runner's snapshot of its session. The dynamic context
    /// leading the history is not saved, and an empty conversation saves
    /// nothing, so a session without turns leaves no file.
    func saveSession(
        sessionID: String,
        epoch: UInt64,
        snapshot: AgentRuntimeSessionSnapshot
    ) async {
        let conversation = AgentRuntimeDynamicContext.separating(from: snapshot.history).history
        guard !conversation.isEmpty,
              liveSession(id: sessionID, epoch: epoch) != nil else {
            return
        }
        // Read before the write, as the terminal's save reads it; the
        // incarnation is checked again after the hop.
        let taskGraph = try? await sessionRunner.taskGraphSnapshot(sessionID: sessionID, graphID: nil)
        guard let workingDirectory = writeSavedSession(
            sessionID: sessionID,
            epoch: epoch,
            snapshot: snapshot,
            conversation: conversation,
            taskGraph: taskGraph
        ) else {
            return
        }
        // The host's shell lists the project's saved sessions.
        await host.savedSessionsDidChange(in: workingDirectory)
    }

    /// Saves the conversation of the live session whose incarnation runs
    /// `controller`, after a turn another channel of its slot (Telegram) ran
    /// on it: the runner's snapshot, with the selections of the session's
    /// configuration. The session itself is left as it is, but on a v2
    /// connection, where it takes the history as it does after the editor's
    /// turns: an option the client sets makes the next turn start from the
    /// session's own configuration, which must know this turn. A session that
    /// closed or was replaced while the snapshot was read is not saved.
    func saveSessionHistoryAfterTurn(of controller: ChatSessionController) async {
        guard let session = liveSession(of: controller) else {
            return
        }
        guard protocolVersion == .v1 else {
            await refreshSessionStateIfAvailable(
                sessionID: session.id,
                preservingAllowedToolNames: session.allowedToolNames,
                expectedEpoch: session.epoch
            )
            return
        }
        guard let snapshot = await sessionRunner.snapshotSession(id: session.id) else {
            return
        }
        settleUserMessages(sessionID: session.id, epoch: session.epoch, snapshot: snapshot)
        await saveSession(sessionID: session.id, epoch: session.epoch, snapshot: snapshot)
    }

    /// Writes the saved session of the live incarnation `epoch` of
    /// `sessionID`, without suspending, and returns the working directory of
    /// the project it was saved in; `nil` when the incarnation is no longer
    /// live or the write failed (logged). The first save names the session
    /// (``newSavedSessionLink(sessionID:workingDirectory:transcript:now:)``)
    /// and the incarnation remembers the name for the next ones, but the name
    /// is checked again before every write: a name another session took
    /// meanwhile (a name that was free and then was not, or a second `zen
    /// --acp` process) never has its file overwritten. The name check and the
    /// write happen under one project-wide lock, so two processes cannot pick
    /// the same name. The prompts the live session has a display text for are
    /// presented with it in the transcript, while `history` stays as the
    /// runner holds it.
    private func writeSavedSession(
        sessionID: String,
        epoch: UInt64,
        snapshot: AgentRuntimeSessionSnapshot,
        conversation: [AgentRuntimeMessage],
        taskGraph: TaskGraphSnapshot?
    ) -> URL? {
        guard let live = liveSession(id: sessionID, epoch: epoch) else {
            return nil
        }
        let configuration = live.configuration
        let workingDirectory = URL(fileURLWithPath: configuration.workingDirectoryPath)
        let now = Date()
        let transcript = conversation.map { message -> AgentRuntimeMessage in
            guard message.role == .user,
                  let displayText = live.promptDisplayTexts[message.content.trimmingCharacters(in: .whitespacesAndNewlines)] else {
                return message
            }
            return message.replacing(content: displayText)
        }
        return withSessionDirectoryLock(for: workingDirectory) {
            writeLockedSavedSession(
                live: live,
                sessionID: sessionID,
                epoch: epoch,
                snapshot: snapshot,
                conversation: conversation,
                transcript: transcript,
                taskGraph: taskGraph,
                configuration: configuration,
                workingDirectory: workingDirectory,
                now: now
            )
        }
    }

    /// The body of ``writeSavedSession(sessionID:epoch:snapshot:conversation:taskGraph:)``
    /// under the project's saved-session lock.
    private func writeLockedSavedSession(
        live: SessionState,
        sessionID: String,
        epoch: UInt64,
        snapshot: AgentRuntimeSessionSnapshot,
        conversation: [AgentRuntimeMessage],
        transcript: [AgentRuntimeMessage],
        taskGraph: TaskGraphSnapshot?,
        configuration: AgentCoreSessionConfiguration,
        workingDirectory: URL,
        now: Date
    ) -> URL? {
        let link = resolvedSavedSessionLink(
            live.savedSessionLink,
            sessionID: sessionID,
            workingDirectory: workingDirectory,
            transcript: transcript,
            now: now
        )
        let checkpointTree = link.checkpointTree?.mergingHistory(conversation)
            ?? SessionCheckpointTree.fromLinearHistory(conversation, sessionID: sessionID)
        let savedSession = TerminalSavedSession(
            name: link.name,
            sessionID: sessionID,
            cacheKey: snapshot.cacheKey,
            workingDirectoryPath: configuration.workingDirectoryPath,
            createdAt: link.createdAt,
            savedAt: now,
            modelID: configuration.modelID,
            agentID: configuration.agentID,
            agentName: configuration.agentName,
            selectedTools: live.selectedAgent?.tools ?? [],
            // The skills the session ran with, which are the agent's unless a
            // `/skills` line selected others.
            selectedSkillNames: effectiveAgentSkills(
                sessionID: sessionID,
                selectedAgent: live.selectedAgent
            ).map(\.canonicalName).sorted(),
            thinkingSelection: configuration.thinkingSelection?.rawValue,
            contextWindow: nil,
            // The text the client appended to the system prompt is never saved:
            // the saved session holds the prompt ZenCODE composes, so
            // `/sessions` loads it without the text.
            systemPrompt: Self.persistedSystemPrompt(
                snapshot.systemPrompt,
                removing: live.clientSystemPrompt
            ),
            // Nor are the workspace roots the client added, which the dynamic
            // context names: the saved session holds the context ZenCODE
            // composes, and a restore of ACP composes it anew.
            dynamicContext: Self.persistedDynamicContext(
                snapshot.dynamicContext,
                removing: live.additionalDirectories
            ),
            history: conversation,
            transcriptHistory: transcript == conversation ? nil : transcript,
            activePlan: nil,
            queuedPlans: nil,
            taskGraph: taskGraph,
            checkpointTree: checkpointTree,
            autosaveChannel: TerminalSavedSession.acpAutosaveChannel,
            // Written only for a `/skills` choice, so a restore reads an empty
            // selection above as one.
            skillSelectionIsExplicit: live.skillOverride != nil ? true : nil,
            // The ids the client knows its messages by, so that a replay after
            // a restart gives them again; a v1 connection only carries over the
            // ones the session was restored with.
            userMessages: live.userMessages.savedRecords(for: conversation)
        )
        do {
            _ = try TerminalSessionStore.save(savedSession)
        } catch {
            ZenLogger.warning(
                .sessionService,
                "Could not save ACP session \(sessionID) as '\(link.name)': \(error.localizedDescription)"
            )
            return nil
        }
        updateLiveSession(id: sessionID, epoch: epoch) { session in
            session.savedSessionLink = ACPSavedSessionLink(
                name: link.name,
                createdAt: link.createdAt,
                checkpointTree: link.checkpointTree == nil ? nil : checkpointTree
            )
            // Only the prompts the conversation still holds keep their display
            // text: a compaction drops the others for good.
            let prompts = Set(conversation.lazy.filter { $0.role == .user }.map {
                $0.content.trimmingCharacters(in: .whitespacesAndNewlines)
            })
            session.promptDisplayTexts = session.promptDisplayTexts.filter { prompts.contains($0.key) }
        }
        return workingDirectory
    }

    /// The display texts of a session restored from `savedSession`, by the
    /// prompt the history holds: the user messages of the transcript that the
    /// history presents otherwise, paired in order. A saved session without
    /// transcript, or whose transcript has another number of user messages
    /// than its history (a compacted one), has none.
    static func promptDisplayTexts(restoring savedSession: TerminalSavedSession) -> [String: String] {
        guard let transcriptHistory = savedSession.transcriptHistory else {
            return [:]
        }
        let prompts = AgentRuntimeDynamicContext.separating(from: savedSession.history).history
            .filter { $0.role == .user }
        let displayed = AgentRuntimeDynamicContext.separating(from: transcriptHistory).history
            .filter { $0.role == .user }
        guard prompts.count == displayed.count else {
            return [:]
        }
        var texts: [String: String] = [:]
        for (prompt, display) in zip(prompts, displayed) where prompt.content != display.content {
            texts[prompt.content.trimmingCharacters(in: .whitespacesAndNewlines)] = display.content
        }
        return texts
    }

    /// The saved session the first save of `sessionID` writes, in the project
    /// of `workingDirectory`: named after the first prompt of `transcript`, so
    /// after the operator's text without the context Xcode sent
    /// (``ChatSessionController/derivedSessionName(fromFirstPromptIn:)``), or
    /// after the session id without a prompt with text. A name that a saved
    /// session of another session already has, or whose file cannot be read,
    /// is never overwritten: ` (2)`, ` (3)`, … is added until the name is
    /// free. A saved session of this same session with the chosen name keeps
    /// its creation date.
    private func newSavedSessionLink(
        sessionID: String,
        workingDirectory: URL,
        transcript: [AgentRuntimeMessage],
        now: Date
    ) -> ACPSavedSessionLink {
        let baseName = ChatSessionController.derivedSessionName(fromFirstPromptIn: transcript)?.nilIfBlank
            ?? sessionID
        let free = freeSavedSessionName(baseName, for: sessionID, workingDirectory: workingDirectory)
        return ACPSavedSessionLink(name: free.name, createdAt: free.ownFile?.header.createdAt ?? now, checkpointTree: nil)
    }

    /// The first of `baseName`, `baseName (2)`, `baseName (3)`, … that the session
    /// `sessionID` can be saved under in the project of `workingDirectory`: no
    /// saved session of another session has it, no live one of the connection is
    /// going to, and its file can be read. With the saved session of this same
    /// session that already has that name, if any: `canReplace` tells whether the
    /// session can be saved over it.
    func freeSavedSessionName(
        _ baseName: String,
        for sessionID: String,
        workingDirectory: URL,
        canReplace: (TerminalSavedSessionFile) -> Bool = { _ in true }
    ) -> (name: String, ownFile: TerminalSavedSessionFile?) {
        let directoryURL = TerminalSessionStore.sessionsDirectoryURL(for: workingDirectory)
        let files = TerminalSessionStore.savedSessionFiles(in: directoryURL)
        let projectKey = TerminalSessionStore.projectKey(for: workingDirectory)
        let liveNames = Set(sessions.values.compactMap { session -> String? in
            guard session.id != sessionID,
                  TerminalSessionStore.projectKey(for: URL(fileURLWithPath: session.cwd)) == projectKey else {
                return nil
            }
            return session.savedSessionLink?.name
        })
        func ownFile(named name: String) -> TerminalSavedSessionFile? {
            let fileURL = directoryURL.appendingPathComponent(TerminalSessionStore.filename(for: name))
            return files.first {
                $0.url.standardizedFileURL == fileURL.standardizedFileURL && $0.header.sessionID == sessionID
            }
        }
        func isTaken(_ name: String) -> Bool {
            if liveNames.contains(name) || files.contains(where: { $0.header.name == name && $0.header.sessionID != sessionID }) {
                return true
            }
            let fileURL = directoryURL.appendingPathComponent(TerminalSessionStore.filename(for: name))
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }
            return ownFile(named: name).map { !canReplace($0) } ?? true
        }
        var name = baseName
        var suffix = 2
        while isTaken(name) {
            name = "\(baseName) (\(suffix))"
            suffix += 1
        }
        return (name, ownFile(named: name))
    }

    /// The link a save of `sessionID` writes under: the one the incarnation
    /// already has while its name is still free for it, else a new one. A name
    /// another session took meanwhile — the file of that name belongs to a
    /// different session, or cannot be read as a session — is never
    /// overwritten: the session saves under the next free name instead.
    private func resolvedSavedSessionLink(
        _ link: ACPSavedSessionLink?,
        sessionID: String,
        workingDirectory: URL,
        transcript: [AgentRuntimeMessage],
        now: Date
    ) -> ACPSavedSessionLink {
        guard let link,
              savedSessionNameIsFree(link.name, for: sessionID, workingDirectory: workingDirectory) else {
            var fresh = newSavedSessionLink(
                sessionID: sessionID,
                workingDirectory: workingDirectory,
                transcript: transcript,
                now: now
            )
            // A tree the incarnation already built describes a conversation
            // another file holds; it is not carried over to the new name.
            fresh = ACPSavedSessionLink(
                name: fresh.name,
                createdAt: fresh.createdAt,
                checkpointTree: nil
            )
            return fresh
        }
        return link
    }

    /// Whether `name` can be written by the session `sessionID` in the project
    /// of `workingDirectory`: the file does not exist, or it is that session's.
    /// A file that exists but cannot be read as a saved session of the current
    /// version is not free either: overwriting it would lose a session whose
    /// owner cannot be established.
    private func savedSessionNameIsFree(
        _ name: String,
        for sessionID: String,
        workingDirectory: URL
    ) -> Bool {
        let directoryURL = TerminalSessionStore.sessionsDirectoryURL(for: workingDirectory)
        let fileURL = directoryURL
            .appendingPathComponent(TerminalSessionStore.filename(for: name))
            .standardizedFileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return true
        }
        return TerminalSessionStore.savedSessionFiles(in: directoryURL).first {
            $0.url.standardizedFileURL == fileURL
        }?.header.sessionID == sessionID
    }

    /// Runs `body` while holding the project's saved-session lock, which the
    /// processes that save into the same project share: the name check and the
    /// write of one save are one step for all of them, so two `zen --acp`
    /// processes (or two channels of one process) cannot choose the same free
    /// name and overwrite each other. A lock that cannot be taken (an
    /// unsupported filesystem, a read-only directory) does not stop a save: the
    /// check before the write still holds within the process.
    func withSessionDirectoryLock<Value>(
        for workingDirectory: URL,
        _ body: () throws -> Value
    ) rethrows -> Value {
        let directoryURL = TerminalSessionStore.sessionsDirectoryURL(for: workingDirectory)
        let lockURL = directoryURL.appendingPathComponent(".acp-save.lock")
        try? FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else {
            return try body()
        }
        defer { Self.closeFileDescriptor(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else {
            return try body()
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }

    /// Closes a descriptor opened for the save lock. The qualified call avoids
    /// the instance `close` the bridge inherits.
    private static func closeFileDescriptor(_ descriptor: Int32) {
        #if canImport(Darwin)
        _ = Darwin.close(descriptor)
        #elseif canImport(Glibc)
        _ = Glibc.close(descriptor)
        #endif
    }

    /// `session/delete` of `sessionID`: deletes, in every project, the saved
    /// sessions of that id that ACP saved by itself, each with its DS4
    /// checkpoint and its entry in the saved-session index, then tells the
    /// host which projects changed. The saved sessions of that id that the
    /// user saved with `/sessions` stay. Nothing to delete is not an error; a
    /// file that cannot be removed ends the deletion with its error, after
    /// the files already removed.
    func deleteAutosavedSessions(sessionID: String) async throws {
        let files = TerminalSessionStore.autosavedSessionFiles(
            sessionID: sessionID,
            autosaveChannel: TerminalSavedSession.acpAutosaveChannel
        )
        var changedWorkspaces: [URL] = []
        var deletionError: Error?
        for file in files {
            do {
                guard try TerminalSessionStore.deleteSavedSessionFile(file) else {
                    continue
                }
            } catch {
                deletionError = error
                break
            }
            removeSavedSessionIndexEntry(of: file.header)
            let workspace = URL(fileURLWithPath: file.header.workingDirectoryPath).standardizedFileURL
            if !changedWorkspaces.contains(workspace) {
                changedWorkspaces.append(workspace)
            }
        }
        for workspace in changedWorkspaces {
            await host.savedSessionsDidChange(in: workspace)
        }
        if let deletionError {
            throw deletionError
        }
    }

    /// Removes a saved session that was deleted, or has another name now, from the
    /// saved-session index, as the controller does when `/sessions` deletes one. A
    /// failure is logged: the session itself is gone.
    func removeSavedSessionIndexEntry(of header: TerminalSavedSessionHeader) {
        do {
            try SavedSessionsStore().removeSavedSession(
                projectPath: header.workingDirectoryPath,
                sessionName: header.name
            )
        } catch {
            ZenLogger.warning(
                .memory,
                "failed to remove \(header.name) from the saved-session index: \(error.localizedDescription)"
            )
        }
    }
}
