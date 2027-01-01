//
//  DirectToolDispatchStep.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

/// One step of the dispatch chain of `DirectToolExecutor.executeThrowingResult`.
///
/// The declaration order is the precedence: the chain runs the admissible
/// steps in this order, the first step that handles the call returns its
/// output, a gate step may throw, and a call that no step handles is an
/// unknown tool.
enum DirectToolDispatchStep: CaseIterable, Sendable {
    /// `local.exec`, which keeps its own command-level gate.
    case localExec
    /// `exec.job`, on processes already authorized through `local.exec`.
    case execJob
    /// The `sessions.*` tools of the executor's host, outside the consent gate:
    /// only under a read-only grant does a call that sends to another session
    /// ask the user.
    case sessionTool
    /// The user's consent, when the call needs it, before any step can run it.
    case consentGate
    /// The in-process Files, Search, and Text tools.
    case coreLocalTool
    /// Tools of the session's (or the global) provider registry.
    case providerRegistry
    /// The kernel feature-management commands.
    case featureManagement
    /// Tools of an installed Swift feature.
    case feature
    /// Tools of an installed MCP server.
    case mcp
    /// Rejects a coordination name whose canonical catalog name is not
    /// granted, or that a delegated executor does not offer.
    case coreCoordinationGrant
    /// The parent's agent-runtime surface borrowed by a child executor.
    case borrowedSubAgent
    /// The sub-agent runtime (`agent.*`).
    case subAgent
    /// The todo runtime (`todo.*`).
    case todo
    /// The task adapter (`tasks.*`).
    case task
    /// The memory tools (`memory.*`).
    case memory

    /// The steps whose preconditions over immutable inputs hold, in
    /// precedence order.
    ///
    /// Only the arguments and constant name catalogs filter here. Every part
    /// of a step's condition that awaits, has effects, reads actor state, or
    /// resolves a coordination alias stays in the step and is evaluated only
    /// when the chain reaches it.
    static func admissibleSteps(
        toolName: String,
        directlyAllowed: Bool,
        featureAllowed: Bool,
        canonicalCoreCoordinationToolName: String?
    ) -> [DirectToolDispatchStep] {
        allCases.filter { step in
            switch step {
            case .localExec:
                return directlyAllowed && toolName == "local.exec"
            case .execJob:
                return directlyAllowed && DirectExecJobRuntime.isExecJobToolName(toolName)
            case .sessionTool:
                return directlyAllowed && SessionTool(rawValue: toolName) != nil
            case .consentGate:
                // Whether the call needs consent depends on the feature that
                // serves it, so the step itself decides.
                return directlyAllowed || featureAllowed
            case .coreLocalTool, .providerRegistry, .mcp:
                return directlyAllowed
            case .featureManagement:
                return directlyAllowed && SwiftFeatureRuntime.isFeatureManagementToolName(toolName)
            case .feature:
                return featureAllowed
            case .coreCoordinationGrant, .borrowedSubAgent, .subAgent, .todo, .task:
                return canonicalCoreCoordinationToolName != nil
            case .memory:
                return directlyAllowed && MemoryTool.isMemoryToolName(toolName)
            }
        }
    }
}
