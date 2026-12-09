//
//  ChatGPTSubscriptionGenerationClient+Accumulator.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore
#if canImport(os)
import os
#endif

extension ChatGPTSubscriptionGenerationClient {
    struct StreamAccumulatorResult {
        let text: String
        let reasoningText: String
        let stopReason: String
        let toolCalls: [DirectAgentToolCall]
        let usage: RemoteGenerationUsage?
        let firstDeltaAt: Date?
        let latestResponseID: String?
        let didEmitContent: Bool
        let reasoningItemsJSON: String?
    }

    /// Streaming callbacks may cross concurrency domains; all accumulator mutations are serialized by actor isolation.
    actor StreamAccumulator {
        private var responseText = ""
        private var responseReasoningText = ""
        private struct ReasoningSummaryKey: Hashable {
            let itemID: String?
            let summaryIndex: Int
        }
        /// Snapshots belong to one summary part, not to the entire response.
        private var reasoningSummaryText: [ReasoningSummaryKey: String] = [:]
        private var stopReason = "end_turn"
        private var toolCallAccumulator = RemoteToolCallAccumulator()
        private var requestUsage: RemoteGenerationUsage?
        private var firstDeltaAt: Date?
        private var latestResponseID: String?
        private var didEmitContent = false
        /// Replayable reasoning items in stream order, deduplicated by `id`, so
        /// the model's reasoning can be replayed on later requests while `store`
        /// is disabled (matching the Codex CLI behavior).
        private var reasoningItems: [[String: Any]] = []
        private var reasoningItemIndexByID: [String: Int] = [:]

        func ingest(_ streamObject: StreamAccumulatorObject) throws -> [DirectAgentEvent] {
            guard let object = streamObject.value.objectValue?.mapValues(\.jsonObject) else {
                return []
            }

            if let errorMessage = ChatGPTSubscriptionGenerationClient.responseErrorMessage(from: object) {
                throw ChatGPTSubscriptionGenerationError.responseFailed(errorMessage)
            }

            if let responseID = ChatGPTSubscriptionGenerationClient.responseID(from: object) {
                latestResponseID = responseID
            }

            var events: [DirectAgentEvent] = []

            if let subscriptionUsage =
                ChatGPTSubscriptionGenerationClient.subscriptionUsage(from: object) {
                events.append(.subscriptionUsage(subscriptionUsage))
            }
            let normalizedType = (object["type"] as? String)
                .map(normalizedEventType) ?? ""
            let didParseSummaryEvent = ingestReasoningSummaryEvent(
                object, normalizedType: normalizedType, events: &events
            )
            var didParseContentFromResponsesEvent = false
            var didParseReasoningDeltaFromResponsesEvent = didParseSummaryEvent

            for event in ResponsesStreamParser.parse(object) {
                switch event {
                case let .content(delta):
                    guard !delta.isEmpty else {
                        continue
                    }
                    bufferContentDelta(delta)
                    markFirstDelta()
                    didParseContentFromResponsesEvent = true
                case let .contentSnapshot(snapshot):
                    if bufferContentSnapshot(snapshot) {
                        markFirstDelta()
                    }
                    didParseContentFromResponsesEvent = true
                case let .reasoning(delta):
                    guard !didParseSummaryEvent, !delta.isEmpty else {
                        continue
                    }
                    didParseReasoningDeltaFromResponsesEvent = true
                    markFirstDelta()
                    responseReasoningText.append(delta)
                    events.append(.thought(delta))
                case let .responseToolCallItem(item, outputIndex):
                    markFirstDelta()
                    toolCallAccumulator.ingestResponseToolCallItem(
                        item,
                        outputIndex: outputIndex
                    )
                case let .responseReasoningItem(item):
                    if let event = appendReasoningItemSnapshot(item) {
                        events.append(event)
                    }
                    ingestReasoningItem(item)
                case let .responseToolCallArgumentsDelta(event):
                    markFirstDelta()
                    toolCallAccumulator.ingestResponseToolCallArgumentsDelta(event)
                case let .responseToolCallArgumentsDone(event):
                    markFirstDelta()
                    toolCallAccumulator.ingestResponseToolCallArgumentsDone(event)
                case let .stop(reason):
                    if stopReason == "refusal", reason == "end_turn" {
                        break
                    }
                    stopReason = reason
                case let .failure(message):
                    throw ChatGPTSubscriptionGenerationError.responseFailed(message)
                case let .usage(remoteUsage):
                    requestUsage = remoteUsage
                case .discardToolCalls:
                    toolCallAccumulator = RemoteToolCallAccumulator()
                case .toolCallDelta, .ignored:
                    continue
                }
            }

            switch normalizedType {
            case "response_output_text_delta",
                 "response_content_part_delta":
                guard !didParseContentFromResponsesEvent,
                      let delta = ChatGPTSubscriptionGenerationClient.responseContentDelta(from: object),
                      !delta.isEmpty else {
                    return events
                }
                bufferContentDeltaOrSnapshot(delta)
                markFirstDelta()
            case "response_reasoning_summary_text_delta",
                 "response_reasoning_text_delta",
                 "response_reasoning_delta",
                 "response_reasoning_summary_delta",
                 "response_reasoning_raw_content_delta",
                 "agent_reasoning",
                 "agent_reasoning_raw_content",
                 "agent_reasoning_section_break",
                 "reasoning_content_delta",
                 "reasoning_raw_content_delta",
                 "reasoning_summary_delta",
                 "reasoning_summary_part_added":
                if !didParseReasoningDeltaFromResponsesEvent,
                   let delta = ChatGPTSubscriptionGenerationClient.responseReasoningDelta(from: object),
                   !delta.isEmpty {
                    markFirstDelta()
                    responseReasoningText.append(delta)
                    events.append(.thought(delta))
                }
            case "response_completed",
                 "response_done",
                 "response_incomplete":
                if let completedText = ChatGPTSubscriptionGenerationClient.completedResponseText(from: object),
                   !completedText.isEmpty {
                    // ChatGPT Subscription may revise streamed text before the final
                    // response snapshot. Intermediate deltas are buffered, not emitted;
                    // emit only the completed assistant content so the terminal never
                    // shows both a draft and the corrected final answer.
                    markFirstDelta()
                    responseText = completedText
                    if !didEmitContent {
                        didEmitContent = true
                        events.append(.content(completedText))
                    }
                }
            default:
                break
            }

            return events
        }

        func recordCompletionResponseID(_ responseID: String?) {
            guard let responseID = responseID?.nilIfBlank else {
                return
            }
            latestResponseID = responseID
        }

        /// The statistics of the request as the accumulator holds them; the only way to read them
        /// when `result()` throws on invalid tool-call arguments.
        func requestStats(requestStartedAt: Date) -> RemoteGenerationStats {
            RemoteGenerationStats(
                usage: requestUsage, requestStartedAt: requestStartedAt, firstDeltaAt: firstDeltaAt,
                finishedAt: Date(), generatedCharacterCount: responseText.count
            )
        }

        func result() throws -> StreamAccumulatorResult {
            let remoteToolCalls = try toolCallAccumulator.finalize()
            let reasoningItemsJSON: String?
            if reasoningItems.isEmpty {
                reasoningItemsJSON = nil
            } else if let data = try? JSONValue(jsonObject: reasoningItems).jsonData(
                outputFormatting: [.withoutEscapingSlashes]
            ) {
                reasoningItemsJSON = String(decoding: data, as: UTF8.self)
            } else {
                reasoningItemsJSON = nil
            }
            return StreamAccumulatorResult(
                text: responseText,
                reasoningText: responseReasoningText,
                stopReason: stopReason,
                toolCalls: remoteToolCalls,
                usage: requestUsage,
                firstDeltaAt: firstDeltaAt,
                latestResponseID: latestResponseID,
                didEmitContent: didEmitContent,
                reasoningItemsJSON: reasoningItemsJSON
            )
        }

        /// Stores a replayable reasoning item, replacing any earlier version that
        /// shares the same `id` so a later, more complete snapshot wins.
        private func ingestReasoningItem(_ item: [String: Any]) {
            guard ChatGPTSubscriptionGenerationClient.reasoningItemHasReplayableContent(item) else {
                return
            }
            markFirstDelta()
            let sanitizedItem = ChatGPTSubscriptionGenerationClient.sanitizedReasoningItem(item)
            if let id = ChatGPTSubscriptionGenerationClient.stringValue(item["id"])?.nilIfBlank {
                if let existingIndex = reasoningItemIndexByID[id] {
                    reasoningItems[existingIndex] = sanitizedItem
                } else {
                    reasoningItemIndexByID[id] = reasoningItems.count
                    reasoningItems.append(sanitizedItem)
                }
            } else {
                reasoningItems.append(sanitizedItem)
            }
        }

        private func bufferContentDelta(_ delta: String) {
            guard !delta.isEmpty else {
                return
            }
            responseText.append(delta)
        }

        private func bufferContentDeltaOrSnapshot(_ delta: String) {
            guard !delta.isEmpty else {
                return
            }
            if !responseText.isEmpty,
               Self.looksLikeRevisedSnapshot(delta, replacing: responseText) {
                responseText = delta
            } else {
                responseText.append(delta)
            }
        }

        private func bufferContentSnapshot(_ snapshot: String) -> Bool {
            guard !snapshot.isEmpty else {
                return false
            }
            if !responseText.isEmpty,
               Self.looksLikeRevisedSnapshot(snapshot, replacing: responseText) {
                responseText = snapshot
                return true
            }
            let delta = RemoteStreamAccumulator.streamContentDelta(
                fromSnapshot: snapshot,
                accumulatedText: responseText
            )
            guard !delta.isEmpty else {
                return false
            }
            responseText.append(delta)
            return true
        }

        /// Public summary events can arrive as deltas or complete part snapshots.
        /// Read only their documented text fields; encrypted replay data is never display text.
        private func ingestReasoningSummaryEvent(
            _ object: [String: Any],
            normalizedType: String,
            events: inout [DirectAgentEvent]
        ) -> Bool {
            let text: String?
            let isDelta: Bool
            switch normalizedType {
            case "response_reasoning_summary_text_delta",
                 "response_reasoning_summary_delta",
                 "reasoning_summary_delta",
                 "reasoning_summary_part_added":
                // Preserve legacy payload shapes and whitespace-only chunks before
                // falling back to the compatibility parser (which filters blanks).
                text = (object["delta"] as? String)
                    ?? ((object["delta"] as? [String: Any])?["text"] as? String)
                    ?? (object["text"] as? String)
                    ?? ChatGPTSubscriptionGenerationClient.responseReasoningDelta(from: object)
                isDelta = true
            case "response_reasoning_summary_text_done":
                text = object["text"] as? String
                isDelta = false
            case "response_reasoning_summary_part_added", "response_reasoning_summary_part_done":
                let part = object["part"] as? [String: Any]
                text = part?["type"] as? String == "summary_text" ? part?["text"] as? String : nil
                isDelta = false
            default:
                return false
            }
            guard let text else { return false }
            let key = ReasoningSummaryKey(
                itemID: object["item_id"] as? String,
                summaryIndex: RemoteGenerationClient.integerValue(object["summary_index"]) ?? 0
            )
            let delta = appendReasoningSummary(text, key: key, isDelta: isDelta)
            if !delta.isEmpty {
                events.append(.thought(delta))
            }
            return true
        }

        private func appendReasoningSummary(
            _ text: String,
            key: ReasoningSummaryKey,
            isDelta: Bool
        ) -> String {
            var accumulated = reasoningSummaryText[key] ?? ""
            if !isDelta, reasoningSummaryText[key] == nil {
                let anonymousKey = ReasoningSummaryKey(itemID: nil, summaryIndex: key.summaryIndex)
                if key.itemID != nil,
                   let anonymousText = reasoningSummaryText[anonymousKey],
                   text.hasPrefix(anonymousText) {
                    accumulated = anonymousText
                    reasoningSummaryText.removeValue(forKey: anonymousKey)
                }
                // Adopt unkeyed compatibility summaries once, even when this snapshot adds nothing.
                reasoningSummaryText[key] = accumulated
            }
            let delta: String
            if isDelta {
                delta = text
            } else if text.hasPrefix(accumulated) {
                delta = String(text.dropFirst(accumulated.count))
            } else {
                // ACP thought chunks are append-only: do not replay a revised snapshot.
                return ""
            }
            guard !delta.isEmpty else { return "" }
            reasoningSummaryText[key] = accumulated + delta
            responseReasoningText.append(delta)
            markFirstDelta()
            return delta
        }

        private func appendReasoningItemSnapshot(_ item: [String: Any]) -> DirectAgentEvent? {
            if let summary = item["summary"] as? [[String: Any]], !summary.isEmpty {
                var delta = ""
                for (index, part) in summary.enumerated() {
                    guard part["type"] as? String == "summary_text",
                          let text = part["text"] as? String else { continue }
                    delta.append(appendReasoningSummary(
                        text,
                        key: ReasoningSummaryKey(itemID: item["id"] as? String, summaryIndex: index),
                        isDelta: false
                    ))
                }
                return delta.isEmpty ? nil : .thought(delta)
            }
            guard let snapshot = ChatGPTSubscriptionGenerationClient
                .reasoningText(from: item)?
                .nilIfBlank else {
                return nil
            }

            let delta: String
            if responseReasoningText.isEmpty {
                delta = snapshot
            } else if snapshot.hasPrefix(responseReasoningText) {
                delta = String(snapshot.dropFirst(responseReasoningText.count))
            } else {
                return nil
            }

            guard !delta.isEmpty else {
                return nil
            }
            markFirstDelta()
            responseReasoningText.append(delta)
            return .thought(delta)
        }

        private static func looksLikeRevisedSnapshot(
            _ candidate: String,
            replacing accumulated: String
        ) -> Bool {
            let candidateCharacters = Array(candidate)
            let accumulatedCharacters = Array(accumulated)
            let shorterCount = min(candidateCharacters.count, accumulatedCharacters.count)
            let longerCount = max(candidateCharacters.count, accumulatedCharacters.count)
            guard shorterCount >= 24,
                  Double(shorterCount) / Double(longerCount) >= 0.75 else {
                return false
            }

            let prefixCount = zip(candidateCharacters, accumulatedCharacters)
                .prefix { $0 == $1 }
                .count
            let suffixCount = zip(candidateCharacters.reversed(), accumulatedCharacters.reversed())
                .prefix { $0 == $1 }
                .count
            return prefixCount + suffixCount >= Int(Double(shorterCount) * 0.6)
        }

        private func markFirstDelta() {
            if firstDeltaAt == nil {
                firstDeltaAt = Date()
            }
        }
    }

    struct StreamAccumulatorObject: Sendable {
        let value: JSONValue

        init(_ value: [String: Any]) {
            self.value = JSONValue(jsonObject: value)
        }
    }
}
