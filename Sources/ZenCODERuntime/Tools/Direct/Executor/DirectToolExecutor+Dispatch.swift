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
        // Learns the secrets in use before the call: it may read one that a
        // renewal replaces before its result is built.
        secretFilter.refreshed()
        let clock = ContinuousClock()
        let started = clock.now
        let recorder = OperationFileChangeRecorder()
        let outcome: Result<DirectToolExecutionOutput, any Error>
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
            outcome = .success(execution)
        } catch {
            outcome = .failure(error)
        }
        let evidencedResult = self.result(of: outcome, toolName: toolCall.name)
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
        // the session that owns its calls (`ToolCallHistory.owner`), even
        // after the agent ended.
        toolCallHistory?.record(
            context: toolExecutionContext,
            sessionID: sessionID,
            rootSessionID: sharedChatRootSessionID,
            toolCall: toolCall,
            workingDirectory: workingDirectory,
            result: result,
            duration: duration,
            error: outcome.failure
        )
        return result
    }

    /// The result of a call, whatever ran it and however it ended.
    ///
    /// Everything a tool says reaches a model, the transcript, and the saved
    /// sessions through here, so this is where the secrets of ZenCODE are taken
    /// out of it: before the texts are cut, or a cut could leave a part of a
    /// secret that nothing recognizes any more.
    private func result(
        of outcome: Result<DirectToolExecutionOutput, any Error>,
        toolName: String
    ) -> DirectAgentToolResult {
        let secrets = secretFilter.refreshed()
        switch outcome {
        case let .success(execution):
            let output = secrets.redact(execution.output)
            return DirectAgentToolResult(
                output: truncated(output, toolName: toolName),
                summary: summary(from: output),
                modelOutput: modelOutput(from: output, toolName: toolName),
                status: .completed,
                attachments: execution.attachments,
                // The memory of the workspace asks a model about it.
                verification: execution.verification.map {
                    FeatureInvocationVerification(
                        invocation: secrets.redact($0.invocation),
                        succeeded: $0.succeeded,
                        summary: secrets.redact($0.summary)
                    )
                },
                execJobRecordID: execution.execJobRecordID
            )
        case let .failure(DirectToolExecutorError.authorizationDenied(denialOutput)):
            let output = secrets.redact(denialOutput)
            return DirectAgentToolResult(
                output: truncated(output, toolName: toolName),
                summary: summary(from: output),
                modelOutput: modelOutput(from: output, toolName: toolName),
                status: .permissionDenied
            )
        case let .failure(error):
            let output = secrets.redact("Tool error: \(error.localizedDescription)")
            return DirectAgentToolResult(
                output: output,
                summary: output,
                status: Self.toolResultStatus(for: error)
            )
        }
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

private extension Result {
    var failure: Failure? {
        guard case let .failure(error) = self else { return nil }
        return error
    }
}
