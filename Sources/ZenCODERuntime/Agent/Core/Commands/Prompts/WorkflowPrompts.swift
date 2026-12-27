// Initial, operator-driven, and automatic continuation of the same goal graph.

import ToolCore

extension PlanningCommandKernel {
    /// The completion contract shared by the initial `/goal` prompt and every
    /// continuation prompt. A clarification round-trip must not weaken it.
    static let workflowCompletionContract = """
        - Keep working until the goal and every acceptance criterion are met and validated. Do not \
        stop after planning, after a partial implementation, or because one task or attempt ended. \
        Add newly discovered work to the same graph.
        - Completed tasks do not close the goal. When the whole goal is validated and every task is \
        completed, call tasks.list for the current graph revision, then tasks.update with only \
        graphID, expectedRevision, and workflow: {state: "completed"}. Only then report the final summary.
        - If a requirement or a necessary decision is unclear and neither the workspace nor the \
        context settles it, ask the user instead of guessing: call tasks.list, then tasks.update with \
        only graphID, expectedRevision, and workflow: {state: "awaiting_user", message: "your question"}, \
        and end the turn with the question in normal prose. The reply resumes this same graph.
        - Stop without reaching the goal only for a genuine blocker that clarification, direct work, \
        delegation, retry, and project evidence cannot resolve: make the same tasks.update call with \
        state "blocked" and a message that states what is needed, then end the turn. Text alone never \
        changes the workflow state.
        """

    /// The invariant execution rules, shared by the initial and continuation
    /// prompts so a resumed workflow cannot silently lose them.
    static func workflowRules(graphID: String) -> String {
        """
        - Use only the graph \(graphID): do not recreate or replace it, and keep all the work in it, \
        direct work included. /goal grants no extra tools or permissions.
        - Respect dependencies; never claim a task twice.
        - Direct work: execution.executor coordinator, tasks.update to in_progress before you start, \
        completed only after validation. Delegated work: execution.executor sub_agent, claimed with \
        `taskID` in its agent.create item.
        - After a failure call tasks.retry before a new attempt: tasks.update to in_progress for \
        direct work, a new agent.create item with `taskID` for delegated work. A closed attempt \
        cannot resume.
        - Write the final summary in the session response language, even though this prompt is in English.
        """
    }

    /// Resumes an existing workflow graph after the user answered the
    /// coordinator (clarification round-trip) or after a restart restored the
    /// graph. The graph ID, the completion contract and the execution rules are
    /// re-injected verbatim so the continuation turn is not a plain chat turn.
    static func workflowContinuationPrompt(
        state: WorkflowCommandRuntimeState,
        pendingTaskCount: Int,
        totalTaskCount: Int
    ) -> String {
        let goalLine = state.goal.nilIfBlank.map { "Goal: \($0)" }
            ?? "Original goal unavailable: this legacy checkpoint did not record it. Ask the user for any missing objective; do not invent one."
        let transcript = state.exchanges.suffix(3).map { exchange in
            """
            You asked:
            \(exchange.coordinatorMessage)

            The user answered:
            \(exchange.userReply)
            """
        }.joined(separator: "\n\n").nilIfBlank
            ?? "(no recorded exchange: continue from the state stored in the task graph.)"
        return """
        Continue the goal workflow you are already coordinating, with the same task graph, completion \
        contract, and execution rules. This is not a new goal or a plain chat turn.

        \(goalLine)

        Active workflow task graph: \(state.graphID)
        Task graph state: \(pendingTaskCount) of \(totalTaskCount) tasks still open.

        Latest exchange with the user:
        \(transcript)

        Apply the user's answer or, when the exchange above says the previous turn did not finish, \
        recover that interrupted work. Start with tasks.list for \(state.graphID) to re-establish the \
        current state, then resume on this same graph and add any newly required tasks to it with \
        tasks.create.

        Completion contract:
        \(workflowCompletionContract)

        Rules:
        \(workflowRules(graphID: state.graphID))
        """
    }

    /// Re-enters an open workflow after the coordinator ended a generation
    /// without either completing its graph or asking an explicit clarification.
    /// This is the runtime enforcement that makes `/goal` persistent rather than
    /// a one-shot prompt convention.
    static func workflowAutomaticContinuationPrompt(
        goal: String,
        graph: TaskGraphSnapshot
    ) -> String {
        let goalLine = (graph.workflow?.originalGoal ?? goal.nilIfBlank).map { "Goal: \($0)" }
            ?? "Original goal unavailable: this legacy checkpoint did not record it. Ask the user for any missing objective; do not invent one."
        let counts = Dictionary(grouping: graph.tasks, by: \.status)
            .map { status, tasks in "\(status.rawValue)=\(tasks.count)" }
            .sorted()
            .joined(separator: ", ")
            .nilIfBlank ?? "no tasks defined"
        return """
        Continue the active /goal workflow automatically. Your previous generation ended, but the \
        runtime verified that the goal graph is not complete. This is not a new user request, and a \
        progress summary is not enough.

        \(goalLine)

        Active workflow task graph: \(graph.id)
        Current task state: \(counts).

        Call tasks.list for \(graph.id) first. If the graph has no tasks, finish establishing the \
        objective and create them. Otherwise continue with every pending, blocked, failed, or \
        awaiting-validation task. Do not wait for the user unless a material decision cannot be \
        settled from the request, workspace, context, or project conventions.

        Completion contract:
        \(workflowCompletionContract)

        Rules:
        \(workflowRules(graphID: graph.id))
        """
    }

    static func workflowPrompt(goal: String, graphID: String) -> String {
        return """
        Work autonomously until the goal is complete or a genuine blocker requires a pause. Keep all \
        the work in the active persistent task graph, do it directly or delegate it, and validate the \
        result. Delegation is optional: when you can delegate, decide with the delegation policy \
        already given in this session.

        Goal: \(goal)

        Active workflow task graph: \(graphID)

        Completion contract:
        \(workflowCompletionContract)

        Phase 0 — Establish the objective:
        - Treat the goal as the outcome the user wants, not as a question to answer. Inspect the \
        workspace, documentation, current implementation, tests, and session context to find the \
        change it requires, and turn it into explicit, testable acceptance criteria that also cover \
        integration, regression protection, validation, and user-visible documentation when applicable.
        - Settle ordinary details from project conventions and evidence, without asking the user to \
        confirm them. Do not create speculative tasks while a material decision is still ambiguous.

        Phase 1 — Plan the task graph:
        - Add all the tasks to the active graph with one tasks.create call. Each task is a coherent \
        unit that one executor can own end to end; tasks that do not depend on each other have an \
        empty dependsOn, so they can run in parallel.

        Phase 2 — Execute:
        - Take the runnable tasks from tasks.list with runnableOnly=true, and repeat as tasks complete \
        until none is left. Delegate independent runnable tasks together in one agent.create call.
        - Check each delegated result with tasks.get against its acceptance criteria and the current \
        files, and record the outcome with tasks.update. If it is not good, record the task as failed \
        and retry it, delegated or direct.

        Phase 3 — Final review:
        - Check the changed files and the whole goal against its acceptance criteria, then finalize the \
        workflow as the Completion contract says.
        - Report briefly what was done, key decisions, validation results, and only non-blocking \
        follow-ups. Never present an unmet requirement or acceptance criterion as a follow-up.

        Rules:
        \(workflowRules(graphID: graphID))
        """
    }
}
