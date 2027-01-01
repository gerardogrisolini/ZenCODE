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
        mutateAgents { $0.removeAll() }

        if let taskOrchestrator {
            for record in records {
                if let taskID = record.taskID,
                   let attemptID = record.taskAttemptID {
                    do {
                        _ = try await taskOrchestrator.interruptAttempt(
                            sessionID: record.rootSessionID,
                            graphID: record.taskGraphID,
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
        for record in records {
            await endBackendAndSession(of: record)
        }
        for record in records {
            await releaseTasklessDelegationReservation(
                record.tasklessDelegationReservationID.map {
                    (rootSessionID: record.rootSessionID, reservationID: $0)
                }
            )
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
            // `agent.create`.
            return try await createAgents(
                arguments: request.arguments,
                workingDirectory: workingDirectory,
                parentAllowedToolNames: allowedToolNames,
                rootSessionID: resolvedRootSessionID,
                delegatingSessionID: rootSessionID?.nilIfBlank
            )
        case "agent.list":
            return listAgents(arguments: request.arguments, rootSessionID: resolvedRootSessionID)
        case "agent.get":
            return getAgents(arguments: request.arguments, rootSessionID: resolvedRootSessionID)
        case "agent.message":
            return try await messageSharedChat(
                arguments: request.arguments,
                rootSessionID: resolvedRootSessionID,
                parentAllowedToolNames: allowedToolNames
            )
        case "agent.wait":
            return await waitForAgents(
                arguments: request.arguments,
                rootSessionID: resolvedRootSessionID,
                roomID: resolvedRootSessionID
            )
        case "agent.close":
            return try await closeAgent(
                arguments: request.arguments,
                rootSessionID: resolvedRootSessionID
            )
        default:
            throw DirectSubAgentRuntimeError.unknownTool(toolCall.name)
        }
    }
}
