//
//  TaskRecord.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  A persisted task of a session task graph: its definition, status,
//  attempts, results, evidence and reported progress, plus the complexity
//  rubric and delegation policies shown to agents.
//

import Foundation
import ToolCore

public struct TaskRecord: Codable, Equatable, Sendable, Identifiable {
    /// The valid range for task complexity; values outside it are clamped.
    public static let complexityRange: ClosedRange<Int> = 1...10

    /// Clamps a raw complexity value into `complexityRange`.
    public static func clampedComplexity(_ value: Int) -> Int {
        min(max(value, complexityRange.lowerBound), complexityRange.upperBound)
    }

    /// The valid range for a reported completion percentage; values outside it
    /// are clamped.
    public static let percentCompleteRange: ClosedRange<Int> = 0...100

    /// Clamps a raw completion percentage into `percentCompleteRange`.
    public static func clampedPercentComplete(_ value: Int) -> Int {
        min(max(value, percentCompleteRange.lowerBound), percentCompleteRange.upperBound)
    }

    /// Rounds a raw percentage to the nearest integer in `percentCompleteRange`,
    /// `nil` when it is not finite. The limit comes before the conversion, which
    /// traps on values `Int` cannot represent.
    static func roundedPercentComplete(_ value: Double) -> Int? {
        guard value.isFinite else { return nil }
        let lowerBound = Double(percentCompleteRange.lowerBound)
        let upperBound = Double(percentCompleteRange.upperBound)
        return Int(min(max(value.rounded(), lowerBound), upperBound))
    }

    /// The canonical complexity rubric shared by tool schemas and system prompts.
    public static let complexityRubric = "1-3 = simple lookup, single-file edit, or mechanical change; "
        + "4-6 = standard multi-file implementation or focused analysis; "
        + "7-10 = complex architecture, cross-system integration, or deep reasoning"

    /// The canonical policy for selecting a delegated agent and one of its
    /// authorized model bindings, when configured, from task complexity.
    public static let agentSelectionPolicy =
        "Exclude the profiles whose role, constraints, or tools do not fit the task. Within a "
        + "compatible profile, use the binding with the lowest capability that is at least the "
        + "task complexity; if none reaches it, use the highest one and report the gap."

    /// The canonical policy that treats configured model bindings as a cost
    /// signal when deciding between direct execution and delegation. It applies
    /// to every direct-versus-delegate decision, inside or outside a task graph.
    public static let delegationCostPolicy =
        "Bindings are a cost ladder, and direct work spends the main session model, normally the "
        + "most expensive: when a cheaper binding is sufficient, delegate to it even if direct "
        + "work would be faster, and keep the brief (files, constraints, acceptance criteria), "
        + "coordination, and validation for yourself. Only complexity-1 work whose context is "
        + "already in hand stays direct. When no compatible profile has bindings, work directly "
        + "unless real parallelism, separate ownership, or a different tool grant justifies a "
        + "sub-agent."

    /// The canonical coordinator policy for the shared chat (`agent.message`),
    /// beyond what the `agent.message` and `agent.wait` descriptions say.
    public static let collaborationPolicy =
        "Collaboration policy: coordinate delegated agents through the shared chat "
        + "(agent.message). A sub-agent that asks a question stops until you reply: answer at "
        + "once, then call agent.wait again. Correct agents while they work instead of waiting "
        + "for the end, and forward to parallel agents what concerns them."

    /// The coordinator policy for the binding verdicts of `agent.close`, given only while
    /// usage statistics are collected.
    static let bindingVerdictPolicy =
        "Binding verdicts: once you have checked the result of a sub-agent on a model binding and "
        + "no longer need it, call agent.close on it with accepted (and complexity if it has no "
        + "task), once per agent, before your final answer. Omit accepted if it stopped on a "
        + "provider error or was cancelled. Judge honestly: the verdicts calibrate the binding "
        + "capabilities."

    public let id: String
    public var title: String
    public var details: String?
    public var order: Int
    public var status: TaskStatus
    public var priority: TaskPriority
    public var dependsOn: [String]
    public var execution: TaskExecutionSpec
    public var acceptanceCriteria: [String]
    public var activeAttemptID: String?
    public var attempts: [TaskAttempt]
    public var result: TaskResult?
    public var statusReason: String?
    public var revision: Int
    public var complexity: Int
    /// The agent's estimate of the work done by the latest attempt, `nil` when
    /// none was reported. What the front ends show is
    /// `TaskPresentation.completionPercent(of:)`, which also weighs the status.
    public var percentComplete: Int?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: String,
        title: String,
        details: String? = nil,
        order: Int,
        status: TaskStatus = .pending,
        priority: TaskPriority = .normal,
        dependsOn: [String] = [],
        execution: TaskExecutionSpec = TaskExecutionSpec(),
        acceptanceCriteria: [String] = [],
        activeAttemptID: String? = nil,
        attempts: [TaskAttempt] = [],
        result: TaskResult? = nil,
        statusReason: String? = nil,
        revision: Int = 1,
        complexity: Int = 5,
        percentComplete: Int? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.details = details?.nilIfBlank
        self.order = order
        self.status = status
        self.priority = priority
        self.dependsOn = dependsOn
        self.execution = execution
        self.acceptanceCriteria = acceptanceCriteria.compactMap(\.nilIfBlank)
        self.activeAttemptID = activeAttemptID?.nilIfBlank
        self.attempts = attempts
        self.result = result
        self.statusReason = statusReason?.nilIfBlank
        self.revision = revision
        self.complexity = Self.clampedComplexity(complexity)
        self.percentComplete = percentComplete.map(Self.clampedPercentComplete)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case details
        case order
        case status
        case priority
        case dependsOn
        case execution
        case acceptanceCriteria
        case activeAttemptID
        case attempts
        case result
        case statusReason
        case revision
        case complexity
        case percentComplete
        case createdAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.details = try container.decodeIfPresent(String.self, forKey: .details)?.nilIfBlank
        self.order = try container.decode(Int.self, forKey: .order)
        self.status = try container.decode(TaskStatus.self, forKey: .status)
        self.priority = try container.decode(TaskPriority.self, forKey: .priority)
        self.dependsOn = try container.decodeIfPresent([String].self, forKey: .dependsOn) ?? []
        self.execution = try container.decodeIfPresent(TaskExecutionSpec.self, forKey: .execution) ?? TaskExecutionSpec()
        self.acceptanceCriteria = try container.decodeIfPresent([String].self, forKey: .acceptanceCriteria) ?? []
        self.activeAttemptID = try container.decodeIfPresent(String.self, forKey: .activeAttemptID)?.nilIfBlank
        self.attempts = try container.decodeIfPresent([TaskAttempt].self, forKey: .attempts) ?? []
        self.result = try container.decodeIfPresent(TaskResult.self, forKey: .result)
        self.statusReason = try container.decodeIfPresent(String.self, forKey: .statusReason)?.nilIfBlank
        self.revision = try container.decodeIfPresent(Int.self, forKey: .revision) ?? 1
        self.complexity = try container.decodeIfPresent(Int.self, forKey: .complexity).map { min(max($0, 1), 10) } ?? 5
        // Only an estimate: a value of another type reads as not reported instead
        // of keeping the whole checkpoint from opening.
        self.percentComplete = (try? container.decodeIfPresent(Double.self, forKey: .percentComplete))
            .flatMap(Self.roundedPercentComplete)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    public var activeAttempt: TaskAttempt? {
        guard let activeAttemptID else { return nil }
        return attempts.first { $0.id == activeAttemptID }
    }

    public var assigneeAgentID: String? { activeAttempt?.agentID }
}
