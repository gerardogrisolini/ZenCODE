//
//  DS4GenerationBridge.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Synchronization

/// Per-client bookkeeping of the DS4 path.
struct DS4ClientState: Sendable {
    /// Sessions this client synced into the engine (released by
    /// `closeSession` and `shutdown`).
    var engineSessionIDs: Set<String> = []
    /// Compaction reserve (`agent_compact_reserve_tokens`) per engine identity.
    var reserveTokensByIdentity: [String: Int] = [:]
    /// Hints-note state of the sessions whose context was restored with the
    /// notes of an earlier run (``DS4HintsState``). Runtime only.
    var hintsBySessionID: [String: DS4HintsState] = [:]
}

/// Everything a round needs once its prompt is final.
struct DS4PreparedRound: Sendable {
    let sessionID: String
    /// The tokenized prompt: counted for the policy and synced as is. Release
    /// it when the sync ends.
    let transcript: DS4PreparedTranscript
    let promptTokens: Int
    let maxTokens: Int
    let syntax: DS4ToolSyntax
    let thinkMode: Int32
    let sampling: DS4SamplingParameters
    let parameterTypes: [String: [String: DS4ToolParameterKind]]
    let contextSize: Int
    /// `DS4EngineInfo.tokenIdentity` of the engine that prepared the round:
    /// stored with the token ids the round generates.
    let tokenIdentity: String
    /// Resolves parsed tool calls to their descriptor title and presentation,
    /// like every other provider.
    let toolCatalog: RemoteToolWireCatalog
}

/// Bridges the synchronous `onText` callback (engine thread) to the async
/// event stream: the parser lives behind a `Mutex`, every delta is yielded in
/// order and the parser state decides the emit flags of each token. The live
/// tool-call preview of each call follows the deltas of that call.
final class DS4GenerationBridge: Sendable {
    private struct State {
        var parser: DS4GeneratedOutputParser
        var firstTextAt: Date?
        /// A `toolStarted` preview was yielded and its block's `ended` was not.
        var previewOpen = false
    }

    private let state: Mutex<State>
    private let continuation: AsyncStream<DirectAgentEvent>.Continuation

    init(parser: DS4GeneratedOutputParser, continuation: AsyncStream<DirectAgentEvent>.Continuation) {
        self.state = Mutex(State(parser: parser))
        self.continuation = continuation
    }

    /// `onText`: one call per committed token.
    func consume(_ text: String) -> DS4EmitDecision {
        state.withLock { state in
            if state.firstTextAt == nil {
                state.firstTextAt = Date()
            }
            for delta in state.parser.consume(text) {
                continuation.yield(Self.event(for: delta))
            }
            yieldToolCallPreviews(&state)
            if state.parser.shouldStopGeneration {
                return .stop
            }
            return state.parser.wantsGreedySampling ? .greedy : []
        }
    }

    /// Finishes the parser and yields the deltas it held back. `endOfTurn`:
    /// the generation ended on the model's stop token
    /// (`DS4GeneratedOutputParser.finish(endOfTurn:)`).
    func finish(endOfTurn: Bool) -> DS4ParsedOutput {
        state.withLock { state in
            let output = state.parser.finish(endOfTurn: endOfTurn)
            for delta in output.finalDeltas {
                continuation.yield(Self.event(for: delta))
            }
            yieldToolCallPreviews(&state)
            return output
        }
    }

    /// Closes a tool-call preview the generation left open: it failed or was
    /// cancelled after a `toolStarted` and before the block's `ended`.
    func endOpenToolCallPreview() {
        state.withLock { state in
            guard state.previewOpen else {
                return
            }
            state.previewOpen = false
            continuation.yield(.toolCallPreview(.ended))
        }
    }

    private func yieldToolCallPreviews(_ state: inout State) {
        for preview in state.parser.drainToolCallPreviews() {
            switch preview {
            case .toolStarted:
                state.previewOpen = true
            case .ended:
                state.previewOpen = false
            case .callBegan, .parameterStarted, .parameterText, .parameterEnded:
                break
            }
            continuation.yield(.toolCallPreview(preview))
        }
    }

    var firstTextAt: Date? {
        state.withLock { $0.firstTextAt }
    }

    private static func event(for delta: DS4ParsedOutputDelta) -> DirectAgentEvent {
        switch delta {
        case let .visible(text):
            .content(text)
        case let .thought(text):
            .thought(text)
        }
    }
}
