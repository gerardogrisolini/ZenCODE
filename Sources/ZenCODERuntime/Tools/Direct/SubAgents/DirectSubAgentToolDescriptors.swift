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

    /// Provider-neutral model-visible contract. A single batch shape avoids
    /// `oneOf`/`not`, which different remote APIs normalize inconsistently.
    /// Root calls and aliases remain accepted only by the compatibility parser.
    private static let agentCreateSchema = #"{"type":"object","properties":{"agents":{"type":"array","minItems":1,"items":{"type":"object","properties":{"profile":{"type":"string","description":"Exact profile name from the roster."},"model":{"type":"string","description":"The exact binding:... reference of that profile when it lists bindings; otherwise omit model to inherit the session model."},"taskID":{"type":"string","description":"Task ID returned by tasks.create/tasks.list. Put it in this agents item, never at the agent.create root."},"prompt":{"type":"string"},"name":{"type":"string"},"workingDirectory":{"type":"string","description":"Optional. Directory the sub-agent works in: absolute or relative to the coordinator's working directory; must be an existing directory inside it. Omit to inherit the coordinator's working directory. Files, shell, git, project memory, and project-agent association follow this directory."}},"required":["profile"],"additionalProperties":false}}},"required":["agents"],"additionalProperties":false}"#

    private static let createDescriptor = DirectToolDescriptor(
            name: "agent.create",
            description: "Creates one or more delegated sub-agents by name. Each agents item names a roster profile as profile; model is required only if that profile lists bindings, otherwise omit it to inherit the session model and provider. Independent items run in parallel. A task-bound item (taskID) claims its task atomically, and the child receives tasks.list, tasks.get, and tasks.update for attempt reporting. Different profiles retain their own tool grant; a child resolved to the coordinator's same profile inherits the coordinator's effective session allowlist, including session-local additions and removals. Child-intrinsic skills, collaboration, and applicable task-reporting tools are added automatically. Each child runs with the prompt skills its own profile declares, never with this session's selection.",
            inputSchema: agentCreateSchema,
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

    /// The judgment arguments are offered only while usage statistics are collected.
    private static var closeDescriptor: DirectToolDescriptor {
        let judges = UsageStatisticsRecorder.current.isEnabled
        let sentence = " Pass accepted, plus complexity for an agent without a task, to judge its result too; an already closed agent can be judged."
        let properties = #","accepted":{"type":"boolean","description":"True if the result was used as it was; false if it was wrong, incomplete, or needed corrections by the sub-agent, you, or another agent."},"complexity":{"type":"integer","minimum":1,"maximum":10,"description":"With accepted, only for an agent without a task: the complexity you chose the binding by, not a later estimate."}"#
        return DirectToolDescriptor(
            name: "agent.close",
            description: "Closes a delegated sub-agent and cancels pending work." + (judges ? sentence : ""),
            inputSchema: #"{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"},"task_id":{"type":"string"}"#
                + (judges ? properties : "") + "}}",
            presentation: ToolPresentationDefinition(
                title: "Agent",
                action: "Close",
                kind: .delete,
                target: agentIdentifier,
                sections: [.parameters()],
                summary: ToolPresentationSummaryDefinition(value: .resultSummary(), strategy: .firstLine, label: "summary")
            )
        )
    }

    static let readOnlyToolDescriptors: [DirectToolDescriptor] = [
        listDescriptor,
        getDescriptor,
        waitDescriptor
    ]

    static var toolDescriptors: [DirectToolDescriptor] {
        [
            createDescriptor,
            listDescriptor,
            getDescriptor,
            messageDescriptor,
            waitDescriptor,
            closeDescriptor
        ]
    }
}
