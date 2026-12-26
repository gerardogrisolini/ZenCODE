//
//  ZenCODEACPBridge+SessionTitle.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  session/set_title of both versions of ACP: the title of a session is the name
//  of its saved session, so a rename changes that name, and the title is found
//  again in `session/list`, in `/sessions`, and after a restart.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// The most characters of a title a client sets, and the most bytes: it is
    /// part of a file name.
    private static let maximumTitleLength = (characters: 80, bytes: 160)

    /// `session/set_title`: renames a session that is live, or that ACP saved by
    /// itself (the ones `session/list` lists), and answers with the title it has
    /// now. No turn is touched, and from here on none names the session.
    ///
    /// A live session without a saved turn has no file yet: it keeps the title
    /// for the first one, as it keeps everything else.
    func setSessionTitle(id: JSONValue?, params: [String: Any]) async throws {
        try ensureNotShutDown()
        guard let sessionID = protocolVersion == .v2 ? Self.sessionIDV2(from: params) : Self.sessionID(from: params) else {
            throw ACPError.invalidParams("session/set_title requires params.sessionId.")
        }
        guard let title = (params["title"] as? String).flatMap(Self.normalizedTitle) else {
            throw ACPError.invalidParams("session/set_title requires params.title, a text that is not blank.")
        }
        // The turn a close cancels is saved before the close ends.
        while let closing = sessionClosings[sessionID] {
            await closing.task.value
        }
        try ensureNotShutDown()
        // A restore has read the saved session under its old name.
        guard sessionRestores[sessionID] == nil else {
            let message = Self.sessionRestoreBusyMessage(sessionID)
            throw protocolVersion == .v2 ? ACPError.invalidRequest(message) : ACPError.invalidParams(message)
        }
        let renamed = try rename(sessionID, to: title)
        // In this order: the last title a client reads is the last one set.
        if sessions[sessionID] != nil {
            // Without `updatedAt`: a rename is no activity of the session.
            await writer.sendSessionUpdate(sessionID: sessionID, update: .object([
                "sessionUpdate": .string("session_info_update"),
                "title": .string(renamed.title)
            ]))
        }
        await writer.sendResultIfRequest(id: id, result: .object(["title": .string(renamed.title)]))
        await host.savedSessionsDidChange(in: renamed.workingDirectory)
    }

    /// Gives the session `sessionID` the name `title`, or the next free one, in
    /// one step: no save of the session comes in between.
    private func rename(_ sessionID: String, to title: String) throws -> (title: String, workingDirectory: URL) {
        let live = sessions[sessionID]
        let saved = live == nil ? ACPSessionList.newest(of: TerminalSessionStore.autosavedSessionFiles(
            sessionID: sessionID,
            autosaveChannel: TerminalSavedSession.acpAutosaveChannel
        )) : nil
        guard let workingDirectoryPath = live?.configuration.workingDirectoryPath ?? saved?.header.workingDirectoryPath else {
            throw ACPError.sessionNotFound(sessionID)
        }
        let workingDirectory = URL(fileURLWithPath: workingDirectoryPath)
        let name = try withSessionDirectoryLock(for: workingDirectory) {
            let currentName = saved?.header.name ?? live?.savedSessionLink?.name
            // Another saved session of this id, one the user saved for instance,
            // keeps its name.
            let name = freeSavedSessionName(title, for: sessionID, workingDirectory: workingDirectory) {
                $0.header.name == currentName
            }.name
            let file = saved ?? live?.savedSessionLink.flatMap { link in
                TerminalSessionStore.savedSessionFiles(
                    in: TerminalSessionStore.sessionsDirectoryURL(for: workingDirectory)
                ).first { $0.header.name == link.name && $0.header.sessionID == sessionID }
            }
            if let file, name != currentName {
                do {
                    if try TerminalSessionStore.renameSavedSessionFile(
                        file, to: name, autosaveChannel: TerminalSavedSession.acpAutosaveChannel
                    ) {
                        removeSavedSessionIndexEntry(of: file.header)
                    }
                } catch {
                    throw ACPError.internalError("The title could not be saved: \(error.localizedDescription)")
                }
            }
            return name
        }
        if let live {
            updateLiveSession(id: sessionID, epoch: live.epoch) { session in
                session.sessionTitle = name
                session.savedSessionLink = ACPSavedSessionLink(
                    name: name,
                    createdAt: live.savedSessionLink?.createdAt ?? Date(),
                    checkpointTree: live.savedSessionLink?.checkpointTree
                )
            }
        }
        return (name, workingDirectory)
    }

    /// `title` on one line, without control characters and repeated spaces, and
    /// cut to a length a file name can have; `nil` when nothing is left.
    static func normalizedTitle(_ title: String) -> String? {
        let line = title.split { character in
            character.isWhitespace || character.unicodeScalars.allSatisfy { $0.properties.generalCategory == .control }
        }.joined(separator: " ")
        guard line.count > maximumTitleLength.characters || line.utf8.count > maximumTitleLength.bytes else {
            return line.nilIfBlank
        }
        var cut = line.prefix(maximumTitleLength.characters - 3)
        while cut.utf8.count > maximumTitleLength.bytes - 3 || cut.last == " " {
            cut.removeLast()
        }
        return "\(cut)..."
    }
}
