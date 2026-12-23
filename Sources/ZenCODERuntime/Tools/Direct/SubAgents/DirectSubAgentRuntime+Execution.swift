//
//  DirectSubAgentRuntime+Execution.swift
//  ZenCODE
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    public func shutdown() async {
        standbyReaperTask?.cancel()
        standbyReaperTask = nil
        for (_, observer) in graphObserverTasks {
            observer.cancel()
        }
        graphObserverTasks.removeAll()

        let records = Array(agents.values)
        // Every agent stops here, in the same actor turn as the registry
        // empties, so no other exit can take over the end of a delegated
        // coordinator afterwards. An end that another exit already took over
        // stays with that exit, and is awaited below.
        var endedCoordinatorIDs: Set<String> = []
        for var record in records {
            if takeOverCoordinationEnd(of: &record) {
                endedCoordinatorIDs.insert(record.id)
            }
        }
        mutateAgents { $0.removeAll() }

        if let taskOrchestrator {
            for record in records {
                if let taskID = record.taskID,
                   let attemptID = record.taskAttemptID {
                    do {
                        _ = try await taskOrchestrator.interruptAttempt(
                            sessionID: record.rootSessionID,
                            taskID: taskID,
                            attemptID: attemptID,
                            reason: "delegated backend shutdown interrupted execution"
                        )
                    } catch {
                        lastLifecycleErrors.append(
                            "Unable to interrupt task \(taskID) during shutdown: \(error.localizedDescription)"
                        )
                    }
                }
                await taskOrchestrator.unregisterExecutionScope(executionSessionID: record.sessionID)
            }
        }
        for record in records {
            record.runTask?.cancel()
        }
        // The sub-agents end first and the delegated coordinators last, as on
        // every other exit: a coordinator's backend shuts down after those of
        // its sub-agents, and its session is unregistered only after its own
        // backend. The registry is already empty, so the end of a coordinator
        // finds no sub-agent left to close.
        for record in records where !record.isDelegatedCoordinator {
            await endBackendAndSession(of: record, endsCoordination: false)
        }
        for record in records where record.isDelegatedCoordinator {
            await endBackendAndSession(
                of: record,
                endsCoordination: endedCoordinatorIDs.contains(record.id)
            )
        }
        for record in records {
            await releaseTasklessDelegationReservation(
                record.tasklessDelegationReservationID.map {
                    (rootSessionID: record.rootSessionID, reservationID: $0)
                }
            )
        }
        for record in records
        where record.isDelegatedCoordinator && !endedCoordinatorIDs.contains(record.id) {
            _ = await awaitDelegatedCoordinationEnd(of: record.id)
        }
    }

    public static func isSubAgentToolName(_ rawName: String) -> Bool {
        guard let canonicalName = canonicalSubAgentToolName(for: rawName) else {
            return false
        }
        return canonicalName.hasPrefix("agent.")
    }

    public static func canonicalSubAgentToolName(for rawName: String) -> String? {
        guard let canonicalName = SubAgentToolRequestCompatibility.canonicalToolName(for: rawName),
              canonicalName.hasPrefix("agent.") else {
            return nil
        }
        return canonicalName
    }

    public func execute(
        rootSessionID: String? = nil,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        allowedToolNames: Set<String>?
    ) async throws -> String {
        let request = Self.normalizedToolRequest(for: toolCall)

        let resolvedRootSessionID = AgentSharedChat.resolvedRoomID(
            sharedChatRootSessionID: sharedChatRootSessionID,
            sessionID: rootSessionID
        )
        switch request.name {
        case "agent.create":
            // The delegating session is the session executing this
            // `agent.create`. A child's `agent.*` calls go to the borrowed
            // executor instead, which forwards `agent.create` only for the
            // active delegated coordinator, with that coordinator's session
            // as the delegating one.
            return try await createAgents(
                arguments: request.arguments,
                workingDirectory: workingDirectory,
                parentAllowedToolNames: allowedToolNames,
                rootSessionID: resolvedRootSessionID,
                delegatingSessionID: rootSessionID?.nilIfBlank
            )
        case "agent.list":
            return listAgents(arguments: request.arguments)
        case "agent.get":
            return getAgents(arguments: request.arguments)
        case "agent.message":
            return try await messageSharedChat(
                arguments: request.arguments,
                rootSessionID: resolvedRootSessionID,
                parentAllowedToolNames: allowedToolNames
            )
        case "agent.wait":
            return await waitForAgents(
                arguments: request.arguments,
                roomID: resolvedRootSessionID
            )
        case "agent.close":
            return try await closeAgent(arguments: request.arguments)
        default:
            throw DirectSubAgentRuntimeError.unknownTool(toolCall.name)
        }
    }
}
