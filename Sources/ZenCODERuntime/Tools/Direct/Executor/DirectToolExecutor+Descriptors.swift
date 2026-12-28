//
//  DirectToolExecutor+Descriptors.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The tool descriptors offered to a session and the static allowlist
//  filtering of tool names, including the core coordination aliases.
//

import Foundation
import ToolCore

extension DirectToolExecutor {
    /// The delegation lifecycle tools: `agent.create`, `agent.wait`, and
    /// `agent.close`. They run in the agent runtime of the session that
    /// delegates, so a delegated coordinator
    /// (``ToolExecutionContext/isDelegatedCoordinator``) runs them only through
    /// the agent-runtime executor it borrows from its parent
    /// (``borrowedSubAgentToolExecutor``).
    static let delegatedSurfaceDelegationToolNames: Set<String> = [
        "agent.create", "agent.wait", "agent.close",
    ]

    /// The coordination tools only a root session owns: the delegation
    /// lifecycle (``delegatedSurfaceDelegationToolNames``) and the task graph
    /// mutations (`tasks.create`, `tasks.retry`, `tasks.cancel`). An ordinary
    /// delegated executor neither offers nor runs them, whatever its grant; the
    /// one of a delegated coordinator does, within its grant, as long as it
    /// borrows its parent's agent-runtime executor for the delegation lifecycle.
    static let delegatedSurfaceOwnerToolNames: Set<String> = delegatedSurfaceDelegationToolNames
        .union(["tasks.create", "tasks.retry", "tasks.cancel"])

    /// Every task graph tool: the mutations a root owns and the reporting
    /// tools. The Assistant's root session (``ToolExecutionContext/isAssistant``)
    /// neither offers nor runs any of them: it hands every request to a
    /// delegated coordinator, which owns the session's task graph.
    static let taskGraphToolNames: Set<String> = Set(["tasks.create", "tasks.retry", "tasks.cancel"])
        .union(SubAgentToolGrant.taskReportingToolNames)

    /// Whether this executor serves a delegated sub-agent: its execution
    /// context is a sub-agent's, or it borrows its parent's agent-runtime
    /// surface. It stays `true` for a delegated coordinator, which is still a
    /// sub-agent; what the coordinator changes is the denied set
    /// (``delegatedSurfaceDeniedToolNames(isTaskBound:)``), not this property.
    var isDelegatedExecutor: Bool {
        toolExecutionContext.isSubAgent || borrowedSubAgentToolExecutor != nil
    }

    /// The canonical names of the tools this executor must neither offer nor
    /// run, whatever its allowlist (which may be `nil`, unrestricted): for a
    /// root executor, empty, or every task graph tool
    /// (``taskGraphToolNames``) when its profile is the Assistant; for
    /// the executor of a delegated coordinator
    /// (``ToolExecutionContext/isDelegatedCoordinator``), which sees and runs
    /// every `agent.*` and `tasks.*` tool its grant names, empty while it
    /// borrows its parent's agent-runtime executor and otherwise the delegation
    /// lifecycle tools (``delegatedSurfaceDelegationToolNames``), which it has
    /// no runtime to run; for any other delegated one (``isDelegatedExecutor``)
    /// the root-only coordination tools (``delegatedSurfaceOwnerToolNames``),
    /// plus the task-reporting tools (`SubAgentToolGrant.taskReportingToolNames`)
    /// unless the session is bound to a task (`isTaskBound`).
    ///
    /// The one place that decides what a delegated executor is denied:
    /// ``descriptors(allowedToolNames:preferredWorkspaceRootURL:sessionID:discoversFeatureTools:)``
    /// filters by it, and ``delegatedSurfaceDenies(_:sessionID:)`` answers from
    /// it at execution time.
    func delegatedSurfaceDeniedToolNames(isTaskBound: Bool) -> Set<String> {
        guard isDelegatedExecutor else {
            return toolExecutionContext.isAssistant
                ? Self.taskGraphToolNames
                : []
        }
        if toolExecutionContext.isDelegatedCoordinator {
            return borrowedSubAgentToolExecutor == nil
                ? Self.delegatedSurfaceDelegationToolNames
                : []
        }
        return isTaskBound
            ? Self.delegatedSurfaceOwnerToolNames
            : Self.delegatedSurfaceOwnerToolNames
                .union(SubAgentToolGrant.taskReportingToolNames)
    }

    /// Whether this executor must neither offer nor run the tool named
    /// `canonicalName` (``delegatedSurfaceDeniedToolNames(isTaskBound:)``):
    /// for a delegated executor, the root-only coordination tools, and the
    /// task-reporting tools unless `sessionID` is bound to a task; for a root
    /// executor, every task graph tool when its profile is the Assistant, and
    /// nothing otherwise. For the executor of a delegated
    /// coordinator only the delegation lifecycle tools can be denied, and only
    /// without a borrowed executor.
    ///
    /// The task binding is looked up only for a task-reporting tool of a
    /// delegated executor: a root executor and the root-only coordination
    /// tools are settled without it.
    func delegatedSurfaceDenies(
        _ canonicalName: String,
        sessionID: String?
    ) async -> Bool {
        // Without a task, the denied set is the widest one: a name outside it
        // is never denied, and an owner name is denied whatever the binding.
        guard delegatedSurfaceDeniedToolNames(isTaskBound: false)
            .contains(canonicalName) else {
            return false
        }
        if !isDelegatedExecutor || Self.delegatedSurfaceOwnerToolNames.contains(canonicalName) {
            return true
        }
        // Only a task-reporting tool is left: denied unless bound to a task.
        let isTaskBound = await taskToolAdapter.isTaskBound(sessionID: sessionID)
        return !isTaskBound
    }

    /// The tool descriptors available to `sessionID`, filtered by
    /// `allowedToolNames`.
    ///
    /// With `discoversFeatureTools` (the default) a relevant feature that
    /// discovers its tools at runtime and has no successful discovery cached
    /// (not discovered yet, last discovery failed, or discovery cleared by a
    /// reload of the feature bundles) is discovered now (`--list-tools`, and
    /// the consent it can ask for).
    /// Without it the descriptors are only the ones already known
    /// (``SwiftFeatureRuntime/knownDescriptors(allowedToolNames:excludingFeatureIDs:sessionID:)``):
    /// nothing is discovered, so such a feature contributes only its declared
    /// tools.
    ///
    /// The features a Builder sub-agent delegated by `sessionID` built and
    /// that are loaded are listed even when `allowedToolNames` does not name
    /// them (``SwiftFeatureRuntime/exposedFeatureIDs(sessionID:)``); a
    /// sub-agent that inherits its delegating session's exposures reads that
    /// session's instead.
    ///
    /// A delegated executor (``isDelegatedExecutor``) never lists the
    /// root-only coordination tools (``delegatedSurfaceOwnerToolNames``), and
    /// lists the task-reporting tools only for a session bound to a task,
    /// whatever `allowedToolNames` is
    /// (``delegatedSurfaceDeniedToolNames(isTaskBound:)``); a root executor
    /// whose profile is the Assistant never lists the task graph tools
    /// (``taskGraphToolNames``). The executor of a
    /// delegated coordinator (``ToolExecutionContext/isDelegatedCoordinator``)
    /// is the exception: it lists every one of them its `allowedToolNames`
    /// names, the delegation lifecycle tools only while it borrows its parent's
    /// agent-runtime executor.
    public func descriptors(
        allowedToolNames: Set<String>? = nil,
        preferredWorkspaceRootURL: URL? = nil,
        sessionID: String? = nil,
        discoversFeatureTools: Bool = true
    ) async -> [DirectToolDescriptor] {
        if MemoryConsolidationContext.isIsolated || allowedToolNames?.isEmpty == true {
            return []
        }
        let preferredWorkspaceRootURL = preferredWorkspaceRootURL
            ?? self.preferredWorkspaceRootURL

        let providerRegistry = toolProviderRegistry(forSessionID: sessionID)
        let providerDescriptors = providerRegistry.descriptors
        #if canImport(Darwin) || canImport(Glibc)
        let processDescriptors = DirectToolCatalog.coreProcessDescriptors
        #else
        let processDescriptors: [DirectToolDescriptor] = []
        #endif
        let protectedCoreDescriptors = Self.filtered(
            Self.canonicalized(
                DirectToolCatalog.coreLocalFileAndTextDescriptors + processDescriptors
            ),
            allowedToolNames: allowedToolNames
        )
        let providerPriorityDescriptors = Self.filtered(
            Self.canonicalized(
                providerDescriptors + DirectToolCatalog.skillToolDescriptors
            ),
            allowedToolNames: allowedToolNames
        )
        let providerToolNames = Set(providerDescriptors.map(\.name))
        let reservedSkillToolNames = PromptSkillToolProvider.toolNames
        // MCP servers installed by an ACP session are owned by that session
        // incarnation; sub-agents delegated from the same root session share
        // them through the root room id.
        let mcpScopeSessionID = sharedChatRootSessionID ?? sessionID
        let mcpDescriptors = await mcpRuntime.descriptors(
            allowedToolNames: allowedToolNames,
            preferredWorkspaceRootURL: preferredWorkspaceRootURL,
            sessionID: mcpScopeSessionID
        )
        .filter { !providerToolNames.contains($0.name) }
        .filter { !reservedSkillToolNames.contains($0.name) }
        let featureExposureSessionID = featureExposureSessionID(for: sessionID)
        let resolvedFeatureDescriptors = if discoversFeatureTools {
            await swiftFeatureRuntime.descriptors(
                allowedToolNames: allowedToolNames,
                sessionID: featureExposureSessionID
            )
        } else {
            await swiftFeatureRuntime.knownDescriptors(
                allowedToolNames: allowedToolNames,
                sessionID: featureExposureSessionID
            )
        }
        let featureDescriptors = resolvedFeatureDescriptors
            .filter { !reservedSkillToolNames.contains($0.name) }

        let featureManagementDescriptors = Self.filtered(
            DirectToolCatalog.featureDescriptors,
            allowedToolNames: allowedToolNames
        )
        let lateCoreDescriptors = Self.filtered(
            DirectToolCatalog.subAgentDescriptors
                + DirectToolCatalog.todoTaskDescriptors
                + DirectToolCatalog.memoryDescriptors,
            allowedToolNames: allowedToolNames
        )
        let isTaskBound = await taskToolAdapter.isTaskBound(sessionID: sessionID)
        let deniedToolNames = delegatedSurfaceDeniedToolNames(isTaskBound: isTaskBound)
        let result = Self.canonicalized(
            protectedCoreDescriptors
                + providerPriorityDescriptors
                + mcpDescriptors
                + featureManagementDescriptors
                + featureDescriptors
                + lateCoreDescriptors
        ).map(Self.clientTextFileDescriptor)
        .map {
            Self.descriptor(
                $0,
                isAssistantRootSession: !isDelegatedExecutor && toolExecutionContext.isAssistant
            )
        }
        .filter { !deniedToolNames.contains($0.name) }

        guard isTaskBound else {
            return result
        }
        return result.map(Self.taskBoundDescriptor)
    }

    private static func taskBoundDescriptor(
        _ descriptor: DirectToolDescriptor
    ) -> DirectToolDescriptor {
        guard descriptor.name == "tasks.update" else { return descriptor }
        return DirectToolDescriptor(
            name: descriptor.name,
            description: "Reports progress for your assigned task attempt. As a task-bound "
                + "sub-agent, call this only with your task id and `output` (or `progress`) "
                + "and/or `percentComplete` (or `percent_complete`), your 0-100 estimate of "
                + "the work done, updated at meaningful milestones; "
                + "you may also include `statusReason` and `expectedRevision`. Do not set "
                + "status, error, evidence, metadata, dependencies, or result fields. Your "
                + "final response is recorded automatically as the attempt result and lifecycle "
                + "completion is owned by the runtime.",
            inputSchema: #"{"type":"object","properties":{"id":{"type":"string"},"taskID":{"type":"string"},"task_id":{"type":"string"},"graphID":{"type":"string"},"graph_id":{"type":"string"},"output":{"type":"string"},"progress":{"type":"string"},"percentComplete":{"type":"integer","minimum":0,"maximum":100},"percent_complete":{"type":"integer","minimum":0,"maximum":100},"statusReason":{"type":"string"},"status_reason":{"type":"string"},"expectedRevision":{"type":"integer"},"expected_revision":{"type":"integer"}},"required":["id"]}"#,
            title: descriptor.title,
            outputSchema: descriptor.outputSchema,
            presentation: descriptor.presentation,
            hostContract: descriptor.hostContract
        )
    }

    public static func filtered(
        _ descriptors: [DirectToolDescriptor],
        allowedToolNames: Set<String>?
    ) -> [DirectToolDescriptor] {
        guard let allowedToolNames else {
            return descriptors
        }

        guard !allowedToolNames.isEmpty else {
            return []
        }

        return descriptors.filter {
            isAllowed($0.name, allowedToolNames: allowedToolNames)
        }
    }

    public static func isAllowed(
        _ toolName: String,
        allowedToolNames: Set<String>?
    ) -> Bool {
        guard let allowedToolNames else {
            return true
        }

        guard !allowedToolNames.isEmpty else {
            return false
        }

        if ToolAllowlist.matches(toolName, in: allowedToolNames) {
            return true
        }

        if let canonicalCoordinationToolName = SubAgentToolRequestCompatibility.canonicalToolName(for: toolName),
           allowedToolNames.contains(canonicalCoordinationToolName) {
            return true
        }

        return false
    }

    /// Returns the catalog-owned coordination tool reached by a compatibility
    /// alias, if any. This intentionally recognizes only names that the direct
    /// executor can dispatch to its Todo, Task, or Sub-Agent runtimes.
    ///
    /// Provider, feature, and MCP dispatch retain precedence over this fallback
    /// path, so an externally registered raw tool name is never reclassified
    /// merely because it resembles a legacy coordination alias.
    static func canonicalCoreCoordinationToolName(
        for rawToolName: String
    ) -> String? {
        guard let canonicalName = SubAgentToolRequestCompatibility.canonicalToolName(
            for: rawToolName
        ), DirectToolCatalog.coreDescriptors.contains(where: { descriptor in
            descriptor.name == canonicalName
        }) else {
            return nil
        }
        return canonicalName
    }
}
