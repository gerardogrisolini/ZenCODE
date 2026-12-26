//
//  DirectAgentRuntime.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import FeatureKit
import Foundation
import ToolCore

public struct DirectAgentResponse: Sendable {
    public let text: String
    public let stopReason: String
    public let modelID: String

    public init(
        text: String,
        stopReason: String,
        modelID: String
    ) {
        self.text = text
        self.stopReason = stopReason
        self.modelID = modelID
    }
}

/// Tool arguments are JSON-compatible. They are stored as `[String: JSONValue]`
/// (a genuinely `Sendable` representation) and materialized as `[String: Any]`
/// through `argumentsObject` for compatibility with the public tool runtime API.
/// The previous `[String: Any]` storage required `@unchecked Sendable` and could
/// not prove the absence of shared mutable references; storing `JSONValue` makes
/// the conformance sound without changing the public surface.
public struct DirectAgentToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    private let arguments: [String: JSONValue]
    public let argumentsJSON: String
    /// Runtime-only descriptor metadata. Session/history persistence continues
    /// to store only id, name, and arguments.
    public let descriptorTitle: String?
    public let presentation: ToolPresentationDefinition?
    /// The host contract of the tool's descriptor, for observers of the call. The
    /// authorization of a call never relies on it: it reads the contract from the
    /// runtime that serves the tool.
    public let hostContract: ToolHostContract?

    public init(
        id: String,
        name: String,
        argumentsObject: [String: Any],
        argumentsJSON: String,
        descriptorTitle: String? = nil,
        presentation: ToolPresentationDefinition? = nil,
        hostContract: ToolHostContract? = nil
    ) {
        self.id = id
        self.name = name
        self.arguments = argumentsObject.mapValues { JSONValue(jsonObject: $0) }
        // `argumentsJSON` is not retained: execution always receives the exact
        // representation inspected by authorization gates, never an untrusted
        // parallel JSON blob.
        self.argumentsJSON = Self.canonicalArgumentsJSON(for: self.arguments)
        self.descriptorTitle = descriptorTitle
        self.presentation = presentation
        self.hostContract = hostContract
    }

    private init(
        id: String,
        name: String,
        arguments: [String: JSONValue],
        argumentsJSON: String,
        descriptorTitle: String?,
        presentation: ToolPresentationDefinition?,
        hostContract: ToolHostContract?
    ) {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.argumentsJSON = argumentsJSON
        self.descriptorTitle = descriptorTitle
        self.presentation = presentation
        self.hostContract = hostContract
    }

    /// The same call, with `descriptorTitle`, `presentation`, and `hostContract`
    /// as its runtime-only descriptor metadata (`nil` clears it). The ID, the name,
    /// and the arguments are carried over as they are stored, without
    /// converting or canonicalizing them again.
    func presented(
        descriptorTitle: String?,
        presentation: ToolPresentationDefinition?,
        hostContract: ToolHostContract?
    ) -> DirectAgentToolCall {
        DirectAgentToolCall(
            id: id,
            name: name,
            arguments: arguments,
            argumentsJSON: argumentsJSON,
            descriptorTitle: descriptorTitle,
            presentation: presentation,
            hostContract: hostContract
        )
    }

    /// The tool arguments as a JSON-compatible `[String: Any]` dictionary,
    /// materialized on demand from the stored `JSONValue` payload.
    public var argumentsObject: [String: Any] {
        arguments.mapValues { $0.jsonObject }
    }

    private static func canonicalArgumentsJSON(for arguments: [String: JSONValue]) -> String {
        JSONValue.object(arguments).compactString(sortedKeys: true)
    }
}

public struct DirectAgentToolResult: Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
        case completed
        case failed
        case permissionDenied
    }

    public let output: String
    public let summary: String
    public let modelOutput: String
    public let status: Status
    public let attachments: [AgentRuntimeAttachment]
    public let fileChanges: [OperationFileChange]
    /// The time ``DirectToolExecutor`` measured for the execution that
    /// produced this result, once, from the start of its dispatch to the
    /// result it returns. It lives in memory only: it is never persisted,
    /// never sent to the model, and reaches a wire only where a surface
    /// already shows a call's time. `nil` for every result the executor did
    /// not measure: a call cancelled before its dispatch, a call the executor
    /// refuses without dispatching it because its request is isolated from
    /// tools (`MemoryConsolidationContext.isIsolated`), or a result rebuilt
    /// from a transcript, a history, or a restored session.
    public let elapsed: Duration?
    /// The verification evidence the tool declared, for the observers of
    /// ``DirectAgentEvent/toolCallCompleted(_:_:)``. It lives in memory only,
    /// while the event is delivered: no transcript, history, snapshot, or wire
    /// carries it.
    public let verification: FeatureInvocationVerification?
    /// The background job the call started (``DirectExecJobRecord/id``), for a
    /// surface that shows the job with its call. As ``verification``, it lives
    /// in memory only.
    package let execJobRecordID: String?
    /// Whether the turn was already cancelled when the call ended; `nil` for a
    /// result the executor did not produce. The end of a call can be told long
    /// after it: the ones that run together are told together. As
    /// ``verification``, it lives in memory only.
    package private(set) var endedAfterCancellation: Bool?
    /// The live chat messages that reached the caller while the call ran, as
    /// the text its next request carries; `nil` when none did. They are not
    /// output of the tool: a generation client sends them as a user message
    /// after the results of the round, never inside one, because a model does
    /// not follow what it reads in a tool result.
    package private(set) var liveChatPrompt: String?

    public init(
        output: String,
        summary: String,
        modelOutput: String? = nil,
        status: Status = .completed,
        attachments: [AgentRuntimeAttachment] = [],
        fileChanges: [OperationFileChange] = [],
        elapsed: Duration? = nil,
        verification: FeatureInvocationVerification? = nil
    ) {
        self.init(
            output: output,
            summary: summary,
            modelOutput: modelOutput,
            status: status,
            attachments: attachments,
            fileChanges: fileChanges,
            elapsed: elapsed,
            verification: verification,
            execJobRecordID: nil
        )
    }

    package init(
        output: String,
        summary: String,
        modelOutput: String? = nil,
        status: Status = .completed,
        attachments: [AgentRuntimeAttachment] = [],
        fileChanges: [OperationFileChange] = [],
        elapsed: Duration? = nil,
        verification: FeatureInvocationVerification? = nil,
        execJobRecordID: String?,
        endedAfterCancellation: Bool? = nil,
        liveChatPrompt: String? = nil
    ) {
        self.output = output
        self.summary = summary
        self.modelOutput = modelOutput ?? output
        self.status = status
        self.attachments = attachments
        self.fileChanges = fileChanges
        self.elapsed = elapsed
        self.verification = verification
        self.execJobRecordID = execJobRecordID
        self.endedAfterCancellation = endedAfterCancellation
        self.liveChatPrompt = liveChatPrompt?.nilIfBlank
    }

    /// The display metadata of this result, without the tool payload: its
    /// summary, status and elapsed time. Only a failed call keeps its
    /// `output`, which is the description of the error (a non-completed
    /// status, a `Tool error:` output, or a `local.exec` that ended with a
    /// non-zero exit code, as ``ToolRenderingPolicy`` decides for `call`);
    /// every other call gets an empty one. Attachments, file changes, and
    /// verification evidence are always discarded. Use it for long-lived UI
    /// projections, not for transcripts or model input.
    public func metadataOnly(for call: DirectAgentToolCall) -> DirectAgentToolResult {
        DirectAgentToolResult(
            output: ToolRenderingPolicy.toolResultIsFailure(for: call, result: self) ? output : "",
            summary: summary,
            status: status,
            elapsed: elapsed
        )
    }

    /// The same result with `elapsed` as its measured time (`nil` clears it).
    public func withElapsed(_ elapsed: Duration?) -> DirectAgentToolResult {
        copy(modelOutput: modelOutput, fileChanges: fileChanges, elapsed: elapsed, verification: verification)
    }

    /// The same result without its verification evidence, for a projection that
    /// outlives the event that delivered it.
    func withoutVerification() -> DirectAgentToolResult {
        copy(modelOutput: modelOutput, fileChanges: fileChanges, elapsed: elapsed, verification: nil)
    }

    /// The same result naming the background job its call started: a result
    /// rebuilt from a history does not know it.
    package func withExecJobRecordID(_ id: String?) -> DirectAgentToolResult {
        DirectAgentToolResult(
            output: output,
            summary: summary,
            modelOutput: modelOutput,
            status: status,
            attachments: attachments,
            fileChanges: fileChanges,
            elapsed: elapsed,
            verification: verification,
            execJobRecordID: id,
            endedAfterCancellation: endedAfterCancellation,
            liveChatPrompt: liveChatPrompt
        )
    }

    /// The same result saying whether the turn was already cancelled when the
    /// call ended.
    package func ended(afterCancellation isAfter: Bool) -> DirectAgentToolResult {
        var result = self
        result.endedAfterCancellation = isAfter
        return result
    }

    /// The same result delivering `prompt`, the live chat messages that
    /// arrived during the call, beside its output.
    package func delivering(liveChatPrompt prompt: String) -> DirectAgentToolResult {
        var result = self
        result.liveChatPrompt = prompt.nilIfBlank
        return result
    }

    /// The same result with `modelOutput` and `fileChanges` replaced; a `nil`
    /// argument keeps the current value. Every other field, `elapsed`
    /// included, is kept.
    public func replacing(
        modelOutput: String? = nil,
        fileChanges: [OperationFileChange]? = nil
    ) -> DirectAgentToolResult {
        copy(
            modelOutput: modelOutput ?? self.modelOutput,
            fileChanges: fileChanges ?? self.fileChanges,
            elapsed: elapsed,
            verification: verification
        )
    }

    /// The one field-by-field copy of a result: every derived result is built
    /// here, so a new field has a single place to be carried over.
    private func copy(
        modelOutput: String,
        fileChanges: [OperationFileChange],
        elapsed: Duration?,
        verification: FeatureInvocationVerification?
    ) -> DirectAgentToolResult {
        DirectAgentToolResult(
            output: output,
            summary: summary,
            modelOutput: modelOutput,
            status: status,
            attachments: attachments,
            fileChanges: fileChanges,
            elapsed: elapsed,
            verification: verification,
            execJobRecordID: execJobRecordID,
            endedAfterCancellation: endedAfterCancellation,
            liveChatPrompt: liveChatPrompt
        )
    }

    public var isFailure: Bool {
        status != .completed
            || output.trimmingCharacters(in: .whitespacesAndNewlines)
            .hasPrefix("Tool error:")
    }

    public var isPermissionDenied: Bool {
        status == .permissionDenied
    }
}

/// Prefill and generation speed reported by an in-process engine, live while a
/// round is running and with the exact engine values once it has ended.
///
/// Both speeds travel together: once the generation starts, the prefill speed
/// of the same round stays available next to the live generation speed.
public struct DirectAgentGenerationThroughput: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case prefill
        case generation
    }

    /// The phase the engine is in, or the last one the round reached.
    public let phase: Phase
    /// Tokens per second of the prompt evaluation; `nil` while it cannot be
    /// measured yet, or when the whole prompt came from the cache.
    public let prefillTokensPerSecond: Double?
    /// Tokens per second of the generation; `nil` until it can be measured.
    public let generationTokensPerSecond: Double?
    /// Live prefill progress, relative to the sync that is running: the prompt
    /// prefix reused from cache is excluded from both counts. `nil` outside
    /// the live prefill, including the final values of a round.
    public let processedTokens: Int?
    public let targetTokens: Int?

    public init(
        phase: Phase,
        prefillTokensPerSecond: Double? = nil,
        generationTokensPerSecond: Double? = nil,
        processedTokens: Int? = nil,
        targetTokens: Int? = nil
    ) {
        self.phase = phase
        self.prefillTokensPerSecond = prefillTokensPerSecond
        self.generationTokensPerSecond = generationTokensPerSecond
        self.processedTokens = processedTokens
        self.targetTokens = targetTokens
    }
}

public struct DirectAgentGenerationMetrics: Sendable, Equatable {
    /// Prompt tokens evaluated during prefill. Excludes tokens known to have
    /// been reused from the prompt cache.
    public let promptTokenCount: Int?
    /// Prompt tokens reused from cache. `nil` when the backend does not report
    /// cache usage; an explicit cache miss is represented by zero.
    public let cachedPromptTokenCount: Int?
    /// Tokens generated by the latest model round.
    public let completionTokenCount: Int?
    public let responseDurationSeconds: Double?
    public let contextTokenCount: Int?
    public let clearsPromptMetrics: Bool
    /// When true, this event is a complete metrics snapshot and must not
    /// inherit unavailable values from an earlier model round.
    public let replacesPreviousMetrics: Bool
    /// Prefill and generation speed of the round in progress, or the exact
    /// values of the round that just ended. `nil` for providers that do not
    /// report it.
    public let throughput: DirectAgentGenerationThroughput?
    /// A throttled in-flight update carrying only `throughput`. It must not
    /// count as the first metrics event of a turn, and automation printing
    /// skips it.
    public let isLiveProgress: Bool

    public init(
        promptTokenCount: Int?,
        cachedPromptTokenCount: Int? = nil,
        completionTokenCount: Int?,
        responseDurationSeconds: Double? = nil,
        contextTokenCount: Int? = nil,
        clearsPromptMetrics: Bool = false,
        replacesPreviousMetrics: Bool = false,
        throughput: DirectAgentGenerationThroughput? = nil,
        isLiveProgress: Bool = false
    ) {
        self.promptTokenCount = promptTokenCount
        self.cachedPromptTokenCount = cachedPromptTokenCount
        self.completionTokenCount = completionTokenCount
        self.responseDurationSeconds = responseDurationSeconds
        self.contextTokenCount = contextTokenCount
        self.clearsPromptMetrics = clearsPromptMetrics
        self.replacesPreviousMetrics = replacesPreviousMetrics
        self.throughput = throughput
        self.isLiveProgress = isLiveProgress
    }

    /// Folds an incoming metrics event into the metrics observed so far during
    /// the same turn.
    ///
    /// This is the single definition of the merge semantics shared by every
    /// consumer (status bar and sub-agent overview), so both presentations
    /// agree on how partial provider updates accumulate:
    /// - a snapshot event (`replacesPreviousMetrics`) wins outright, and so
    ///   does the first event of a turn, when `current` is nil;
    /// - otherwise each unavailable field inherits the previous value, so a
    ///   completion-only update does not erase the prefill counters;
    /// - `clearsPromptMetrics` suppresses that inheritance for the prompt
    ///   fields only, letting a provider retract stale prefill values;
    /// - `throughput` follows the same inheritance, so a live update replaces
    ///   the speed while the counters of the previous round stay visible, and
    ///   a snapshot without it clears the speed.
    public static func merging(
        current: DirectAgentGenerationMetrics?,
        update: DirectAgentGenerationMetrics
    ) -> DirectAgentGenerationMetrics {
        guard let current, !update.replacesPreviousMetrics else {
            return update
        }
        return DirectAgentGenerationMetrics(
            promptTokenCount: update.clearsPromptMetrics
            ? update.promptTokenCount
            : update.promptTokenCount ?? current.promptTokenCount,
            cachedPromptTokenCount: update.clearsPromptMetrics
            ? update.cachedPromptTokenCount
            : update.cachedPromptTokenCount ?? current.cachedPromptTokenCount,
            completionTokenCount: update.completionTokenCount ?? current.completionTokenCount,
            responseDurationSeconds: update.responseDurationSeconds ?? current.responseDurationSeconds,
            contextTokenCount: update.contextTokenCount ?? current.contextTokenCount,
            clearsPromptMetrics: update.clearsPromptMetrics,
            replacesPreviousMetrics: update.replacesPreviousMetrics,
            throughput: update.throughput ?? current.throughput,
            isLiveProgress: update.isLiveProgress
        )
    }

    public var totalTokenCount: Int? {
        if let contextTokenCount {
            return contextTokenCount
        }

        switch (promptTokenCount, completionTokenCount) {
        case let (prompt?, completion?):
            return prompt + (cachedPromptTokenCount ?? 0) + completion
        case let (prompt?, nil):
            return prompt + (cachedPromptTokenCount ?? 0)
        case let (nil, completion?):
            return (cachedPromptTokenCount ?? 0) + completion
        default:
            return cachedPromptTokenCount
        }
    }
}

public struct DirectAgentContextWindowStatus: Sendable, Equatable {
    public let usedTokens: Int?
    public let maxTokens: Int?
    public let modelID: String
    public let isApproximate: Bool

    public init(
        usedTokens: Int?,
        maxTokens: Int?,
        modelID: String,
        isApproximate: Bool
    ) {
        self.usedTokens = usedTokens
        self.maxTokens = maxTokens
        self.modelID = modelID
        self.isApproximate = isApproximate
    }
}

public struct DirectAgentSubscriptionUsageStatus: Sendable, Equatable {
    public let provider: String
    public let dailyUsedPercent: Double?
    public let weeklyUsedPercent: Double?
    public let dailyResetsInSeconds: Int?
    public let weeklyResetsInSeconds: Int?

    public init(
        provider: String,
        dailyUsedPercent: Double?,
        weeklyUsedPercent: Double?,
        dailyResetsInSeconds: Int? = nil,
        weeklyResetsInSeconds: Int? = nil
    ) {
        self.provider = provider
        self.dailyUsedPercent = dailyUsedPercent.map { min(max($0, 0), 100) }
        self.weeklyUsedPercent = weeklyUsedPercent.map { min(max($0, 0), 100) }
        self.dailyResetsInSeconds = dailyResetsInSeconds
        self.weeklyResetsInSeconds = weeklyResetsInSeconds
    }

    public var hasValues: Bool {
        dailyUsedPercent != nil || weeklyUsedPercent != nil
    }
}

public struct DirectAgentTurnOutcome: Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
        case completed
        case cancelled
        case failed
    }

    public let status: Status
    public let message: String?

    public init(status: Status, message: String? = nil) {
        self.status = status
        self.message = message?.nilIfBlank
    }

    public static let completed = DirectAgentTurnOutcome(status: .completed)
    public static let cancelled = DirectAgentTurnOutcome(status: .cancelled)

    public static func failed(message: String?) -> DirectAgentTurnOutcome {
        DirectAgentTurnOutcome(status: .failed, message: message)
    }
}

public enum DirectAgentEvent: Sendable {
    case status(String)
    /// A local engine (DS4) is being started. `command` holds the exact
    /// `key=value` options the engine is opened with, to show in the chat.
    case engineStarting(command: String)
    case diagnostic(String)
    case thought(String)
    case modelLoaded(String)
    case metrics(DirectAgentGenerationMetrics)
    case contextWindow(DirectAgentContextWindowStatus)
    /// The runtime compacted the conversation by itself (before a request, or
    /// to retry after the provider refused one for the context limit).
    case contextCompacted(DirectAgentContextCompaction)
    case subscriptionUsage(DirectAgentSubscriptionUsageStatus)
    case content(String)
    case toolCallPreview(DirectAgentToolCallPreview)
    case toolCallStarted(DirectAgentToolCall)
    case toolCallCompleted(DirectAgentToolCall, DirectAgentToolResult)
    case sessionSnapshot(AgentRuntimeSessionSnapshot)
    case turnEnded(DirectAgentTurnOutcome)
}

/// A delegated agent's tool lifecycle event. Rendering surfaces receive the
/// original call and result instead of a lossy name/target projection, allowing
/// them to reuse the coordinator's canonical tool rows in their own layout.
public struct DirectSubAgentToolEvent: Sendable {
    public enum Lifecycle: Sendable {
        case started
        case completed(DirectAgentToolResult)
    }

    public let agentID: String
    public let agentName: String
    public let toolCall: DirectAgentToolCall
    public let lifecycle: Lifecycle
    /// The coordinator session the agent belongs to, which routes the event
    /// to the chat session that presents it; `nil` when the producer does
    /// not know it, and the agent is then looked up by ``agentID``.
    public let rootSessionID: String?
    /// Completed assistant commentary immediately preceding a tool call.
    public let commentary: String?
    /// The task the agent is bound to (its record's task, fixed when the
    /// agent is created); `nil` for an agent without a task. Runtime only:
    /// what attributes the call's file changes to a task for selective undo.
    public let taskID: String?
    /// The task graph of ``taskID``; `nil` without a claimed task. Runtime
    /// only: the same task ID in two graphs of one session is not one task.
    public let taskGraphID: String?
    /// Whether the call failed because its turn was cancelled
    /// (``DirectSubAgentRuntime/cancelAgentTurn(id:rootSessionID:)``): one that
    /// failed before that, and is only told now, did not.
    public let isCancelled: Bool

    public init(
        agentID: String,
        agentName: String,
        toolCall: DirectAgentToolCall,
        lifecycle: Lifecycle,
        rootSessionID: String? = nil,
        commentary: String? = nil,
        taskID: String? = nil,
        taskGraphID: String? = nil,
        isCancelled: Bool = false
    ) {
        self.agentID = agentID
        self.agentName = agentName
        self.toolCall = toolCall
        self.lifecycle = lifecycle
        self.rootSessionID = rootSessionID
        self.commentary = commentary
        self.taskID = taskID
        self.taskGraphID = taskGraphID
        self.isCancelled = isCancelled
    }
}

public typealias DirectSubAgentToolEventHandler = @Sendable (DirectSubAgentToolEvent) async -> Void

/// One step of a delegated agent's live turn: its start, the text and the
/// reasoning as the model streams them, and its end. The tool calls between
/// them arrive as ``DirectSubAgentToolEvent``.
///
/// Every `thought`, `content`, and `contextWindow` lies between the
/// `turnStarted` and the `turnEnded` of its ``executionRevision``. The two
/// always come in pairs, except when the agent is closed: nothing follows a
/// close, which the agent's snapshot reports.
public struct DirectSubAgentStreamEvent: Sendable {
    /// What the turn answers.
    public enum TurnPrompt: Sendable, Equatable {
        /// The prompt the agent was created with.
        case assignment(String)
        /// Live messages delivered to the agent, which the shared chat holds.
        case sharedChat
        /// Any other prompt queued for the agent.
        case direct(String)
    }

    public enum Outcome: Sendable, Equatable {
        case completed
        /// The turn failed, with the description of its error.
        case failed(String)
        /// The turn alone was cancelled; the agent is still open.
        case cancelled
    }

    public enum Kind: Sendable, Equatable {
        case turnStarted(TurnPrompt)
        /// A reasoning delta, as the model streamed it.
        case thought(String)
        /// A text delta, as the model streamed it.
        case content(String)
        case contextWindow(DirectAgentContextWindowStatus)
        /// The runtime compacted the conversation of the agent.
        case contextCompacted(DirectAgentContextCompaction)
        case turnEnded(Outcome)
    }

    public let agentID: String
    /// The coordinator session the agent belongs to.
    public let rootSessionID: String
    /// The execution of the agent the event belongs to
    /// (``DirectSubAgentRuntime/AgentSnapshot/executionRevision``).
    public let executionRevision: UInt64
    public let kind: Kind

    public init(
        agentID: String,
        rootSessionID: String,
        executionRevision: UInt64,
        kind: Kind
    ) {
        self.agentID = agentID
        self.rootSessionID = rootSessionID
        self.executionRevision = executionRevision
        self.kind = kind
    }
}

public typealias DirectSubAgentStreamEventHandler = @Sendable (DirectSubAgentStreamEvent) async -> Void
