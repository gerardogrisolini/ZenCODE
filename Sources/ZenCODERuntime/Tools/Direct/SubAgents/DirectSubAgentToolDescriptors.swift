//
//  DirectSubAgentToolDescriptors.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension DirectSubAgentRuntime {
    private static let agentIdentifier = ToolPresentationValueDefinition.collected([
        .argument(["id", "agentID", "agent_id", "taskID", "task_id", "name", "agent"]),
        .collectedArguments(["ids", "agentIDs", "agent_ids", "names"])
    ],
        separator: ", "
    )

    private static let agentMessage = ToolPresentationValueDefinition.firstAvailable([
        .argument(["message", "prompt", "input"])
    ])

    private static let agentCreateBatch = ToolPresentationValueDefinition.firstAvailable([
        .itemArguments(
            ["agents", "items"],
            itemKeyPaths: ["name", "title", "agent", "agentName", "agent_name", "agentID", "agent_id", "profile", "profileName", "profile_name"],
            separator: ", "
        ),
        ToolPresentationValueDefinition(
            source: .arguments,
            keyPaths: ["agents", "items"],
            format: .itemCount,
            suffix: " agents"
        )
    ])

    private static let agentCreateSingle = ToolPresentationValueDefinition.joined([
        .argument(["name", "title", "agent", "agentName", "agent_name", "agentID", "agent_id", "profile", "profileName", "profile_name"]),
        .argument(["prompt", "message", "initialPrompt", "initial_prompt"])
    ], separator: " ")

    /// Quoted, comma-separated `AgentProfileRole` raw values for the `profileRole`
    /// enum, so the schema cannot drift from the role list.
    private static let agentCreateProfileRoleEnum = AgentProfileRole.allCases
        .map { "\"\($0.rawValue)\"" }
        .joined(separator: ",")

    /// Description of the `workingDirectory` property: a folder inside the
    /// coordinator's own working directory. The delegated coordinator, which
    /// always delegates by role, reads it as it is (see
    /// `DirectToolExecutor+RoleDescriptors.swift`).
    static let agentCreateWorkingDirectoryBaseDescription = "Optional. Directory the sub-agent works in: absolute or relative to the coordinator's working directory; must be an existing directory inside it. Omit to inherit the coordinator's working directory. Files, shell, git, project memory, and project-agent association follow this directory."

    /// The `workingDirectory` description every other coordinator reads: the
    /// base description followed by the directory rule of the selector.
    private static let agentCreateWorkingDirectoryDescription = agentCreateWorkingDirectoryBaseDescription
        + " It always decides the selector: no workingDirectory, or one that resolves to your working directory, requires profile; a different directory requires profileRole, complexity, and coordinator true, without taskID."

    /// The rule that ties the selector of every `agents` item to its
    /// directory: by name in the coordinator's working directory; in a
    /// different directory, which is a project with its own associated
    /// profiles, always by role to a delegated coordinator of that folder,
    /// with no task of the caller's graph. The delegated coordinator, which
    /// always delegates by role, reads another sentence in its place (see
    /// `DirectToolExecutor+RoleDescriptors.swift`). The runtime accepts both
    /// selectors in every directory: the rule is addressed to the model.
    static let agentCreateSelectorRule = "Each agents item uses exactly one of profile or profileRole, and the item's directory always decides which, with no exception. Same directory (no workingDirectory, or one that resolves to your working directory): delegate by name; send profile with the exact roster name, plus model only when that profile lists bindings (otherwise omit it to inherit the session model and provider), and never profileRole or complexity. Different directory (workingDirectory names a folder inside your working directory): always delegate by role to a delegated coordinator of that folder, even when a roster profile fits the work, because that folder is a project with its own associated profiles; send profileRole with a role whose profile can create sub-agents (such as developer), complexity, and coordinator true, as the only agents item and without taskID, and never profile or model: the work of that folder never goes through a task of your graph, because that coordinator plans and delegates it."

    /// Description of the `coordinator` property. It is embedded in the JSON
    /// schema as it is, so it holds no quote or backslash.
    private static let agentCreateCoordinatorDescription = "Root coordinator only. true makes this sub-agent the delegated coordinator of the session: it owns the task graph, including one the session already has, and creates, waits for, and closes sub-agents by role while the caller supervises. It must be the only agents item and carry no taskID, and no task attempt may be in progress. Always true for an item whose workingDirectory is a different directory; in your working directory send it only to hand the coordination over, otherwise omit."

    /// Provider-neutral model-visible contract. A single batch shape avoids
    /// `oneOf`/`not`, which different remote APIs normalize inconsistently.
    /// Root calls and aliases remain accepted only by the compatibility parser.
    /// Neither `profile` nor `profileRole` is schema-required: the runtime
    /// enforces that exactly one of them is present.
    private static func agentCreateItemSchema(workingDirectoryDescription: String) -> String {
        #"{"type":"object","properties":{"profile":{"type":"string","description":"Required for an item in your working directory (no workingDirectory, or one that resolves to it): copy the exact profile name from the roster. Never send it for an item whose workingDirectory is a different directory: that item always uses profileRole and coordinator true."},"model":{"type":"string","description":"Only with profile: copy its exact binding:... reference if it has bindings; otherwise omit model to inherit the session model. Never send model with profileRole."},"taskID":{"type":"string","description":"Task ID returned by tasks.create/tasks.list. Put it in this agents item, never at the agent.create root."},"prompt":{"type":"string"},"name":{"type":"string"},"profileRole":{"type":"string","enum":[\#(agentCreateProfileRoleEnum)],"description":"Required for an item whose workingDirectory is a different directory (a folder inside your working directory), together with complexity and coordinator true, even when a roster profile fits the work: pick a role whose profile can create sub-agents (such as developer); the runtime selects a profile associated with that folder and its binding. Never send it for an item in your working directory: that item always names a profile. With profileRole, omit profile and model."},"complexity":{"type":"integer","minimum":1,"maximum":10,"description":"Difficulty 1-10. \#(TaskRecord.complexityRubric). Send only with profileRole and no taskID; otherwise omit. A task supplies its own complexity."},"workingDirectory":{"type":"string","description":"\#(workingDirectoryDescription)"},"coordinator":{"type":"boolean","description":"\#(agentCreateCoordinatorDescription)"}},"additionalProperties":false}"#
    }

    private static func agentCreateSchema(workingDirectoryDescription: String) -> String {
        #"{"type":"object","properties":{"agents":{"type":"array","minItems":1,"items":\#(agentCreateItemSchema(workingDirectoryDescription: workingDirectoryDescription))}},"required":["agents"],"additionalProperties":false}"#
    }

    private static let createDescriptor = DirectToolDescriptor(
            name: "agent.create",
            description: "Creates one or more delegated sub-agents. \(agentCreateSelectorRule) Independent items run in parallel. A task-bound item (taskID) claims its task atomically, and the child receives tasks.list, tasks.get, and tasks.update for attempt reporting. Different profiles retain their own tool grant; a child resolved to the coordinator's same profile inherits the coordinator's effective session allowlist, including session-local additions and removals. Child-intrinsic skills, collaboration, and applicable task-reporting tools are added automatically. Only the root coordinator may send coordinator true, as the only agents item and without taskID: it makes that sub-agent the delegated coordinator of the session, which owns the task graph, including one the session already has, and creates, waits for, and closes sub-agents by role while the caller supervises; otherwise omit coordinator.",
            inputSchema: agentCreateSchema(
                workingDirectoryDescription: agentCreateWorkingDirectoryDescription
            ),
            presentation: ToolPresentationDefinition(
                title: "Agent",
                action: "Create",
                kind: .create,
                target: .firstAvailable([agentCreateBatch, agentCreateSingle]),
                sections: [.parameters()],
                summary: ToolPresentationSummaryDefinition(value: .resultSummary(), strategy: .firstLine, label: "summary")
            )
        )

    private static let listDescriptor = DirectToolDescriptor(
            name: "agent.list",
            description: "Lists delegated sub-agents, optionally filtered by status.",
            inputSchema: #"{"type":"object","properties":{"status":{"type":"string"}}}"#,
            presentation: .standard(title: "Agents", action: "List", kind: .read, targetKeyPaths: ["status"])
        )

    private static let getDescriptor = DirectToolDescriptor(
            name: "agent.get",
            description: "Returns status and latest output for delegated sub-agents. Reference an agent by id, name, task_id, or ids.",
            inputSchema: #"{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"},"task_id":{"type":"string"},"ids":{"type":"array","items":{"type":"string"}}}}"#,
            presentation: ToolPresentationDefinition(
                title: "Agent",
                action: "Get",
                kind: .read,
                target: agentIdentifier,
                sections: [.parameters()],
                summary: ToolPresentationSummaryDefinition(value: .resultSummary(), strategy: .firstLine, label: "summary")
            )
        )

    private static let messageDescriptor = DirectToolDescriptor(
            name: "agent.message",
            description: "Sends a live shared-chat message: the standard channel to coordinate with the operator, the coordinator, and delegated agents. Use id/name/ids for direct delivery, or set `to` to operator, coordinator, peers, or all. `operator` replies directly to the human terminal operator; `all` broadcasts to the operator, coordinator, and every active agent. Direct messages wake idle or standby recipients immediately. Use the chat to clarify, steer, and query agents, including standby ones; a standby agent can still answer, but a closed attempt cannot resume implementation. Sub-agents with an ambiguity or a decision outside their brief should message `coordinator` with `awaitReply` true (optional `replyTimeoutSeconds`) to keep the call open until the reply arrives, instead of proceeding on assumptions.",
            inputSchema: #"{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"},"task_id":{"type":"string"},"ids":{"type":"array","items":{"type":"string"}},"to":{"type":"string","enum":["direct","operator","coordinator","peers","all"]},"message":{"type":"string"},"awaitReply":{"type":"boolean","description":"Sub-agents only. Blocks until a live reply arrives, then returns it."},"replyTimeoutSeconds":{"type":"number","description":"Maximum seconds to wait with awaitReply (default 600, range 1-900)."}},"required":["message"]}"#,
            presentation: ToolPresentationDefinition(
                title: "Agent",
                action: "Message",
                kind: .communicate,
                target: .joined([agentIdentifier, agentMessage], separator: ": "),
                sections: [.parameters()],
                summary: ToolPresentationSummaryDefinition(value: .resultSummary(), strategy: .firstLine, label: "summary")
            )
        )

    private static let waitDescriptor = DirectToolDescriptor(
            name: "agent.wait",
            description: "Waits until delegated sub-agents finish their pending work or a timeout elapses; returns early when live chat messages are waiting for you; reply with agent.message, then call agent.wait again.",
            inputSchema: #"{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"},"task_id":{"type":"string"},"ids":{"type":"array","items":{"type":"string"}},"timeoutSeconds":{"type":"number"},"pollIntervalSeconds":{"type":"number"}}}"#,
            presentation: ToolPresentationDefinition(
                title: "Agent",
                action: "Wait",
                kind: .read,
                target: agentIdentifier,
                sections: [.parameters()],
                summary: ToolPresentationSummaryDefinition(value: .resultSummary(), strategy: .firstLine, label: "summary")
            )
        )

    private static let closeDescriptor = DirectToolDescriptor(
            name: "agent.close",
            description: "Closes a delegated sub-agent and cancels pending work.",
            inputSchema: #"{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"},"task_id":{"type":"string"}}}"#,
            presentation: ToolPresentationDefinition(
                title: "Agent",
                action: "Close",
                kind: .delete,
                target: agentIdentifier,
                sections: [.parameters()],
                summary: ToolPresentationSummaryDefinition(value: .resultSummary(), strategy: .firstLine, label: "summary")
            )
        )

    static let readOnlyToolDescriptors: [DirectToolDescriptor] = [
        listDescriptor,
        getDescriptor,
        waitDescriptor
    ]

    static let toolDescriptors: [DirectToolDescriptor] = [
        createDescriptor,
        listDescriptor,
        getDescriptor,
        messageDescriptor,
        waitDescriptor,
        closeDescriptor
    ]
}
