//
//  DirectToolExecutor+Dispatch.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import FeatureKit
import FeatureMCPBridgeKit
import Foundation
import LocalToolsSupport
import ToolCore

extension DirectToolExecutor {
    public func execute(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        allowedToolNames: Set<String>? = nil
    ) async -> DirectAgentToolResult {
        // Fail closed before feature discovery, execution, shared-chat delivery
        // or recording in the history, including a hallucinated tool call in an
        // isolated request.
        if MemoryConsolidationContext.isIsolated {
            return DirectAgentToolResult(output: "Tools unavailable.", summary: "Tools unavailable.", status: .permissionDenied)
        }
        let opaqueMutation = !Self.isCoreLocalFileOrTextToolName(toolCall.name)
            && !toolCall.name.hasPrefix("agent.")
            && !toolCall.name.hasPrefix("tasks.")
            && !toolCall.name.hasPrefix("todo.")
        if opaqueMutation { OperationMutationUncertainty.begin() }
        // Background commands can continue writing after their tool result. Keep
        // evidence conservatively unavailable for this process once launched.
        let requestsBackground = toolCall.name == "local.exec"
            && toolCall.argumentsObject.bool("background") == true
        var mayOutliveCall = false
        defer {
            if opaqueMutation && !mayOutliveCall { OperationMutationUncertainty.end() }
        }
        let clock = ContinuousClock()
        let started = clock.now
        let recorder = OperationFileChangeRecorder()
        let baseResult: DirectAgentToolResult
        var executionError: Error?
        do {
            let isAllowed = Self.isAllowed(
                toolCall.name,
                allowedToolNames: allowedToolNames
            )
            let featureToolIsAllowed = await swiftFeatureRuntime.featureToolIsAllowed(
                toolName: toolCall.name,
                allowedToolNames: allowedToolNames,
                sessionID: featureExposureSessionID(for: sessionID)
            )
            guard isAllowed || featureToolIsAllowed else {
                throw DirectToolExecutorError.toolNotAllowed(toolCall.name)
            }
            let execution = try await OperationFileChangeRecorder.$current.withValue(recorder) {
                try await executeThrowingResult(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    allowedToolNames: allowedToolNames
                )
            }
            mayOutliveCall = requestsBackground
            baseResult = self.result(
                output: execution.output,
                toolName: toolCall.name,
                status: .completed,
                attachments: execution.attachments,
                verification: execution.verification,
                execJobRecordID: execution.execJobRecordID
            )
        } catch {
            executionError = error
            if let executorError = error as? DirectToolExecutorError,
               case let .authorizationDenied(denialOutput) = executorError {
                baseResult = self.result(
                    output: denialOutput,
                    toolName: toolCall.name,
                    status: .permissionDenied,
                    attachments: []
                )
            } else {
                let output = "Tool error: \(error.localizedDescription)"
                baseResult = DirectAgentToolResult(
                    output: output,
                    summary: output,
                    status: Self.toolResultStatus(for: error)
                )
            }
        }
        let evidencedResult = baseResult
            .replacing(fileChanges: recorder.changes)
            .ended(afterCancellation: Task.isCancelled)
        let deliveredResult = await deliveringInlineSharedChatMessages(
            evidencedResult,
            sessionID: sessionID
        )
        // The one measurement of the call: the history records it, and the
        // result carries it to every surface that shows a call's time.
        let duration = started.duration(to: clock.now)
        let result = deliveredResult.withElapsed(duration)
        // A delegated agent runs in its own private session; the root room is
        // the session that owns its calls (`ToolCallHistory.owner`), however
        // deeply the agent is nested and even after it ended.
        toolCallHistory?.record(
            context: toolExecutionContext,
            sessionID: sessionID,
            rootSessionID: sharedChatRootSessionID,
            toolCall: toolCall,
            workingDirectory: workingDirectory,
            result: result,
            duration: duration,
            error: executionError
        )
        return result
    }

    /// Hands live messages to the recipient's next model round while its
    /// current turn is still running. They travel beside the tool's output, in
    /// ``DirectAgentToolResult/liveChatPrompt``, and reach the model as a user
    /// message after the results of the round; the output, model-facing or
    /// visible, stays the tool's own, and the terminal `Chat` reader and other
    /// observers render the same message from the transient room.
    /// `sharedChatSenderID` identifies a delegated agent;
    /// absence of that identity means the coordinator owns the tool execution.
    private func deliveringInlineSharedChatMessages(
        _ result: DirectAgentToolResult,
        sessionID: String?
    ) async -> DirectAgentToolResult {
        let roomID = AgentSharedChat.resolvedRoomID(
            sharedChatRootSessionID: sharedChatRootSessionID,
            sessionID: sessionID
        )
        let participantID = AgentSharedChat.mailboxParticipantID(
            senderID: sharedChatSenderID,
            roomID: roomID
        )
        let messages = await sharedChat.drain(
            roomID: roomID,
            participantID: participantID,
            limit: AgentSharedChat.maximumMessagesPerInjectedPrompt
        )
        let deliverable = messages.filter { $0.sender.id != participantID }
        guard !deliverable.isEmpty else { return result }
        return result.delivering(
            liveChatPrompt: DirectSubAgentRuntime.inlineSharedChatDeliveryBlock(deliverable)
        )
    }

    private func result(
        output: String,
        toolName: String,
        status: DirectAgentToolResult.Status,
        attachments: [AgentRuntimeAttachment],
        verification: FeatureInvocationVerification? = nil,
        execJobRecordID: String? = nil
    ) -> DirectAgentToolResult {
        DirectAgentToolResult(
            output: truncated(output, toolName: toolName),
            summary: summary(from: output),
            modelOutput: modelOutput(from: output, toolName: toolName),
            status: status,
            attachments: attachments,
            verification: verification,
            execJobRecordID: execJobRecordID
        )
    }

    static func toolResultStatus(for error: Error) -> DirectAgentToolResult.Status {
        isPermissionDenied(error) ? .permissionDenied : .failed
    }

    private static func isPermissionDenied(_ error: Error) -> Bool {
        if error is LocalProtectedFileError {
            return true
        }
        if let directToolError = error as? DirectToolError,
           case .permissionDenied = directToolError {
            return true
        }
        if let executorError = error as? DirectToolExecutorError,
           case .toolNotAllowed = executorError {
            return true
        }
        if let executorError = error as? DirectToolExecutorError,
           case .authorizationDenied = executorError {
            return true
        }
        if let mcpError = error as? MCPClientError,
           mcpError.indicatesPermissionDenied {
            return true
        }
        return false
    }
}
