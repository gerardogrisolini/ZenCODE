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

    init(
        output: String,
        attachments: [AgentRuntimeAttachment] = []
    ) {
        self.output = output
        self.attachments = attachments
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

        // A start of the screen share that the host can refuse without the
        // feature (a model that takes no frames, no session, another share) is
        // refused before any step. Only for a session that has the tool: any
        // other gets the ordinary answer of a tool it does not have, and no
        // message about sharing.
        if featureAllowed {
            try refuseScreenShareStartIfNeeded(sessionID: sessionID, toolCall: toolCall)
        }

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
        var hostGatedToolName: String?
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
            case .destructiveGate:
                outcome = try await enforceDestructiveGate(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory
                )
                // Only the unified desktop tool requires a gate-aware host. A denial throws above.
                if toolCall.name == "macos.run" { hostGatedToolName = toolCall.name }
            case .coreLocalTool:
                outcome = try await dispatchCoreLocalTool(
                    toolCall: toolCall,
                    workingDirectory: workingDirectory
                )
            case .providerRegistry:
                outcome = try await dispatchProviderRegistry(
                    sessionID: sessionID,
                    toolCall: toolCall
                )
            case .featureManagement:
                outcome = try await dispatchFeatureManagement(toolCall: toolCall)
            case .feature:
                outcome = try await dispatchFeature(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    hostGatedToolName: hostGatedToolName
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
                outcome = try await dispatchBorrowedSubAgent(
                    sessionID: sessionID,
                    toolCall: toolCall
                )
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
        return .handled(DirectToolExecutionOutput(
            output: try await executeLocalExec(
                sessionID: sessionID,
                toolCall: toolCall,
                workingDirectory: workingDirectory
            )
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

    /// Destructive names are gated independently of the dispatch owner. A
    /// feature manifest may advertise a core-looking name as an alias, and a
    /// programmatic allowlist may enable that feature without making the raw
    /// name `directlyAllowed`; neither route may bypass operator consent.
    private func enforceDestructiveGate(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL
    ) async throws -> DirectToolDispatchOutcome {
        if let deniedOutput = await deniedDestructiveToolOutputIfNeeded(
            sessionID: sessionID,
            toolCall: toolCall,
            workingDirectory: workingDirectory
        ) {
            throw DirectToolExecutorError.authorizationDenied(deniedOutput)
        }
        return .notHandled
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
        toolCall: DirectAgentToolCall
    ) async throws -> DirectToolDispatchOutcome {
        guard let toolExecutor = toolProviderRegistry(
            forSessionID: sessionID
        ).executor(for: toolCall.name) else {
            return .notHandled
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

    private func dispatchFeature(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        hostGatedToolName: String?
    ) async throws -> DirectToolDispatchOutcome {
        // `macos.screen` opens the share of its owner right before the feature
        // is invoked and closes it when the call says it is not running.
        let swiftFeatureRuntime = swiftFeatureRuntime
        guard let result = try await trackingScreenShare(
            sessionID: sessionID,
            toolCall: toolCall,
            invoke: { eventStreamID in
                try await swiftFeatureRuntime.executeResultIfAvailable(
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    hostGatedToolName: hostGatedToolName,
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
            attachments: result.attachments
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
    ///
    /// For the delegated coordinator
    /// (``ToolExecutionContext/isDelegatedCoordinator``), the output is
    /// followed by the announcement of the features newly exposed to the
    /// session whose exposures it reads (``featureExposureSessionID(for:)``),
    /// as ``dispatchSubAgent(sessionID:toolCall:workingDirectory:allowedToolNames:)``
    /// does for a root session: the parent makes that session the delegating
    /// one of the sub-agents it creates for the delegated coordinator, so its
    /// Builders expose their features there.
    private func dispatchBorrowedSubAgent(
        sessionID: String?,
        toolCall: DirectAgentToolCall
    ) async throws -> DirectToolDispatchOutcome {
        guard let borrowedSubAgentToolExecutor,
              DirectSubAgentRuntime.isSubAgentToolName(toolCall.name) else {
            return .notHandled
        }
        var output = try await borrowedSubAgentToolExecutor(
            AgentBorrowedToolCall(
                id: toolCall.id,
                name: toolCall.name,
                argumentsJSON: toolCall.argumentsJSON
            )
        )
        if toolExecutionContext.isDelegatedCoordinator {
            output = await appendingFeatureExposureAnnouncement(
                to: output,
                sessionID: featureExposureSessionID(for: sessionID)
            )
        }
        return .handled(DirectToolExecutionOutput(output: output))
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
                sessionID: sessionID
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
        let output = try await taskToolAdapter.execute(
            sessionID: sessionID,
            toolCall: toolCall
        )
        let request = DirectTodoRuntime.normalizedToolRequest(for: toolCall)
        if request.name == "tasks.cancel",
           let callerSessionID = sessionID?.nilIfBlank,
           let taskID = DirectTodoRuntime.firstString(["id"], in: request.arguments) {
            if toolExecutionContext.isDelegatedCoordinator,
               let borrowedSubAgentToolExecutor {
                // The delegated coordinator's sub-agents live in its parent's
                // runtime, not in this executor's own (empty) one: close the
                // one assigned to the cancelled task there. Errors are
                // ignored, as for the root: the cancellation already succeeded.
                // If the arguments cannot be encoded no `agent.close` is sent:
                // one without the task would not close the agent assigned to it.
                if let argumentsJSON = Self.taskIDOnlyArgumentsJSON(taskID) {
                    _ = try? await borrowedSubAgentToolExecutor(
                        AgentBorrowedToolCall(
                            id: "\(toolCall.id)-agent-close",
                            name: "agent.close",
                            argumentsJSON: argumentsJSON
                        )
                    )
                }
            } else {
                _ = await subAgentRuntime.closeAgentAssigned(
                    to: taskID,
                    rootSessionID: callerSessionID
                )
            }
        }
        return .handled(DirectToolExecutionOutput(output: output))
    }

    /// The JSON object `{"taskID": taskID}`, or `nil` if it cannot be encoded.
    private static func taskIDOnlyArgumentsJSON(_ taskID: String) -> String? {
        guard let data = try? JSONEncoder().encode(["taskID": taskID]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func dispatchMemory(
        toolCall: DirectAgentToolCall,
        workingDirectory: URL
    ) async throws -> DirectToolDispatchOutcome {
        let request = ToolRequest(
            name: toolCall.name,
            arguments: Self.toolArguments(from: toolCall.argumentsJSON)
        )
        // The executing agent's graph: the Assistant's global graph, the
        // workspace graph of the working directory for every other profile.
        // The executing agent's profile name is the author the tools see and
        // write as.
        let output = try await MemoryTool.executeAsync(
            request,
            context: MemoryToolContext(
                graphTarget: .forSession(
                    profileID: toolExecutionContext.profileID,
                    role: toolExecutionContext.profileRole,
                    workingDirectory: workingDirectory
                ),
                author: toolExecutionContext.profileName
            )
        ).text
        return .handled(DirectToolExecutionOutput(output: output))
    }

#if canImport(Darwin) || canImport(Glibc)
    public func executeLocalExec(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL
    ) async throws -> String {
        let arguments = toolCall.argumentsObject
        guard let command = arguments.string("command")?.nilIfBlank else {
            throw DirectToolError.missingArgument("command")
        }
        let cwd = resolvePath(
            arguments.string("workingDirectory") ?? ".",
            cwd: workingDirectory
        )
        if let deniedOutput = await deniedLocalExecOutputIfNeeded(
            sessionID: sessionID,
            toolCall: toolCall,
            command: command,
            cwd: cwd
        ) {
            throw DirectToolExecutorError.authorizationDenied(deniedOutput)
        }
        // Clamp so a mistyped timeout can neither block the session for hours
        // nor drop below one second. Background jobs manage their own lifetime.
        let timeout = min(max(TimeInterval(arguments.int("timeoutSeconds", "timeout") ?? 120), 1), 3_600)
        if arguments.bool("background") == true {
            return try await execJobRuntime.startBackgroundJob(
                command: command,
                shellPath: Self.defaultShellPath(),
                workingDirectory: cwd,
                environment: DeveloperToolEnvironment.processEnvironment(),
                timeout: arguments.int("timeoutSeconds", "timeout").map(TimeInterval.init)
            )
        }
        let result = await runProcess(
            executable: Self.defaultShellPath(),
            arguments: ["-lc", command],
            cwd: cwd,
            environment: DeveloperToolEnvironment.processEnvironment(),
            timeout: timeout
        )
        return renderProcessResult(result)
    }

    private static func defaultShellPath() -> String {
        #if os(Linux)
        return ProcessInfo.processInfo.environment["SHELL"]?.nilIfBlank ?? "/bin/sh"
        #else
        return ProcessInfo.processInfo.environment["SHELL"]?.nilIfBlank ?? "/bin/zsh"
        #endif
    }
#endif
}

/// The result of one step of the dispatch chain: the step handled the call,
/// or the chain continues with the next admissible step.
private enum DirectToolDispatchOutcome {
    case handled(DirectToolExecutionOutput)
    case notHandled
}
