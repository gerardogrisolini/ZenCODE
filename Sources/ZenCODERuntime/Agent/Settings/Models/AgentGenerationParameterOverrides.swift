//
//  AgentGenerationParameterOverrides.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

public struct AgentStructuredOutputFormat: Codable, Equatable, Hashable, Sendable {
    public static let defaultName = "structured_output"

    public var name: String?
    public var schema: JSONValue?
    public var strict: Bool

    public init(
        name: String? = nil,
        schema: JSONValue? = nil,
        strict: Bool = true
    ) {
        self.name = name?.nilIfBlank
        self.schema = schema
        self.strict = strict
    }

    public var isEmpty: Bool {
        schema == nil || schema == .null
    }

    public var nilIfEmpty: AgentStructuredOutputFormat? {
        isEmpty ? nil : self
    }

    public func normalized() -> Self {
        Self(
            name: Self.sanitizedName(name),
            schema: schema,
            strict: strict
        )
    }

    public var responsesTextFormatPayload: [String: Any]? {
        guard let normalized = nilIfEmpty?.normalized(), let schema = normalized.schema else {
            return nil
        }
        return [
            "type": "json_schema",
            "name": Self.sanitizedName(normalized.name),
            "schema": schema.jsonObject,
            "strict": normalized.strict
        ]
    }

    public var chatCompletionsResponseFormatPayload: [String: Any]? {
        guard let normalized = nilIfEmpty?.normalized(), let schema = normalized.schema else {
            return nil
        }
        return [
            "type": "json_schema",
            "json_schema": [
                "name": Self.sanitizedName(normalized.name),
                "schema": schema.jsonObject,
                "strict": normalized.strict
            ]
        ]
    }

    public static func sanitizedName(_ value: String?) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            return defaultName
        }

        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        var scalars = String.UnicodeScalarView()
        var previousWasReplacement = false
        for scalar in trimmed.unicodeScalars {
            if allowed.contains(scalar) {
                scalars.append(scalar)
                previousWasReplacement = false
            } else if !previousWasReplacement {
                scalars.append("_")
                previousWasReplacement = true
            }
            if scalars.count >= 64 {
                break
            }
        }

        let sanitized = String(scalars)
        return sanitized.isEmpty ? defaultName : sanitized
    }
}

public struct AgentGenerationParameterOverrides: Codable, Equatable, Hashable, Sendable {
    public var maxTokens: Int?
    /// Subscription discovery wire mode; without metadata no thinking capability is inferred.
    public var subscriptionThinkingMode: String?
    /// Exact ChatGPT catalog effort values; nil preserves legacy effort mapping.
    public var subscriptionReasoningLevels: [String]?
    public var structuredOutput: AgentStructuredOutputFormat?
    public var maxKVSize: Int?
    public var temperature: Double?
    public var topP: Double?
    public var topK: Int?
    public var minP: Double?
    public var repetitionPenalty: Double?
    public var repetitionContextSize: Int?
    public var presencePenalty: Double?
    public var presenceContextSize: Int?
    public var frequencyPenalty: Double?
    public var frequencyContextSize: Int?
    public var prefillStepSize: Int?
    public var kvBits: Int?
    public var kvGroupSize: Int?
    public var quantizedKVStart: Int?
    /// The voice ID of a live model; nil uses the provider's default voice.
    public var realtimeVoice: String?
    /// The model that transcribes the user's speech on an OpenAI Realtime
    /// compatible endpoint; nil keeps the entry's default.
    public var realtimeInputTranscriptionModel: String?
    /// The seconds of silence after which the provider of a live model takes
    /// the user's sentence as finished and answers; nil keeps the provider's
    /// default.
    public var realtimeResponseDelaySeconds: Double?
    /// The minutes without speech after which live voice pauses itself; 0
    /// never pauses, nil keeps the default.
    public var realtimeIdlePauseMinutes: Int?

    package static let realtimeResponseDelaySecondsRange: ClosedRange<Double> = 0.2...10
    package static let realtimeIdlePauseMinutesRange: ClosedRange<Int> = 0...1440

    public init(
        maxTokens: Int? = nil,
        subscriptionThinkingMode: String? = nil,
        subscriptionReasoningLevels: [String]? = nil,
        structuredOutput: AgentStructuredOutputFormat? = nil,
        maxKVSize: Int? = nil,
        temperature: Double? = nil,
        topP: Double? = nil,
        topK: Int? = nil,
        minP: Double? = nil,
        repetitionPenalty: Double? = nil,
        repetitionContextSize: Int? = nil,
        presencePenalty: Double? = nil,
        presenceContextSize: Int? = nil,
        frequencyPenalty: Double? = nil,
        frequencyContextSize: Int? = nil,
        prefillStepSize: Int? = nil,
        kvBits: Int? = nil,
        kvGroupSize: Int? = nil,
        quantizedKVStart: Int? = nil,
        realtimeVoice: String? = nil,
        realtimeInputTranscriptionModel: String? = nil,
        realtimeResponseDelaySeconds: Double? = nil,
        realtimeIdlePauseMinutes: Int? = nil
    ) {
        self.maxTokens = maxTokens
        self.subscriptionThinkingMode = subscriptionThinkingMode
        self.subscriptionReasoningLevels = subscriptionReasoningLevels
        self.structuredOutput = structuredOutput?.nilIfEmpty
        self.maxKVSize = maxKVSize
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.minP = minP
        self.repetitionPenalty = repetitionPenalty
        self.repetitionContextSize = repetitionContextSize
        self.presencePenalty = presencePenalty
        self.presenceContextSize = presenceContextSize
        self.frequencyPenalty = frequencyPenalty
        self.frequencyContextSize = frequencyContextSize
        self.prefillStepSize = prefillStepSize
        self.kvBits = kvBits
        self.kvGroupSize = kvGroupSize
        self.quantizedKVStart = quantizedKVStart
        self.realtimeVoice = realtimeVoice
        self.realtimeInputTranscriptionModel = realtimeInputTranscriptionModel
        self.realtimeResponseDelaySeconds = realtimeResponseDelaySeconds
        self.realtimeIdlePauseMinutes = realtimeIdlePauseMinutes
    }

    public var isEmpty: Bool {
        maxTokens == nil
            && subscriptionThinkingMode == nil
            && subscriptionReasoningLevels == nil
            && structuredOutput?.nilIfEmpty == nil
            && maxKVSize == nil
            && temperature == nil
            && topP == nil
            && topK == nil
            && minP == nil
            && repetitionPenalty == nil
            && repetitionContextSize == nil
            && presencePenalty == nil
            && presenceContextSize == nil
            && frequencyPenalty == nil
            && frequencyContextSize == nil
            && prefillStepSize == nil
            && kvBits == nil
            && kvGroupSize == nil
            && quantizedKVStart == nil
            && realtimeVoice == nil
            && realtimeInputTranscriptionModel == nil
            && realtimeResponseDelaySeconds == nil
            && realtimeIdlePauseMinutes == nil
    }

    public var nilIfEmpty: AgentGenerationParameterOverrides? {
        isEmpty ? nil : self
    }

    public func normalized() -> Self {
        Self(
            maxTokens: maxTokens.map { min(max($0, 1), 1_048_576) },
            subscriptionThinkingMode: subscriptionThinkingMode,
            subscriptionReasoningLevels: subscriptionReasoningLevels,
            structuredOutput: structuredOutput?.normalized().nilIfEmpty,
            maxKVSize: maxKVSize.map { min(max($0, 1), 1_048_576) },
            temperature: temperature.map { min(max($0, 0), 2) },
            topP: topP.map { min(max($0, 0.01), 1) },
            topK: topK.map { min(max($0, 0), 10_000) },
            minP: minP.map { min(max($0, 0), 1) },
            repetitionPenalty: repetitionPenalty.map { min(max($0, 0), 3) },
            repetitionContextSize: repetitionContextSize.map { min(max($0, 0), 8192) },
            presencePenalty: presencePenalty.map { min(max($0, -2), 2) },
            presenceContextSize: presenceContextSize.map { min(max($0, 0), 8192) },
            frequencyPenalty: frequencyPenalty.map { min(max($0, -2), 2) },
            frequencyContextSize: frequencyContextSize.map { min(max($0, 0), 8192) },
            prefillStepSize: prefillStepSize.map { min(max($0, 1), 8192) },
            kvBits: kvBits.map { min(max($0, 2), 8) },
            kvGroupSize: kvGroupSize.map { min(max($0, 1), 256) },
            quantizedKVStart: quantizedKVStart.map { min(max($0, 0), 262_144) },
            realtimeVoice: realtimeVoice?.nilIfBlank,
            realtimeInputTranscriptionModel: realtimeInputTranscriptionModel?.nilIfBlank,
            realtimeResponseDelaySeconds: realtimeResponseDelaySeconds.map {
                min(
                    max($0, Self.realtimeResponseDelaySecondsRange.lowerBound),
                    Self.realtimeResponseDelaySecondsRange.upperBound
                )
            },
            realtimeIdlePauseMinutes: realtimeIdlePauseMinutes.map {
                min(
                    max($0, Self.realtimeIdlePauseMinutesRange.lowerBound),
                    Self.realtimeIdlePauseMinutesRange.upperBound
                )
            }
        )
    }
}
