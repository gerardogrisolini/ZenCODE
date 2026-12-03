// Hidden coordination prompts; their text is shared by every frontend.

import ToolCore

extension PlanningCommandKernel {
    /// Shared wait rule for every hidden planning prompt: the Planner can take
    /// longer than the default `agent.wait` timeout, and the coordinator must
    /// not end its turn while the Planner is still working.
    static let plannerWaitInstruction = """
        Call agent.wait with timeoutSeconds 900. If agent.wait times out or reports the Planner \
        still running, queued, or pending, call agent.wait again; never end the turn while the \
        Planner is still working.
        """

    /// The coordinator only starts the Planner and waits for it: the Planner's
    /// own output is what the user sees as the result of this turn.
    static func planStartPrompt(goal: String, planners: [AgentProfile]) -> String {
        """
        You only start the Planner for this /plan request and wait for it. Do not plan, draft, \
        summarize, or rewrite a plan yourself: ZenCODE shows the Planner's own output to the user \
        as the result of this turn.

        Planning goal requested by the user: \(goal)

        1. Call agent.create once, with one agent named "\(planAuthorAgentName)" and \
        \(AgentProfileStore.delegationProfileClause(planners)). In its prompt ask it to prepare an \
        implementation plan for the goal above: quote the goal verbatim and add only constraints the \
        user already stated in this conversation.
        2. \(plannerWaitInstruction) If the Planner asks you something in chat, answer with agent.message \
        using only facts already present in the conversation; when the answer is a decision for the \
        user, tell the Planner to ask it in its final output.
        3. When the Planner has finished, end your turn with one short sentence. Do not call todo.write \
        and do not edit files.
        """
    }

    /// The user's reply only travels to the Planner: the coordinator relays it
    /// and waits again, without answering or summarizing.
    static func planContinuationPrompt(
        state: PlanningCommandRuntimeState,
        planners: [AgentProfile]
    ) -> String {
        let profileClause = AgentProfileStore.delegationProfileClause(planners)
        let transcript = state.exchanges.enumerated().map { index, exchange in
            "Question block \(index + 1):\n\(exchange.plannerMessage)\n\nOperator reply \(index + 1):\n\(exchange.userReply)"
        }.joined(separator: "\n\n")
        let routing: String
        if let plannerAgentID = state.plannerAgentID?.nilIfBlank {
            routing = """
            Send the user's reply verbatim to the existing Planner with agent.message, using agent id \
            "\(plannerAgentID)", then wait for that agent. \(plannerWaitInstruction) If and only if that \
            agent no longer exists, call agent.create once with one agent named \
            "\(planAuthorAgentName)" and \(profileClause), give it the original goal and the transcript \
            below, and wait for it the same way.
            """
        } else {
            routing = """
            Call agent.create once with one agent named "\(planAuthorAgentName)" and \
            \(profileClause), give it the original goal and the transcript below, then wait for it. \
            \(plannerWaitInstruction)
            """
        }

        let reply = state.exchanges.last?.userReply ?? ""
        let transcriptSection = transcript.isEmpty ? "" : """


        Complete question/answer transcript:
        \(transcript)
        """
        return """
        The user replied to the Planner of this /plan request. You only relay the reply and wait for \
        the Planner; do not answer, plan, or summarize yourself: ZenCODE shows the Planner's own output \
        to the user as the result of this turn.

        Original planning goal: \(state.goal)

        User's reply:
        \(reply)

        \(routing)

        When the Planner has finished, end your turn with one short sentence. Do not call todo.write \
        and do not edit files.\(transcriptSection)
        """
    }

    static func planImplementationPrompt(for plan: TerminalSessionPlan) -> String {
        """
        Implement the active approved plan now, using the session task graph as the control \
        plane. Complete every task in the graph, deciding for yourself whether to work \
        directly or delegate. Validate important changes before marking tasks completed. \
        Stop when the graph is completed or a real blocker is reached. Do not recreate or \
        replace the approved plan.

        Goal: \(plan.originalGoal)

        Approved plan:
        \(plan.consolidatedText)

        Your final summary must follow the session response language from the system prompt. \
        Do not answer in English merely because this internal prompt is in English.
        """
    }

    static func savedPlanContextMessage(
        _ savedPlan: SavedTaskPlan,
        plan: TerminalSessionPlan
    ) -> String {
        let savingAgent = savedPlan.snapshot.savingAgentName?.nilIfBlank.map {
            "\nSaved by agent: \($0)"
        } ?? ""
        return """
        [Saved plan handoff]
        A plan from an earlier ZenCODE session has been loaded for review and further elaboration. \
        Treat it as unapproved until the user explicitly runs /plan approve.\(savingAgent)

        Original goal:
        \(plan.originalGoal)

        Saved plan:
        \(plan.consolidatedText)
        """
    }
}
