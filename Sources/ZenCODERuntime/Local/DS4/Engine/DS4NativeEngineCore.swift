//
//  DS4NativeEngineCore.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Thread-confined state of `DS4NativeEngine`: the C engine handle, the
//  session pool and every shim call. Only ever used from the engine's
//  `DS4EngineThread` (hence `@unchecked Sendable`: it is handed to the thread,
//  never shared). C handles never leave this type.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class DS4NativeEngineCore: @unchecked Sendable {
    struct OpenResult: @unchecked Sendable {
        let core: DS4NativeEngineCore
        let info: DS4EngineInfo
        /// Last non-empty lines of the DS4 stderr captured by `engine_open`.
        let logLines: [String]
    }

    /// Lines of the open log forwarded to the status callback.
    static let forwardedLogLines = 16

    let symbols: DS4EngineSymbols
    let contextSize: Int
    private let hasVision: Bool
    private var engine: UnsafeMutableRawPointer?
    var pool: DS4SessionPool<UnsafeMutableRawPointer>

    private init(
        symbols: DS4EngineSymbols,
        engine: UnsafeMutableRawPointer,
        contextSize: Int,
        sessionCapacity: Int,
        hasVision: Bool
    ) {
        self.symbols = symbols
        self.engine = engine
        self.contextSize = contextSize
        self.hasVision = hasVision
        self.pool = DS4SessionPool(capacity: sessionCapacity)
    }

    // MARK: Open / close

    /// `zencode_ds4_engine_open` with the configuration's effective options.
    static func open(symbols: DS4EngineSymbols, configuration: DS4EngineConfiguration) throws -> OpenResult {
        var handle: UnsafeMutableRawPointer?
        let options = configuration.effectiveOptions.map(\.keyValue)
        let rc = withCStringArray(options) { values, count in
            symbols.engineOpen(values, count, &handle)
        }
        let log = cString(symbols.engineOpenLog())
        let logLines = log
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard rc == DS4EngineABI.ok, let handle else {
            var message = cString(symbols.lastError())
            if let lastLine = logLines.last, !message.contains(lastLine) {
                message += message.isEmpty ? lastLine : " (last DS4 output: \(lastLine))"
            }
            throw DS4EngineError(code: rc == DS4EngineABI.ok ? DS4EngineABI.ErrorCode.engineOpen : rc, message: message)
        }

        func value(_ function: DS4EngineABI.EngineInt32Function) throws -> Int32 {
            let result = function(handle)
            if result < 0 {
                throw DS4EngineError(code: result, message: cString(symbols.engineLastError(handle)))
            }
            return result
        }
        do {
            let info = DS4EngineInfo(
                modelName: cString(symbols.engineModelName(handle)),
                modelID: try value(symbols.engineModelID),
                routedQuantBits: try value(symbols.engineRoutedQuantBits),
                hasVision: try value(symbols.engineHasVision) != 0,
                toolSyntaxID: try value(symbols.engineToolSyntax),
                mtpDraftTokens: try value(symbols.engineMTPDraftTokens),
                contextSize: configuration.contextSize
            )
            let core = DS4NativeEngineCore(
                symbols: symbols,
                engine: handle,
                contextSize: configuration.contextSize,
                sessionCapacity: configuration.sessionCapacity,
                hasVision: info.hasVision
            )
            return OpenResult(core: core, info: info, logLines: Array(logLines.suffix(forwardedLogLines)))
        } catch {
            _ = symbols.engineClose(handle)
            throw error
        }
    }

    var isOpen: Bool {
        engine != nil
    }

    /// Frees every session, then closes the engine. Idempotent.
    func close() {
        for session in pool.removeAll() {
            symbols.sessionFree(session)
        }
        guard let engine else {
            return
        }
        // Every session was freed above, so ERR_BUSY cannot happen.
        _ = symbols.engineClose(engine)
        self.engine = nil
    }

    // MARK: Errors

    func requireEngine() throws -> UnsafeMutableRawPointer {
        guard let engine else {
            throw DS4EngineError.engineClosed
        }
        return engine
    }

    /// Error for a failed call: engine-bound message first, thread-local one as fallback.
    func failure(_ code: Int32) -> DS4EngineError {
        var message = engine.map { cString(symbols.engineLastError($0)) } ?? ""
        if message.isEmpty {
            message = cString(symbols.lastError())
        }
        return DS4EngineError(code: code, message: message)
    }

    func check(_ rc: Int32) throws {
        if rc < 0 {
            throw failure(rc)
        }
    }

    // MARK: Transcript

    /// Builds a token buffer from `transcript` (caller frees it with
    /// `tokensFree`). `afterEachOperation` runs after every operation with the
    /// buffer (token count per operation).
    func makeTokens(
        _ transcript: [DS4TranscriptOperation],
        afterEachOperation: ((UnsafeMutableRawPointer) throws -> Void)? = nil
    ) throws -> UnsafeMutableRawPointer {
        let engine = try requireEngine()
        guard let tokens = symbols.tokensNew() else {
            throw DS4EngineError.outOfMemory("cannot allocate a DS4 token buffer")
        }
        do {
            for operation in transcript {
                try append(operation, to: tokens, engine: engine)
                try afterEachOperation?(tokens)
            }
            return tokens
        } catch {
            symbols.tokensFree(tokens)
            throw error
        }
    }

    private func append(
        _ operation: DS4TranscriptOperation,
        to tokens: UnsafeMutableRawPointer,
        engine: UnsafeMutableRawPointer
    ) throws {
        switch operation {
        case .begin:
            try check(symbols.chatBegin(engine, tokens))
        case .message(let role, let content):
            try check(role.withCString { role in
                content.withCString { content in
                    symbols.chatAppendMessage(engine, tokens, role, content)
                }
            })
        case .thinkPrefix(let mode):
            try check(symbols.chatAppendThinkPrefix(engine, tokens, mode))
        case .assistantPrefix(let mode):
            try check(symbols.chatAppendAssistantPrefix(engine, tokens, mode))
        case .renderedChat(let text):
            try check(text.withCString { symbols.tokenizeRenderedChat(engine, tokens, $0) })
        case .text(let text):
            try check(text.withCString { symbols.tokenizeText(engine, tokens, $0) })
        case .endOfSequence:
            try check(symbols.tokensPushEOS(engine, tokens))
        case .tokens(let ids):
            for id in ids {
                try check(symbols.tokensPush(tokens, id))
            }
        case .multimodalMessage(let role, let textParts, let imageFiles):
            try appendMultimodal(role: role, textParts: textParts, imageFiles: imageFiles, to: tokens, engine: engine)
        }
    }

    private func appendMultimodal(
        role: String,
        textParts: [String],
        imageFiles: [URL],
        to tokens: UnsafeMutableRawPointer,
        engine: UnsafeMutableRawPointer
    ) throws {
        guard textParts.count == imageFiles.count + 1 else {
            throw DS4EngineError.invalidArgument(
                "a multimodal message needs \(imageFiles.count + 1) text parts for \(imageFiles.count) image(s), got \(textParts.count)"
            )
        }
        var embeddings: [UnsafeMutableRawPointer?] = []
        defer {
            for embedding in embeddings {
                symbols.visionEmbeddingFree(embedding)
            }
        }
        for file in imageFiles {
            guard let embedding = file.path.withCString({ symbols.engineVisionEncodeFile(engine, $0) }) else {
                let message = cString(symbols.engineLastError(engine))
                throw hasVision
                    ? DS4EngineError.vision(message.isEmpty ? "cannot encode \(file.path)" : message)
                    : DS4EngineError.unsupported(message.isEmpty ? "the model has no vision projector" : message)
            }
            embeddings.append(embedding)
        }
        let rc = role.withCString { role in
            withCStringArray(textParts) { parts, partCount in
                embeddings.withUnsafeBufferPointer { images in
                    symbols.chatAppendMultimodalMessage(
                        engine, tokens, role, parts, partCount, images.baseAddress, images.count
                    )
                }
            }
        }
        try check(rc)
    }

    func tokenCount(of transcript: [DS4TranscriptOperation]) throws -> Int {
        let tokens = try makeTokens(transcript)
        defer { symbols.tokensFree(tokens) }
        let count = symbols.tokensLen(tokens)
        try check(count)
        return Int(count)
    }

    /// Tokenizes `transcript` and keeps the buffer (with the embeddings of its
    /// images) in the returned transcript, together with the token count after
    /// each operation. The buffer is freed through `thread` when the
    /// transcript is released.
    func prepare(
        _ transcript: [DS4TranscriptOperation],
        ownerToken: UInt64,
        thread: DS4EngineThread
    ) throws -> DS4PreparedTranscript {
        var counts: [Int] = []
        counts.reserveCapacity(transcript.count)
        let symbols = symbols
        let tokens = try makeTokens(transcript) { tokens in
            let count = symbols.tokensLen(tokens)
            if count < 0 {
                throw self.failure(count)
            }
            counts.append(Int(count))
        }
        let buffer = DS4NativeTokenBuffer(
            handle: tokens,
            free: { handle in symbols.tokensFree(handle.raw) },
            submit: { job in thread.submit(job) }
        )
        return DS4PreparedTranscript(
            operations: transcript,
            tokenCount: counts.last ?? 0,
            operationTokenCounts: counts,
            ownerToken: ownerToken,
            payload: buffer
        )
    }

    func thinkMode(forContext mode: Int32, contextSize: Int) -> Int32 {
        let result = symbols.thinkModeForContext(mode, Int32(clamping: contextSize))
        return result < 0 ? mode : result
    }
}

/// Copy of a borrowed C string ("" for NULL).
fileprivate func cString(_ pointer: UnsafePointer<CChar>?) -> String {
    pointer.map { String(cString: $0) } ?? ""
}

/// Calls `body` with a C array of NUL-terminated copies of `strings`.
fileprivate func withCStringArray<Result>(
    _ strings: [String],
    _ body: (UnsafePointer<UnsafePointer<CChar>?>?, Int) throws -> Result
) rethrows -> Result {
    let copies = strings.map { strdup($0) }
    defer {
        for copy in copies {
            free(copy)
        }
    }
    let pointers = copies.map { UnsafePointer($0) }
    return try pointers.withUnsafeBufferPointer { buffer in
        try body(buffer.baseAddress, buffer.count)
    }
}
