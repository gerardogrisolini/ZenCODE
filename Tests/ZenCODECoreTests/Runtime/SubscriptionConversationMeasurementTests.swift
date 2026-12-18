//
//  SubscriptionConversationMeasurementTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/12/26.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODERuntime

/// The subscription preflight before the history was measured once per round,
/// copied verbatim as the reference for its decisions.
private enum LegacySubscriptionPreflight {
    static func preflightCompaction(
        _ messages: [[String: Any]],
        estimate: SubscriptionCompactionSupport.RequestEstimate,
        maxTokens: Int?,
        maxOutputTokens: Int?,
        reserveTokenCount: Int
    ) -> SubscriptionCompactionSupport.PreflightOutcome {
        let runtimeMessages = RemoteGenerationClient.agentRuntimeMessages(from: messages)
        let messageTokens = AgentConversationCompactionSupport.estimatedTokenCount(
            for: runtimeMessages
        )
        let budget = SubscriptionCompactionSupport.compactionBudget(
            contextWindowTokens: maxTokens,
            maxOutputTokens: maxOutputTokens,
            reserveTokenCount: reserveTokenCount,
            overhead: SubscriptionCompactionSupport.requestOverhead(
                estimate: estimate,
                runtimeConversationTokens: messageTokens
            )
        )

        if budget.reservationExceedsContextWindow,
           let contextWindowTokens = budget.contextWindowTokens {
            return .unsatisfiableBudget(
                contextWindowTokens: contextWindowTokens,
                maxOutputTokens: budget.maxOutputTokens,
                overheadTokens: budget.reservedOverheadTokens
            )
        }

        guard estimate.isMeasured,
              let promptTokenBudget = budget.promptTokenBudget,
              AgentConversationCompactionPolicy.shouldCompactHistory(
                  usedTokens: messageTokens,
                  maxTokens: promptTokenBudget,
                  messageCount: SubscriptionCompactionSupport.conversationMessageCount(in: messages)
              ) else {
            return .notNeeded
        }

        guard messageTokens
            > AgentConversationCompactionPolicy.targetTokenCount(for: promptTokenBudget) else {
            return .notNeeded
        }

        let result = AgentConversationCompactionSupport.compactedMessagesIfNeeded(
            runtimeMessages,
            budget: budget,
            force: true
        )
        guard result.wasCompacted,
              result.estimatedTokenCount < result.originalEstimatedTokenCount else {
            return .notNeeded
        }
        return .compacted(result)
    }

    /// The legacy `AgentConversationCompactionSupport.estimatedTokenCount(for:)`.
    static func estimatedTokenCount(for messages: [AgentRuntimeMessage]) -> Int {
        let characterCount = messages.reduce(0) {
            $0 + AgentConversationCompactionSupport.estimatedCharacterCount(for: [$1])
        }
        guard characterCount > 0 else { return 0 }
        return max(Int((Double(characterCount) / 4.0).rounded(.up)), 1)
    }
}

/// Comparable form of a compaction decision.
private struct CompactionSnapshot: Equatable {
    let messages: [AgentRuntimeMessage]
    let wasCompacted: Bool
    let originalEstimatedTokenCount: Int
    let estimatedTokenCount: Int
    let maxTokens: Int?
    let compactedSystemPrompt: String?
    let keptRecentMessageCount: Int

    init(_ result: AgentConversationCompactionResult) {
        messages = result.messages
        wasCompacted = result.wasCompacted
        originalEstimatedTokenCount = result.originalEstimatedTokenCount
        estimatedTokenCount = result.estimatedTokenCount
        maxTokens = result.maxTokens
        compactedSystemPrompt = result.compactedSystemPrompt
        keptRecentMessageCount = result.keptRecentMessageCount
    }
}

private enum PreflightSnapshot: Equatable {
    case notNeeded
    case unsatisfiableBudget(Int, Int, Int)
    case compacted(CompactionSnapshot)

    init(_ outcome: SubscriptionCompactionSupport.PreflightOutcome) {
        switch outcome {
        case .notNeeded:
            self = .notNeeded
        case let .unsatisfiableBudget(window, output, overhead):
            self = .unsatisfiableBudget(window, output, overhead)
        case let .compacted(result):
            self = .compacted(CompactionSnapshot(result))
        }
    }
}

struct SubscriptionConversationMeasurementTests {
    private typealias Measurement = SubscriptionCompactionSupport.ConversationMeasurement

    private static var histories: [[[String: Any]]] {
        [
            [],
            [["role": "system", "content": "solo sistema"]],
            AnthropicRequestFixtures.remoteHistory(turns: 1),
            AnthropicRequestFixtures.remoteHistory(turns: 12),
            AnthropicRequestFixtures.remoteHistory(turns: 40, fillerRepeats: 30)
        ]
    }

    /// `remoteHistory(turns: 50, fillerRepeats: 20)` whose last ten turns are
    /// text only: its images (ten of them) all lie in the older turns.
    ///
    /// An image costs `AgentConversationCompactionSupport.estimatedImageTokenCount`
    /// (4,800 tokens). One in the minimum recent window of the small targets
    /// below leaves the memory summary almost no room, and `bestCandidate` then
    /// lowers the summary budget one character at a time (its known worst case,
    /// O(summary budget × feasible suffixes)): about 6 s per compaction, 27 s
    /// for this suite. The suite checks measurement reuse and the turn-memory
    /// rewrites, not that search, so the recent turns carry no image.
    private static var largeHistory: [[String: Any]] {
        var turn = -1
        return AnthropicRequestFixtures.remoteHistory(turns: 50, fillerRepeats: 20).map { message in
            if (message["role"] as? String) == "user" {
                turn += 1
            }
            guard turn >= 40, let items = message["content"] as? [[String: Any]] else {
                return message
            }
            var textOnly = message
            textOnly["content"] = items.filter { ($0["type"] as? String) != "image_url" }
            return textOnly
        }
    }

    @Test func measurementMatchesTheSharedEstimator() {
        for history in Self.histories {
            let runtimeMessages = RemoteGenerationClient.agentRuntimeMessages(from: history)
            let measurement = Measurement(messages: history)
            #expect(measurement.runtimeMessages == runtimeMessages)
            #expect(
                measurement.tokenCount
                    == AgentConversationCompactionSupport.estimatedTokenCount(for: runtimeMessages)
            )
            #expect(
                measurement.tokenCount
                    == LegacySubscriptionPreflight.estimatedTokenCount(for: runtimeMessages)
            )
        }
    }

    enum TurnMemoryCase: String, CaseIterable, Sendable {
        case nothingToMerge
        case blockOnTextPrompt
        case instructionOnly
        case blockOnMultimodalPrompt
        case recordedAdditionsAndNewBlock
        case recordedAdditionIsTheCurrentOne
        case emptyRecordedAddition
        case toolOnlyTail
        case noUserMessage
        case unrecognizedContentShape
    }

    private static func turnMemoryScenario(
        _ scenario: TurnMemoryCase
    ) -> (history: [[String: Any]], block: String?, instruction: String?) {
        let recorded = { (message: [String: Any], block: String) in
            RemoteGenerationClient.recordingTurnAddition(on: message, block: block, instruction: "Rispondi in italiano.")
        }
        var history = AnthropicRequestFixtures.remoteHistory(turns: 6)
        let block = "<memory>Fatto ricordato 🧠 \(AnthropicRequestFixtures.unicodeText)</memory>"
        switch scenario {
        case .nothingToMerge:
            return (history, nil, nil)
        case .blockOnTextPrompt:
            return (history, block, "Rispondi in breve.")
        case .instructionOnly:
            return (history, nil, "Rispondi in breve.")
        case .blockOnMultimodalPrompt:
            history[history.count - 1] = [
                "role": "user",
                "content": [
                    ["type": "text", "text": "Cosa vedi?"],
                    ["type": "image_url", "image_url": ["url": AnthropicRequestFixtures.pngDataURL]]
                ] as [[String: Any]]
            ]
            return (history, block, nil)
        case .recordedAdditionsAndNewBlock:
            history[1] = recorded(history[1], "<memory>vecchio turno</memory>")
            history[4] = recorded(history[4], "<memory>altro turno 😀</memory>")
            return (history, block, nil)
        case .recordedAdditionIsTheCurrentOne:
            history[1] = recorded(history[1], "<memory>vecchio turno</memory>")
            history[history.count - 1] = recorded(history[history.count - 1], block)
            return (history, block, "Rispondi in italiano.")
        case .emptyRecordedAddition:
            history[1][RemoteGenerationClient.turnAdditionKey] = ""
            return (history, nil, nil)
        case .toolOnlyTail:
            history.removeLast()
            history[1] = recorded(history[1], "<memory>vecchio</memory>")
            return (history, block, nil)
        case .noUserMessage:
            return (
                history.filter { ($0["role"] as? String) != "user" },
                block,
                "Rispondi."
            )
        case .unrecognizedContentShape:
            history[history.count - 1] = ["role": " User ", "content": 42]
            return (history, block, nil)
        }
    }

    /// The overhead record measures the outgoing copy by correcting only the
    /// messages the turn memory may rewrite; it must equal a full measurement.
    @Test(arguments: TurnMemoryCase.allCases)
    func outgoingCopyIsMeasuredExactly(_ scenario: TurnMemoryCase) {
        let (history, block, instruction) = Self.turnMemoryScenario(scenario)
        let outgoing = RemoteGenerationClient.applyingCurrentTurnMemory(
            to: history,
            block: block,
            instruction: instruction
        )
        let measurement = Measurement(messages: history)
        let rewritten = RemoteGenerationClient.indicesRewrittenByTurnMemory(in: history)
        let fullRuntime = RemoteGenerationClient.agentRuntimeMessages(from: outgoing)

        #expect(
            measurement.characterCount(ofCopy: outgoing, rewrittenIndices: rewritten)
                == AgentConversationCompactionSupport.estimatedCharacterCount(for: fullRuntime)
        )
        let tokens = measurement.tokenCount(ofCopy: outgoing, rewrittenIndices: rewritten)
        #expect(tokens == LegacySubscriptionPreflight.estimatedTokenCount(for: fullRuntime))

        // The overhead the client records, against the legacy path.
        for estimate in [
            SubscriptionCompactionSupport.RequestEstimate(totalTokens: 90_000, staticOverheadTokens: 7_000),
            SubscriptionCompactionSupport.RequestEstimate(totalTokens: 1_000, staticOverheadTokens: 9_000),
            .unmeasured
        ] {
            #expect(
                SubscriptionCompactionSupport.requestOverhead(
                    estimate: estimate,
                    runtimeConversationTokens: tokens
                ) == SubscriptionCompactionSupport.requestOverhead(
                    estimate: estimate,
                    messages: outgoing
                )
            )
        }
    }

    @Test func copyOfAnotherLengthIsMeasuredFromScratch() {
        let history = AnthropicRequestFixtures.remoteHistory(turns: 3)
        let longer = history + [["role": "user", "content": "in più"]]
        #expect(
            Measurement(messages: history).tokenCount(ofCopy: longer, rewrittenIndices: [])
                == AgentConversationCompactionSupport.estimatedTokenCount(
                    for: RemoteGenerationClient.agentRuntimeMessages(from: longer)
                )
        )
    }

    private struct PreflightScenario {
        let history: [[String: Any]]
        let estimate: SubscriptionCompactionSupport.RequestEstimate
        let maxTokens: Int?
        let maxOutputTokens: Int?
    }

    private static var preflightScenarios: [PreflightScenario] {
        let small = AnthropicRequestFixtures.remoteHistory(turns: 4)
        let large = largeHistory
        let largeTokens = Measurement(messages: large).tokenCount
        let measured = SubscriptionCompactionSupport.RequestEstimate(
            totalTokens: Int(Double(largeTokens) * 1.3) + 4_000,
            staticOverheadTokens: 4_000
        )
        return [
            // Plenty of room.
            .init(history: large, estimate: measured, maxTokens: 1_000_000, maxOutputTokens: 32_000),
            // Over the trigger: compacts.
            .init(history: large, estimate: measured, maxTokens: largeTokens, maxOutputTokens: 4_000),
            .init(history: large, estimate: measured, maxTokens: largeTokens / 2, maxOutputTokens: 2_000),
            // Output and static overhead fill the window.
            .init(history: large, estimate: measured, maxTokens: 10_000, maxOutputTokens: 8_000),
            // Unmeasured estimate, unknown window, short history.
            .init(history: large, estimate: .unmeasured, maxTokens: largeTokens / 2, maxOutputTokens: 2_000),
            .init(history: large, estimate: measured, maxTokens: nil, maxOutputTokens: 2_000),
            .init(
                history: Array(small.prefix(4)),
                estimate: measured,
                maxTokens: 1_000,
                maxOutputTokens: 100
            ),
            .init(history: [], estimate: measured, maxTokens: 50_000, maxOutputTokens: 1_000)
        ]
    }

    /// The Anthropic preflight (with a measurement) and the ChatGPT one
    /// (without) decide as the legacy code did.
    @Test func preflightDecisionsMatchTheLegacyPreflight() {
        var outcomes: [PreflightSnapshot] = []
        for scenario in Self.preflightScenarios {
            for reserve in [0, 8_192] {
                let legacy = PreflightSnapshot(
                    LegacySubscriptionPreflight.preflightCompaction(
                        scenario.history,
                        estimate: scenario.estimate,
                        maxTokens: scenario.maxTokens,
                        maxOutputTokens: scenario.maxOutputTokens,
                        reserveTokenCount: reserve
                    )
                )
                let measured = PreflightSnapshot(
                    SubscriptionCompactionSupport.preflightCompaction(
                        scenario.history,
                        measurement: Measurement(messages: scenario.history),
                        estimate: scenario.estimate,
                        maxTokens: scenario.maxTokens,
                        maxOutputTokens: scenario.maxOutputTokens,
                        reserveTokenCount: reserve
                    )
                )
                let unmeasured = PreflightSnapshot(
                    SubscriptionCompactionSupport.preflightCompaction(
                        scenario.history,
                        estimate: scenario.estimate,
                        maxTokens: scenario.maxTokens,
                        maxOutputTokens: scenario.maxOutputTokens,
                        reserveTokenCount: reserve
                    )
                )
                #expect(measured == legacy)
                #expect(unmeasured == legacy)
                outcomes.append(legacy)
            }
        }
        // Every kind of decision is covered.
        #expect(outcomes.contains(.notNeeded))
        #expect(outcomes.contains { if case .unsatisfiableBudget = $0 { true } else { false } })
        #expect(outcomes.contains { if case .compacted = $0 { true } else { false } })
    }

    /// The round-start compaction check decides on a measurement exactly as
    /// it did on the messages.
    @Test func roundStartCompactionMatchesTheUnmeasuredPath() {
        let large = Self.largeHistory
        let largeTokens = Measurement(messages: large).tokenCount
        let overheads: [SubscriptionCompactionSupport.RequestOverhead] = [
            .none,
            .init(staticOverheadTokens: 3_000, conversationInflationFactor: 1.4)
        ]
        var compactedAtLeastOnce = false
        for history in Self.histories + [large] {
            for maxTokens in [nil, 1_000_000, largeTokens, largeTokens / 3] as [Int?] {
                for force in [false, true] {
                    for overhead in overheads {
                        let legacy = SubscriptionCompactionSupport.compactedMessagesIfNeeded(
                            history,
                            maxTokens: maxTokens,
                            maxOutputTokens: 4_000,
                            reserveTokenCount: 0,
                            force: force,
                            overhead: overhead
                        )
                        let measured = SubscriptionCompactionSupport.compactedMessagesIfNeeded(
                            measurement: Measurement(messages: history),
                            maxTokens: maxTokens,
                            maxOutputTokens: 4_000,
                            reserveTokenCount: 0,
                            force: force,
                            overhead: overhead
                        )
                        #expect(CompactionSnapshot(measured) == CompactionSnapshot(legacy))
                        compactedAtLeastOnce = compactedAtLeastOnce || legacy.wasCompacted
                    }
                }
            }
        }
        #expect(compactedAtLeastOnce)
    }

    @Test func tokenEstimateMatchesTheLegacyFormula() {
        let byteCounts = Array(0...4_096) + [99_999, 1_500_001, 4_000_003, Int(Int32.max)]
        for byteCount in byteCounts {
            let legacy: Int? = byteCount > 0
                ? max(Int((Double(byteCount) / 4.0).rounded(.up)), 1)
                : nil
            #expect(SubscriptionCompactionSupport.tokenEstimate(serializedByteCount: byteCount) == legacy)
        }
    }

    /// ChatGPT shares the serialized estimate: it must be unchanged.
    @Test func chatGPTEstimateMatchesTheLegacySerializedEstimate() {
        let input: [Any] = SubscriptionImageTokenEstimateTests.removingImages(
            from: AnthropicRequestFixtures.remoteHistory(turns: 8)
        )
        let tools = AnthropicRequestFixtures.handWrittenTools
        let cases: [(String?, [Any], [[String: Any]])] = [
            (nil, [], []),
            ("  ", [], []),
            ("Istruzioni \(AnthropicRequestFixtures.unicodeText)", [], []),
            (nil, input, []),
            (nil, [], tools),
            ("Istruzioni", input, tools)
        ]
        for (instructions, input, tools) in cases {
            var payload: [String: Any] = [:]
            if let instructions = instructions?.nilIfBlank {
                payload["instructions"] = instructions
            }
            if !input.isEmpty {
                payload["input"] = input
            }
            if !tools.isEmpty {
                payload["tools"] = tools
            }
            #expect(
                ChatGPTSubscriptionRequestBuilder.estimatedContextTokenCount(
                    instructions: instructions,
                    input: input,
                    toolPayloads: tools
                ) == LegacyAnthropicRequestPipeline.serializedPayloadTokenEstimate(payload)
            )
        }
    }

    @Test func roundMeasurementIsReusedOnlyForTheSameSessionAndRevision() {
        let first: [[String: Any]] = [["role": "user", "content": "uno"]]
        let second: [[String: Any]] = [["role": "user", "content": "due, più lungo del primo"]]
        let firstCount = Measurement(messages: first).characterCount
        let secondCount = Measurement(messages: second).characterCount
        #expect(firstCount != secondCount)

        let roundStart = AnthropicSubscriptionGenerationClient.conversationMeasurement(
            of: first,
            sessionID: "s",
            atRevision: 7,
            reusing: nil
        )
        #expect(roundStart.measurement.characterCount == firstCount)
        #expect(roundStart.revision == 7 && roundStart.sessionID == "s")

        // Same session, no write since: reused as is, without measuring.
        let reused = AnthropicSubscriptionGenerationClient.conversationMeasurement(
            of: second,
            sessionID: "s",
            atRevision: 7,
            reusing: roundStart
        )
        #expect(reused.measurement.characterCount == firstCount)

        // Any write since, or another session: measured again.
        for (sessionID, revision) in [("s", UInt64(8)), ("t", UInt64(7))] {
            let fresh = AnthropicSubscriptionGenerationClient.conversationMeasurement(
                of: second,
                sessionID: sessionID,
                atRevision: revision,
                reusing: roundStart
            )
            #expect(fresh.measurement.characterCount == secondCount)
            #expect(fresh.revision == revision && fresh.sessionID == sessionID)
        }
    }
}
