//  Created by Gerardo Grisolini on 30/05/26.
//
import Foundation
import ToolCore
import ZenCODERuntime

/// Runtime projection only; the session owns one instance per incarnation and
/// the orchestrator remains the sole DAG owner. The projection reads one graph
/// snapshot and presents its tasks as the `plan`; the agents that work on them
/// have their own rows (see ``ACPSubAgentRowPresentation``).
///
/// Two paths present through it: a prompt, whose presentation writes the plan
/// through its pipeline and acknowledges it once the pipeline accepted it, and
/// the session's own observer or an explicit `/tasks`, which read the graph,
/// write the plan themselves and acknowledge it. Preparing never commits
/// deduplication state, so a plan that a cancelled observer or a rejected
/// pipeline unit did not write is prepared again; ``acknowledge(_:)`` does,
/// once the plan reached the writer (or the pipeline).
///
/// Preparing does reserve the graph as the newest one prepared
/// (``planToPresent(for:force:)``), so a plan built from a snapshot an event
/// later than one already prepared is dropped instead of written over it: both
/// paths read the graph immediately before preparing, and the later read wins
/// the reservation whichever write reaches the writer first.
actor ACPTaskPresentation {
    private var lastPlan: JSONValue?
    /// The graph the newest plan was prepared from. Revisions are compared only
    /// within one graph: another graph replaces the section.
    private var newestGraphID: String?
    private var newestGraphRevision: Int?

    /// Called only once `plan` reached its destination: the unit the prompt
    /// pipeline accepted, or the writer.
    func acknowledge(_ plan: JSONValue) {
        lastPlan = plan
    }

    /// The `plan` to write for `graph`, or `nil` when that graph's plan is
    /// already the one presented (`force` presents it anyway) or when a newer
    /// graph was already prepared. It reserves `graph` as the newest prepared
    /// one; the caller writes the plan and then calls ``acknowledge(_:)``.
    func planToPresent(
        for graph: TaskGraphSnapshot?,
        force: Bool = false,
        protocolVersion: ACPProtocolVersion = .v1
    ) -> JSONValue? {
        let plan = Self.planUpdate(for: graph, protocolVersion: protocolVersion)
        guard isNotOlder(graph) else { return nil }
        newestGraphID = graph?.id
        newestGraphRevision = graph?.revision
        return force || lastPlan != plan ? plan : nil
    }

    /// Whether `plan`, prepared for `graph`, is still to be written when its
    /// turn comes: neither it nor the plan of a newer graph was written
    /// meanwhile.
    func isOwed(_ plan: JSONValue, for graph: TaskGraphSnapshot?, force: Bool) -> Bool {
        force || (lastPlan != plan && isNotOlder(graph))
    }

    /// Whether `graph` is not older than the newest graph a plan was prepared
    /// from. A graph the projection has never seen, and the absence of a graph,
    /// are always accepted.
    private func isNotOlder(_ graph: TaskGraphSnapshot?) -> Bool {
        guard let graph,
              graph.id == newestGraphID,
              let newestRevision = newestGraphRevision else {
            return true
        }
        return graph.revision >= newestRevision
    }

    /// The `plan` update of `graph`: the Tasks section of the ACP client, with
    /// one entry per task of the graph. It has the v1 shape in both versions
    /// (``ACPV2SessionUpdateEncoder`` makes it a `plan_update`); the version
    /// decides the statuses an entry can have.
    static func planUpdate(
        for graph: TaskGraphSnapshot?,
        protocolVersion: ACPProtocolVersion = .v1
    ) -> JSONValue {
        .object([
            "sessionUpdate": .string("plan"),
            "entries": .array(orderedTasks(graph).map {
                entry($0, protocolVersion: protocolVersion)
            })
        ])
    }

    /// The tasks of `graph` in the order the terminal and Telegram list them:
    /// by `order`, then by id.
    private static func orderedTasks(_ graph: TaskGraphSnapshot?) -> [TaskRecord] {
        (graph?.tasks ?? []).sorted {
            $0.order == $1.order ? $0.id < $1.id : $0.order < $1.order
        }
    }

    /// One plan entry. ACP's status enum has no failure values, so a task that
    /// needs the operator's attention keeps a `pending` status and says which
    /// state it is in. Only v2 has a `cancelled` status.
    static func entry(
        _ task: TaskRecord,
        protocolVersion: ACPProtocolVersion = .v1
    ) -> JSONValue {
        let status: String
        let label: String
        switch task.status {
        case .pending:
            (status, label) = ("pending", "")
        case .inProgress:
            (status, label) = ("in_progress", "")
        case .awaitingValidation:
            (status, label) = ("in_progress", "[\(task.status.rawValue)] ")
        case .completed:
            (status, label) = ("completed", "")
        case .cancelled where protocolVersion == .v2:
            (status, label) = ("cancelled", "")
        case .blocked, .failed, .cancelled:
            (status, label) = ("pending", "[\(task.status.rawValue)] ")
        }
        return .object([
            "content": .string(label + task.title),
            "priority": .string(priority(task.priority)),
            "status": .string(status)
        ])
    }

    private static func priority(_ priority: TaskPriority) -> String {
        switch priority {
        case .low: "low"
        case .normal: "medium"
        case .high: "high"
        }
    }
}

extension ZenCODEACPBridge {
    /// Whether `promptID` still holds the live incarnation `epoch` of
    /// `sessionID`: the bridge's own entry and the host's reservation.
    func isCurrentPresentation(sessionID: String, epoch: UInt64, promptID: UUID) async -> Bool {
        await reservedPromptSession(sessionID: sessionID, epoch: epoch, promptID: promptID) != nil
    }

    /// Publishes the `plan` of the session's graph through the pipeline of the
    /// prompt `promptID`, when it changed.
    func publishTaskPresentation(
        sessionID: String, epoch: UInt64, promptID: UUID,
        presentation: ACPTaskPresentation, pipeline: ACPPromptUpdatePipeline
    ) async {
        guard await isCurrentPresentation(sessionID: sessionID, epoch: epoch, promptID: promptID) else { return }
        let graph: TaskGraphSnapshot?
        do { graph = try await sessionRunner.taskGraphSnapshot(sessionID: sessionID) }
        catch { return } // An unavailable snapshot is not an authoritative clear.
        guard !Task.isCancelled,
              await isCurrentPresentation(sessionID: sessionID, epoch: epoch, promptID: promptID),
              let plan = await presentation.planToPresent(
                  for: graph, protocolVersion: protocolVersion
              ) else { return }
        guard !Task.isCancelled,
              await isCurrentPresentation(sessionID: sessionID, epoch: epoch, promptID: promptID) else { return }
        await pipeline.enqueue(.init(kind: .consume(plan)), onAccepted: {
            await presentation.acknowledge(plan)
        }).value
    }
}
