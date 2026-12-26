//
//  DirectSubAgentRuntime+StreamEvents.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The live turns of the delegated agents, as the stream event handler is told
//  of them.
//

import Foundation

extension DirectSubAgentRuntime {
    /// Installs the handler of the live turns of this runtime's agents (`nil`
    /// removes it). Unlike the tool one it is not handed to their backends,
    /// whose own runtime creates no agent.
    ///
    /// The work loop awaits the handler for every event, so the next one waits
    /// until it returns and nothing queues up. A handler installed during a
    /// turn is told of that agent from its next turn on.
    public func updateSubAgentStreamEventHandler(_ handler: DirectSubAgentStreamEventHandler?) {
        subAgentStreamEventHandler = handler
    }

    /// Tells the handler that the turn of `work` starts. Without a handler, or
    /// for an agent closed meanwhile, the turn is not streamed at all.
    func presentTurnStarted(_ work: AgentWork, agentID: String) async {
        guard let subAgentStreamEventHandler else { return }
        let event = mutateAgent(agentID, where: { $0.status != .closed }) { agent in
            agent.streamedExecutionRevision = agent.executionRevision
            return agent.streamEvent(.turnStarted(work.turnPrompt))
        }
        guard let event = event ?? nil else { return }
        await subAgentStreamEventHandler(event)
    }

    /// Tells the handler how the streamed turn of the agent ended, once: later
    /// calls for the same turn do nothing, nor does a call for a closed agent.
    func presentTurnEnded(_ outcome: DirectSubAgentStreamEvent.Outcome, agentID: String) async {
        let event = mutateAgent(
            agentID,
            where: { $0.status != .closed && $0.streamedExecutionRevision != nil }
        ) { agent in
            defer { agent.streamedExecutionRevision = nil }
            return agent.streamEvent(.turnEnded(outcome))
        }
        guard let event = event ?? nil, let subAgentStreamEventHandler else { return }
        guard Task.isCancelled else {
            await subAgentStreamEventHandler(event)
            return
        }
        // The cancellation of the turn must not cancel what tells its end.
        await Task(name: "Direct sub-agent turn end") {
            await subAgentStreamEventHandler(event)
        }.value
    }
}

extension DirectSubAgentRuntime.AgentWork {
    var turnPrompt: DirectSubAgentStreamEvent.TurnPrompt {
        switch origin {
        case .assignment: .assignment(prompt)
        case .sharedChat: .sharedChat
        case .direct: .direct(prompt)
        }
    }
}

extension DirectSubAgentRuntime.AgentRecord {
    /// The event that tells the handler `kind` of the streamed turn; `nil` when
    /// no turn is streamed.
    func streamEvent(_ kind: DirectSubAgentStreamEvent.Kind) -> DirectSubAgentStreamEvent? {
        streamedExecutionRevision.map {
            DirectSubAgentStreamEvent(
                agentID: id,
                rootSessionID: rootSessionID,
                executionRevision: $0,
                kind: kind
            )
        }
    }

    /// The event that forwards `event` to the handler; `nil` for what the
    /// handler is not told of: the tool calls have their own.
    func streamEvent(for event: DirectAgentEvent) -> DirectSubAgentStreamEvent? {
        switch event {
        case let .thought(delta):
            streamEvent(.thought(delta))
        case let .content(delta):
            streamEvent(.content(delta))
        case let .contextWindow(status):
            streamEvent(.contextWindow(status))
        case let .contextCompacted(compaction):
            streamEvent(.contextCompacted(compaction))
        case .status, .engineStarting, .diagnostic, .modelLoaded, .metrics,
             .subscriptionUsage, .toolCallPreview, .toolCallStarted, .toolCallCompleted,
             .sessionSnapshot, .turnEnded:
            nil
        }
    }
}
