//
//  DS4NativeEngineCore+Sessions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

extension DS4NativeEngineCore {
    // MARK: Sessions

    private func session(_ sessionID: String) throws -> UnsafeMutableRawPointer {
        let engine = try requireEngine()
        return try pool.acquire(
            sessionID,
            create: {
                var session: UnsafeMutableRawPointer?
                let rc = symbols.sessionCreate(engine, Int32(clamping: contextSize), &session)
                guard rc == DS4EngineABI.ok, let session else {
                    throw failure(rc < 0 ? rc : DS4EngineABI.ErrorCode.session)
                }
                return session
            },
            free: { [symbols] _, session in
                symbols.sessionFree(session)
            }
        ).handle
    }

    private func liveSession(_ sessionID: String) throws -> UnsafeMutableRawPointer {
        _ = try requireEngine()
        guard let session = pool.existingHandle(for: sessionID) else {
            throw DS4EngineError.sessionFailed(
                "DS4 session '\(sessionID)' is not live (never synced, evicted or released): sync it first"
            )
        }
        return session
    }

    func sync(
        sessionID: String,
        transcript: [DS4TranscriptOperation],
        context: DS4NativeCallbackContext
    ) throws -> DS4SyncResult {
        if context.cancelFlag.isCancelled {
            throw CancellationError()
        }
        let tokens = try makeTokens(transcript)
        defer { symbols.tokensFree(tokens) }
        return try sync(sessionID: sessionID, tokens: tokens, context: context)
    }

    /// `sync` for a transcript tokenized by `prepare`: the buffer stays owned
    /// by `buffer`.
    func sync(
        sessionID: String,
        buffer: DS4NativeTokenBuffer,
        context: DS4NativeCallbackContext
    ) throws -> DS4SyncResult {
        if context.cancelFlag.isCancelled {
            throw CancellationError()
        }
        guard let tokens = buffer.liveHandle else {
            throw DS4EngineError.invalidArgument("the prepared transcript was already released")
        }
        return try sync(sessionID: sessionID, tokens: tokens, context: context)
    }

    private func sync(
        sessionID: String,
        tokens: UnsafeMutableRawPointer,
        context: DS4NativeCallbackContext
    ) throws -> DS4SyncResult {
        let count = symbols.tokensLen(tokens)
        try check(count)
        guard Int(count) < contextSize else {
            throw DS4EngineError.contextExhausted(used: Int(count), limit: contextSize)
        }
        let session = try session(sessionID)
        var cached: Int32 = 0
        var suffix: Int32 = 0
        let rc = context.withUserData { userData in
            symbols.sessionSync(
                session, tokens, DS4NativeCallbacks.progress, DS4NativeCallbacks.cancel, userData,
                &cached, &suffix
            )
        }
        guard rc == DS4EngineABI.ok else {
            pool.unpin(sessionID)
            if rc == DS4EngineABI.syncInterrupted {
                throw CancellationError()
            }
            throw failure(rc < 0 ? rc : DS4EngineABI.ErrorCode.session)
        }
        pool.pin(sessionID)
        return DS4SyncResult(tokenCount: Int(count), cached: Int(cached), suffix: Int(suffix))
    }

    func generate(
        sessionID: String,
        maxTokens: Int,
        thinkMode: Int32,
        sampling: DS4SamplingParameters,
        context: DS4NativeCallbackContext
    ) throws -> DS4GenerateResult {
        let session = try liveSession(sessionID)
        defer { pool.unpin(sessionID) }
        // The transcript grows only by the tokens this call commits.
        let transcriptStart = max(0, symbols.sessionTranscriptLen(session))
        let rc = context.withUserData { userData in
            symbols.sessionGenerate(
                session,
                Int32(clamping: max(0, maxTokens)),
                thinkMode,
                sampling.temperature,
                sampling.topK,
                sampling.topP,
                sampling.minP,
                sampling.seed,
                DS4NativeCallbacks.emit,
                DS4NativeCallbacks.cancel,
                userData
            )
        }
        context.finishText()
        let outcome: DS4GenerateOutcome
        switch rc {
        case DS4EngineABI.GenerateOutcomeCode.stop: outcome = .stop
        case DS4EngineABI.GenerateOutcomeCode.maxTokens: outcome = .maxTokens
        case DS4EngineABI.GenerateOutcomeCode.cancelled: outcome = .cancelled
        case DS4EngineABI.GenerateOutcomeCode.callerStop: outcome = .callerStop
        default: throw failure(rc < 0 ? rc : DS4EngineABI.ErrorCode.decode)
        }
        return DS4GenerateResult(
            outcome: outcome,
            text: context.text,
            tokens: committedTokens(of: session, from: transcriptStart),
            stats: stats(of: session)
        )
    }

    /// The ids the session transcript gained since `start`
    /// (`session_transcript_append_to` into a scratch buffer, then
    /// `tokens_len` / `tokens_get`). Empty when the transcript cannot be read:
    /// the caller then replays the generated text instead of the ids.
    private func committedTokens(of session: UnsafeMutableRawPointer, from start: Int32) -> [Int32] {
        guard let scratch = symbols.tokensNew() else {
            return []
        }
        defer { symbols.tokensFree(scratch) }
        guard symbols.sessionTranscriptAppendTo(session, start, scratch) >= 0 else {
            return []
        }
        let count = symbols.tokensLen(scratch)
        guard count > 0 else {
            return []
        }
        var ids: [Int32] = []
        ids.reserveCapacity(Int(count))
        for index in 0..<count {
            let id = symbols.tokensGet(scratch, index)
            guard id >= 0 else {
                return []
            }
            ids.append(id)
        }
        return ids
    }

    private func stats(of session: UnsafeMutableRawPointer) -> DS4SessionStats {
        func value(_ id: Int32) -> Double {
            max(0, symbols.stat(session, id))
        }
        return DS4SessionStats(
            promptTokens: Int(value(DS4EngineABI.StatID.promptTokens)),
            cachedTokens: Int(value(DS4EngineABI.StatID.cachedTokens)),
            evaluatedTokens: Int(value(DS4EngineABI.StatID.evaluatedTokens)),
            generatedTokens: Int(value(DS4EngineABI.StatID.generatedTokens)),
            prefillSeconds: value(DS4EngineABI.StatID.prefillSeconds),
            generationSeconds: value(DS4EngineABI.StatID.generationSeconds),
            prefillTokensPerSecond: value(DS4EngineABI.StatID.prefillTokensPerSecond),
            generationTokensPerSecond: value(DS4EngineABI.StatID.generationTokensPerSecond),
            position: Int(value(DS4EngineABI.StatID.sessionPosition)),
            contextSize: Int(value(DS4EngineABI.StatID.sessionContext))
        )
    }

    func stats(sessionID: String) -> DS4SessionStats {
        guard isOpen, let session = pool.peekHandle(for: sessionID) else {
            return .empty
        }
        return stats(of: session)
    }

    /// Sessions alive in the pool (0 once the engine is closed).
    var liveSessionCount: Int {
        isOpen ? pool.count : 0
    }

    func saveCheckpoint(sessionID: String, to url: URL, trailer: Data?) throws -> DS4CheckpointSaveOutcome {
        let session = try liveSession(sessionID)
        let rc = url.path.withCString { path in
            guard let trailer, !trailer.isEmpty else {
                return symbols.sessionKVSave(session, path, nil, 0)
            }
            return trailer.withUnsafeBytes { bytes in
                symbols.sessionKVSave(
                    session, path, bytes.baseAddress?.assumingMemoryBound(to: CChar.self), bytes.count
                )
            }
        }
        switch rc {
        case DS4EngineABI.ok: return .saved
        case DS4EngineABI.kvSkippedVision: return .skippedVision
        default: throw failure(rc < 0 ? rc : DS4EngineABI.ErrorCode.io)
        }
    }

    func loadCheckpoint(sessionID: String, from url: URL, context: DS4NativeCallbackContext) throws -> Data? {
        if context.cancelFlag.isCancelled {
            throw CancellationError()
        }
        let session = try session(sessionID)
        let routeRC = context.withUserData { userData in
            symbols.sessionWaitDistributedRoute(
                session, DS4NativeCallbacks.progress, DS4NativeCallbacks.cancel, userData
            )
        }
        guard routeRC == DS4EngineABI.ok else {
            pool.unpin(sessionID)
            if routeRC == DS4EngineABI.syncInterrupted {
                throw CancellationError()
            }
            throw failure(routeRC < 0 ? routeRC : DS4EngineABI.ErrorCode.session)
        }
        var trailer: UnsafeMutablePointer<CChar>?
        var trailerLength = 0
        let rc = url.path.withCString { symbols.sessionKVLoad(session, $0, &trailer, &trailerLength) }
        defer { symbols.stringFree(trailer) }
        guard rc == DS4EngineABI.ok else {
            pool.unpin(sessionID)
            throw failure(rc < 0 ? rc : DS4EngineABI.ErrorCode.kvInvalid)
        }
        pool.pin(sessionID)
        return trailer.map { Data(bytes: $0, count: trailerLength) }
    }

    func releaseSession(_ sessionID: String) {
        if let session = pool.remove(sessionID) {
            symbols.sessionFree(session)
        }
    }
}
