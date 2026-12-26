//
//  ZenCODEACPBridge+SessionSetupV2.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The ACP v2 setup of a session: session/new and session/resume. The request
//  is validated here; the session is created and restored by the same code as
//  in v1.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// The `sessionId` of a v2 request, whose parameters have one name each: the
    /// other names v1 reads (``sessionID(from:)``) mean nothing here.
    static func sessionIDV2(from params: [String: Any]) -> String? {
        (params["sessionId"] as? String)?.nilIfBlank
    }

    /// The session `params.sessionId` names, active on the connection. A
    /// session that a `session/resume` is still opening is not: it becomes
    /// active when that request succeeds, not when its history has arrived. One
    /// that is closing is not active any more, from the start of its close.
    func activeSessionV2(from params: [String: Any]) throws -> SessionState {
        guard let sessionID = Self.sessionIDV2(from: params) else {
            throw ACPError.invalidParams("Missing or invalid params.sessionId.")
        }
        guard let session = activeSessionV2(id: sessionID) else {
            throw ACPError.sessionNotFound(sessionID)
        }
        return session
    }

    /// The session `sessionID` while it is active, as above.
    func activeSessionV2(id sessionID: String) -> SessionState? {
        guard sessionRestores[sessionID] == nil, !isClosing(sessionID) else { return nil }
        return sessions[sessionID]
    }

    /// `session/new`.
    func newSessionV2(id: JSONValue?, params: [String: Any]) async throws {
        try ensureConfigured()
        try await openNewSession(ACPSessionSetup(v2: params, method: "session/new"), id: id)
    }

    /// `session/resume`: synchronizes a session that is active, or makes active
    /// one the agent still has.
    ///
    /// Before the answer the client receives, in this order: the history it
    /// asked for and `replay_complete`, what the session did meanwhile, its
    /// title, its child sessions, its background work, and its current state.
    ///
    /// A session that is closing ends first, with the answer of its close: the
    /// resume then opens it again from what was saved.
    func resumeSessionV2(id: JSONValue?, params: [String: Any]) async throws {
        try ensureConfigured()
        let request = try ACPV2ResumeRequest(params)
        let sessionID = request.sessionID
        let closing = sessionClosings[sessionID]
        // A restore a close interrupted ends with that close.
        guard closing == nil ? sessionRestores[sessionID] == nil : closing?.waitingResume == nil else {
            throw ACPError.invalidRequest(Self.sessionRestoreBusyMessage(sessionID))
        }
        // Claimed before the first suspension, as in v1.
        let operation = try registerLifecycleOperation()
        defer { finishLifecycleOperation(operation) }
        if closing == nil, let session = sessions[sessionID] {
            bindLifecycleOperation(operation, sessionID: sessionID, epoch: session.epoch)
            await resumeActiveSession(session, request, id: id, operation: operation)
            return
        }
        defer { releaseSessionRestore(sessionID, operation: operation) }
        if let closing {
            // The claim of the id comes with the end of the close.
            sessionClosings[sessionID]?.waitingResume = operation
            await closing.task.value
            try ensureLifecycleOperationLive(operation)
        } else {
            sessionRestores[sessionID] = operation
        }
        try await resumeInactiveSession(request, id: id, operation: operation)
    }

    // MARK: - Resume

    /// Resumes a session that is active on the connection. It stays so whatever
    /// happens, and its work goes on: a failure is answered here, because the
    /// updates held back by a replay that stopped follow the error.
    private func resumeActiveSession(
        _ session: SessionState,
        _ request: ACPV2ResumeRequest,
        id: JSONValue?,
        operation: UInt64
    ) async {
        let sessionID = session.id
        let epoch = session.epoch
        var didBeginReplay = false
        var isReplaying = false
        var handlerToken: UUID?
        defer { handlerToken.map { leavePromptHandler(sessionID: sessionID, token: $0) } }
        let failedServerNames: [String]
        do {
            if !request.replaysHistory {
                // The client forgot the children of the session when it asked. A
                // replay starts from there by itself.
                await writer.forgetChildSessions(of: sessionID)
            }
            try ensureWorkingDirectory(of: session, matches: request.setup)
            failedServerNames = try await reconcileLiveSession(
                with: request.setup,
                sessionID: sessionID,
                epoch: epoch,
                operation: operation
            )
            applyInitialValues(request.setup.initialValues, sessionID: sessionID, epoch: epoch)
            // From here on this request writes for the session, and soon ends
            // when a close fences it: the close waits for it.
            handlerToken = enterPromptHandler(sessionID: sessionID)
            if request.replaysHistory {
                guard await writer.beginReplay(sessionID: sessionID) else {
                    throw ACPError.invalidRequest(Self.replayInProgressMessage(sessionID))
                }
                didBeginReplay = true
                isReplaying = true
                try await replayHistoryV2(sessionID: sessionID, epoch: epoch, operation: operation)
                await writer.endReplay(sessionID: sessionID)
                isReplaying = false
            }
            await presentCurrentState(sessionID: sessionID, epoch: epoch)
            try ensureLifecycleOperationLive(operation)
        } catch {
            if didBeginReplay {
                await writer.failReplay(sessionID: sessionID, id: id, error: Self.failureAnswer(to: error))
            } else {
                await answerFailure(error, id: id)
            }
            if isReplaying {
                await writer.endReplay(sessionID: sessionID)
            }
            // What the request had already changed stays changed.
            let configuration = liveSession(id: sessionID, epoch: epoch)?.configuration
            if configuration?.modelID != session.configuration.modelID
                || configuration?.thinkingSelection != session.configuration.thinkingSelection {
                await publishConfigOptions(sessionID: sessionID, epoch: epoch)
            }
            await publishAvailableCommands(sessionID: sessionID, epoch: epoch)
            // The client dropped what the children do and what it can send for
            // them when it asked, and what it heard of that meanwhile.
            updateChildSessions(sessionID: sessionID, epoch: epoch) { children in
                children.repeatAnnouncements()
                children.repeatStates()
            }
            await writeSubAgentPresentation(sessionID: sessionID, epoch: epoch)
            return
        }
        await answerResume(request, id: id, result: sessionSetupResult(sessionID: sessionID, includeSessionID: false))
        await presentUnavailableMCPServers(failedServerNames, sessionID: sessionID)
    }

    /// Makes a session active again. Until it succeeds the client hears only of
    /// the replay it asked for, and nothing at all once it failed.
    private func resumeInactiveSession(
        _ request: ACPV2ResumeRequest,
        id: JSONValue?,
        operation: UInt64
    ) async throws {
        let sessionID = request.sessionID
        await writer.openSession(sessionID)
        // From here on: a turn from Telegram can start as soon as the session
        // is live again, and what it reports belongs after the replay.
        if request.replaysHistory {
            guard await writer.beginReplay(sessionID: sessionID) else {
                throw ACPError.invalidRequest(Self.replayInProgressMessage(sessionID))
            }
        }
        let restored: ACPRestoredSession
        do {
            restored = try await openRestoredSession(
                sessionID: sessionID,
                setup: request.setup,
                operation: operation
            ) { [self] epoch, _ in
                if request.replaysHistory {
                    try await replayHistoryV2(sessionID: sessionID, epoch: epoch, operation: operation)
                    await writer.endReplay(sessionID: sessionID)
                }
                await presentCurrentState(sessionID: sessionID, epoch: epoch)
                try ensureLifecycleOperationLive(operation)
            }
            try ensureLifecycleOperationLive(operation)
        } catch {
            // The attempt is over, wherever it failed: nobody waits for what it
            // asked the client, and nothing of it is written, or repeated by the
            // next resume, any more.
            await writer.endSession(sessionID)
            throw restoreFailure(error, of: request.sessionID, with: request.setup)
        }
        // Active from here on: a prompt the client sends as soon as it reads
        // the answer must find it so, and a close waits for what this request
        // still writes.
        let result = sessionSetupResult(sessionID: sessionID, includeSessionID: false)
        let handlerToken = enterPromptHandler(sessionID: sessionID)
        defer { leavePromptHandler(sessionID: sessionID, token: handlerToken) }
        releaseSessionRestore(sessionID, operation: operation)
        await answerResume(request, id: id, result: result)
        guard isLifecycleOperationLive(operation) else {
            return
        }
        await presentUnavailableMCPServers(restored.failedServerNames, sessionID: sessionID)
        await publishAvailableCommands(sessionID: sessionID, epoch: restored.epoch)
        await startTaskGraphObserverIfNeeded(sessionID: sessionID, epoch: restored.epoch)
    }

    /// Answers a resume that succeeded, which ends its replay.
    private func answerResume(_ request: ACPV2ResumeRequest, id: JSONValue?, result: JSONValue) async {
        if request.replaysHistory {
            await writer.answerReplay(sessionID: request.sessionID, id: id, result: result)
        } else {
            await writer.sendResultIfRequest(id: id, result: result)
        }
    }

    /// Gives the client the current title, child sessions, background work, and
    /// state of a session it resumes, all on the wire when it returns: another resume may
    /// be replaying the session, and hold them back until it ends.
    private func presentCurrentState(sessionID: String, epoch: UInt64) async {
        guard let session = liveSession(id: sessionID, epoch: epoch) else {
            return
        }
        if let title = session.sessionTitle {
            // Without `updatedAt`: a resume is no activity of the session.
            await writer.sendSessionUpdate(sessionID: sessionID, update: .object([
                "sessionUpdate": .string("session_info_update"),
                "title": .string(title)
            ]))
        }
        await presentCurrentActivity(sessionID: sessionID, epoch: epoch)
        await writer.waitForReplayEnd(sessionID: sessionID)
    }

    /// A session keeps its working directory: a request that names another one
    /// is refused, instead of going on in a directory the client did not name.
    func ensureWorkingDirectory(of session: SessionState, matches setup: ACPSessionSetup) throws {
        guard Self.resolvedWorkingDirectory(of: setup)
            == URL(fileURLWithPath: session.cwd).standardizedFileURL else {
            throw Self.workingDirectoryMismatchError(session.id)
        }
    }

    /// The answer to a request about the saved session `sessionID` that failed
    /// with `error`. A session that is not in the directory of the request may be
    /// in another one: then it is the request that is wrong, and the client must
    /// not take the session as gone.
    func restoreFailure(_ error: any Error, of sessionID: String, with setup: ACPSessionSetup) -> any Error {
        guard let failure = error as? ACPError,
              failure.code == ACPError.sessionNotFound(sessionID).code else {
            return error
        }
        let workingDirectory = Self.resolvedWorkingDirectory(of: setup)
        let isElsewhere = TerminalSessionStore.autosavedSessionFiles(
            sessionID: sessionID,
            autosaveChannel: TerminalSavedSession.acpAutosaveChannel
        ).contains { file in
            URL(fileURLWithPath: file.header.workingDirectoryPath).standardizedFileURL != workingDirectory
        }
        return isElsewhere ? Self.workingDirectoryMismatchError(sessionID) : error
    }

    static func resolvedWorkingDirectory(of setup: ACPSessionSetup) -> URL {
        AgentConfiguration.resolvedWorkingDirectory(
            rawValue: workingDirectory(from: setup.params) ?? "/",
            applyLaunchDirectoryFallback: false
        ).standardizedFileURL
    }

    private static func workingDirectoryMismatchError(_ sessionID: String) -> ACPError {
        ACPError.invalidParams("params.cwd is not the working directory of session \(sessionID).")
    }

    private static func replayInProgressMessage(_ sessionID: String) -> String {
        "The history of session \(sessionID) is already being replayed. Retry after that request completes."
    }

    // MARK: - Answer

    /// The answer of a request that opened `sessionID`, in the shape of the
    /// connection's version. In v2 it carries the commands of the session too,
    /// so they are not published again until they change.
    func sessionSetupResult(sessionID: String, includeSessionID: Bool) -> JSONValue {
        var result = sessionLifecycleResult(sessionID: sessionID, includeSessionID: includeSessionID)
        guard protocolVersion == .v2 else {
            return JSONValue(jsonObject: result)
        }
        result["modes"] = nil
        if let session = sessions[sessionID] {
            let commands = availableCommandsUpdate(for: session)
            sessions[sessionID]?.presentedCommands = commands
            result["availableCommands"] = commands.objectValue?["availableCommands"]
                .map(ACPV2SessionUpdateEncoder.commands)
            result["configOptions"] = configOptionsV2(of: session.configuration)
        }
        return JSONValue(jsonObject: result)
    }

    /// The `configOptions` of an ACP v2 answer.
    func configOptionsV2(of sessionConfiguration: AgentCoreSessionConfiguration) -> JSONValue {
        ACPV2SessionUpdateEncoder.configOptions(
            JSONValue(jsonObject: sessionConfigOptions(sessionConfiguration))
        )
    }
}
