//
//  DirectToolExecutor+Execution.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import FeatureKit
import Foundation
import LocalToolsSupport
import ToolCore

struct DirectToolExecutionOutput: Sendable {
    let output: String
    let attachments: [AgentRuntimeAttachment]
    let verification: FeatureInvocationVerification?
    /// See ``DirectAgentToolResult/execJobRecordID``.
    let execJobRecordID: String?

    init(
        output: String,
        attachments: [AgentRuntimeAttachment] = [],
        verification: FeatureInvocationVerification? = nil,
        execJobRecordID: String? = nil
    ) {
        self.output = output
        self.attachments = attachments
        self.verification = verification
        self.execJobRecordID = execJobRecordID
    }
}

extension DirectToolExecutor {
    func executeThrowingResult(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        allowedToolNames: Set<String>?
    ) async throws -> DirectToolExecutionOutput {
        let directlyAllowed = Self.isAllowed(
            toolCall.name,
            allowedToolNames: allowedToolNames
        )
        let canonicalCoreCoordinationToolName = Self.canonicalCoreCoordinationToolName(
            for: toolCall.name
        )
        let featureAllowed = await swiftFeatureRuntime.featureToolIsAllowed(
            toolName: toolCall.name,
            allowedToolNames: allowedToolNames,
            sessionID: featureExposureSessionID(for: sessionID)
        )

        // Only predicates over immutable inputs select the admissible steps.
        // Each step evaluates the rest of its original condition, with its
        // effects and awaits, when the chain reaches it, so the steps keep
        // both their precedence and the order of their effects.
        let steps = DirectToolDispatchStep.admissibleSteps(
            toolName: toolCall.name,
            directlyAllowed: directlyAllowed,
            featureAllowed: featureAllowed,
            canonicalCoreCoordinationToolName: canonicalCoreCoordinationToolName
        )
        var gate = DirectToolHostGate()
        for step in steps {
            let outcome: DirectToolDispatchOutcome
            switch step {
            case .localExec:
                outcome = try await dispatchLocalExec(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory
                )
            case .execJob:
                outcome = try await dispatchExecJob(toolCall: toolCall)
            case .sessionTool:
                outcome = try await dispatchSessionTool(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    readOnlyGrant: ReadOnlyToolGrant.isReadOnly(allowedToolNames)
                )
            case .consentGate:
                gate = try await passConsentGate(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    directlyAllowed: directlyAllowed,
                    featureAllowed: featureAllowed,
                    readOnlyGrant: ReadOnlyToolGrant.isReadOnly(allowedToolNames),
                    mayScaffoldFeatures: allowedToolNames != nil
                        && Self.isAllowed("feature.scaffold", allowedToolNames: allowedToolNames)
                )
                outcome = .notHandled
            case .coreLocalTool:
                outcome = try await dispatchCoreLocalTool(
                    toolCall: toolCall,
                    workingDirectory: workingDirectory
                )
            case .providerRegistry:
                outcome = try await dispatchProviderRegistry(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    gate: gate
                )
            case .featureManagement:
                outcome = try await dispatchFeatureManagement(toolCall: toolCall)
            case .feature:
                outcome = try await dispatchFeature(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    gate: gate
                )
            case .mcp:
                outcome = try await dispatchMCP(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    allowedToolNames: allowedToolNames
                )
            case .coreCoordinationGrant:
                outcome = try await enforceCoreCoordinationGrant(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    canonicalName: canonicalCoreCoordinationToolName,
                    allowedToolNames: allowedToolNames
                )
            case .borrowedSubAgent:
                outcome = try await dispatchBorrowedSubAgent(toolCall: toolCall)
            case .subAgent:
                outcome = try await dispatchSubAgent(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    allowedToolNames: allowedToolNames
                )
            case .todo:
                outcome = try await dispatchTodo(sessionID: sessionID, toolCall: toolCall)
            case .task:
                outcome = try await dispatchTask(sessionID: sessionID, toolCall: toolCall)
            case .memory:
                outcome = try await dispatchMemory(
                    toolCall: toolCall,
                    workingDirectory: workingDirectory
                )
            }
            if case let .handled(output) = outcome {
                return output
            }
        }

        throw DirectToolError.unknownTool(toolCall.name)
    }

    private func dispatchLocalExec(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL
    ) async throws -> DirectToolDispatchOutcome {
#if canImport(Darwin) || canImport(Glibc)
        return .handled(try await localExecOutput(
            sessionID: sessionID,
            toolCall: toolCall,
            workingDirectory: workingDirectory
        ))
#else
        throw DirectToolError.unknownTool(toolCall.name)
#endif
    }

    private func dispatchExecJob(
        toolCall: DirectAgentToolCall
    ) async throws -> DirectToolDispatchOutcome {
        // Job management only inspects or stops processes that were already
        // authorized at launch through local.exec, so it is not gated.
        .handled(DirectToolExecutionOutput(
            output: try await execJobRuntime.execute(toolCall: toolCall)
        ))
    }

    /// The host's own tools, outside the consent gate: only under a read-only
    /// grant does a call that sends to another session ask the user. Without an
    /// offered host the call goes on down the chain.
    private func dispatchSessionTool(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        readOnlyGrant: Bool
    ) async throws -> DirectToolDispatchOutcome {
        guard let host = offeredSessionToolHost,
              let tool = SessionTool(rawValue: toolCall.name) else {
            return .notHandled
        }
        let arguments = try SessionToolArguments(argumentsJSON: toolCall.argumentsJSON)
        if readOnlyGrant, tool.sendsToAnotherSession {
            try await requireSessionToolConsent(
                sessionID: sessionID,
                toolCall: toolCall,
                workingDirectory: workingDirectory
            )
        }
        return .handled(DirectToolExecutionOutput(
            output: try await host.run(SessionToolCall(tool: tool, arguments: arguments))
        ))
    }

    private func dispatchCoreLocalTool(
        toolCall: DirectAgentToolCall,
        workingDirectory: URL
    ) async throws -> DirectToolDispatchOutcome {
        guard let output = try await executeCoreLocalFileOrTextTool(
            toolCall: toolCall,
            workingDirectory: workingDirectory
        ) else {
            return .notHandled
        }
        return .handled(DirectToolExecutionOutput(output: output))
    }

    private func dispatchProviderRegistry(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        gate: DirectToolHostGate
    ) async throws -> DirectToolDispatchOutcome {
        guard let toolExecutor = toolProviderRegistry(
            forSessionID: sessionID
        ).executor(for: toolCall.name) else {
            return .notHandled
        }
        // The gate decided on what a feature says about the call: a provider
        // registered since then must not run it on that decision.
        guard gate.declaration == nil else {
            throw DirectToolError.toolFailed(SwiftFeatureRuntime.catalogChangedMessage)
        }
        return .handled(DirectToolExecutionOutput(
            output: try await toolExecutor(
                AgentToolCall(
                    id: toolCall.id,
                    name: toolCall.name,
                    argumentsJSON: toolCall.argumentsJSON
                )
            )
        ))
    }

    /// A Builder sub-agent passes the session that delegated it, so a feature
    /// it builds is exposed to that session; any other caller passes none.
    private func dispatchFeatureManagement(
        toolCall: DirectAgentToolCall
    ) async throws -> DirectToolDispatchOutcome {
        .handled(DirectToolExecutionOutput(
            output: try await swiftFeatureRuntime.executeManagementTool(
                toolCall: toolCall,
                delegatingSessionID: featureExposureDelegatingSessionID
            )
        ))
    }

    /// Runs the call with the feature the consent gate read its decision from
    /// (`gate.declaration`), never with one the gate did not see. What the feature
    /// answered before the call is in `gate.preflight`.
    private func dispatchFeature(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        gate: DirectToolHostGate
    ) async throws -> DirectToolDispatchOutcome {
        guard let declaration = gate.declaration else {
            return .notHandled
        }
        // A source of live frames opens the share of its owner right before the
        // feature is invoked and closes it when the call says it is not running.
        let swiftFeatureRuntime = swiftFeatureRuntime
        guard let result = try await trackingScreenShare(
            sessionID: sessionID,
            toolCall: toolCall,
            gate: gate,
            invoke: { eventStreamID in
                try await swiftFeatureRuntime.executeResultIfAvailable(
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    declaration: declaration,
                    hostGatedToolName: gate.hostGatedToolName,
                    acceptsEvents: gate.involvesLiveFrames,
                    eventStreamID: eventStreamID
                )
            }
        ) else {
            return .notHandled
        }
        for change in result.fileChanges {
            ExternalFileChangeEvidence.record(
                path: URL(fileURLWithPath: change.path),
                oldText: change.oldText,
                newText: change.newText,
                explanation: change.explanation
            )
        }
        return .handled(DirectToolExecutionOutput(
            output: result.output,
            attachments: result.attachments,
            verification: result.verification
        ))
    }

    private func dispatchMCP(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        allowedToolNames: Set<String>?
    ) async throws -> DirectToolDispatchOutcome {
        guard await mcpRuntime.canExecute(
            toolName: toolCall.name,
            allowedToolNames: allowedToolNames,
            preferredWorkspaceRootURL: workingDirectory,
            sessionID: sharedChatRootSessionID ?? sessionID
        ) else {
            return .notHandled
        }
        return .handled(DirectToolExecutionOutput(
            output: try await mcpRuntime.execute(
                toolCall: toolCall,
                sessionID: sharedChatRootSessionID ?? sessionID
            )
        ))
    }

    /// Provider, feature, and MCP dispatch have already declined the raw
    /// name, so it reaches a core coordination runtime only through its
    /// canonical catalog grant, evaluated against `canonicalName` and not the
    /// raw alias: a read-only profile may retain an external grant named like
    /// an alias, but that grant cannot unlock the core action reached by
    /// fallback dispatch. A delegated executor is refused the tools it does not
    /// offer (``delegatedSurfaceDenies(_:sessionID:)``) even under an
    /// unrestricted grant, and before the borrowed dispatch can answer.
    ///
    /// `canonicalName` is the one ``DirectToolDispatchStep`` already admitted
    /// this step for (`admissibleSteps` requires it non-`nil`); if it were
    /// `nil` the call fails closed.
    private func enforceCoreCoordinationGrant(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        canonicalName: String?,
        allowedToolNames: Set<String>?
    ) async throws -> DirectToolDispatchOutcome {
        guard let canonicalName,
              Self.isAllowed(canonicalName, allowedToolNames: allowedToolNames) else {
            throw DirectToolExecutorError.toolNotAllowed(toolCall.name)
        }
        if await delegatedSurfaceDenies(canonicalName, sessionID: sessionID) {
            throw DirectToolExecutorError.toolNotAllowed(toolCall.name)
        }
        return .notHandled
    }

    /// A child executor borrows only its parent's agent-runtime surface. Todo
    /// storage and task orchestration stay local to the child executor, which
    /// has the shared `SessionTaskOrchestrator` installed separately.
    private func dispatchBorrowedSubAgent(
        toolCall: DirectAgentToolCall
    ) async throws -> DirectToolDispatchOutcome {
        guard let borrowedSubAgentToolExecutor,
              DirectSubAgentRuntime.isSubAgentToolName(toolCall.name) else {
            return .notHandled
        }
        return .handled(DirectToolExecutionOutput(
            output: try await borrowedSubAgentToolExecutor(
                AgentBorrowedToolCall(
                    id: toolCall.id,
                    name: toolCall.name,
                    argumentsJSON: toolCall.argumentsJSON
                )
            )
        ))
    }

    /// The output is followed by the announcement of the features newly
    /// exposed to `sessionID`, the session that delegates.
    private func dispatchSubAgent(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        allowedToolNames: Set<String>?
    ) async throws -> DirectToolDispatchOutcome {
        guard DirectSubAgentRuntime.isSubAgentToolName(toolCall.name) else {
            return .notHandled
        }
        let output = try await subAgentRuntime.execute(
            rootSessionID: sessionID,
            toolCall: toolCall,
            workingDirectory: workingDirectory,
            allowedToolNames: allowedToolNames
        )
        return .handled(DirectToolExecutionOutput(
            output: await appendingFeatureExposureAnnouncement(
                to: output,
                sessionID: sessionID,
                allowedToolNames: allowedToolNames
            )
        ))
    }

    private func dispatchTodo(
        sessionID: String?,
        toolCall: DirectAgentToolCall
    ) async throws -> DirectToolDispatchOutcome {
        guard DirectTodoRuntime.isTodoToolName(toolCall.name) else {
            return .notHandled
        }
        return .handled(DirectToolExecutionOutput(
            output: try await todoRuntime.execute(
                sessionID: sessionID,
                toolCall: toolCall
            )
        ))
    }

    private func dispatchTask(
        sessionID: String?,
        toolCall: DirectAgentToolCall
    ) async throws -> DirectToolDispatchOutcome {
        guard DirectTaskToolAdapter.isTaskToolName(toolCall.name) else {
            return .notHandled
        }
        guard DirectTodoRuntime.normalizedToolRequest(for: toolCall).name == "tasks.cancel" else {
            let output = try await taskToolAdapter.execute(
                sessionID: sessionID,
                toolCall: toolCall
            )
            return .handled(DirectToolExecutionOutput(output: output))
        }
        let result = try await taskToolAdapter.cancelTask(
            sessionID: sessionID,
            toolCall: toolCall
        )
        if let callerSessionID = sessionID?.nilIfBlank {
            _ = await subAgentRuntime.closeAgentAssigned(
                to: result.cancellation.taskID,
                graphID: result.cancellation.graphID,
                rootSessionID: callerSessionID
            )
        }
        return .handled(DirectToolExecutionOutput(output: result.output))
    }

    private func dispatchMemory(
        toolCall: DirectAgentToolCall,
        workingDirectory: URL
    ) async throws -> DirectToolDispatchOutcome {
        let request = ToolRequest(
            name: toolCall.name,
            arguments: Self.toolArguments(from: toolCall.argumentsJSON)
        )
        // The graph of the working directory. The executing agent's profile
        // name is the author the tools see and write as.
        let output = try await MemoryTool.executeAsync(
            request,
            context: MemoryToolContext(
                workspaceRootURL: workingDirectory.standardizedFileURL,
                author: toolExecutionContext.profileName
            )
        ).text
        return .handled(DirectToolExecutionOutput(output: output))
    }
}

/// The result of one step of the dispatch chain: the step handled the call,
/// or the chain continues with the next admissible step.
private enum DirectToolDispatchOutcome {
    case handled(DirectToolExecutionOutput)
    case notHandled
}
