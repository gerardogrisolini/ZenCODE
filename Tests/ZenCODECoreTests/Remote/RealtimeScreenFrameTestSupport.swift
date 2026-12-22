//
//  RealtimeScreenFrameTestSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

// MARK: - Fake socket

/// One scripted WebSocket: it records what the client sends, hands every
/// message to the server script, and delivers what the script posts. Writes
/// can be held to fill the outgoing queue of the connection.
final class FakeRealtimeSocket: RealtimeSocket {
    private struct State {
        var sent: [String] = []
        var inbox: [String] = []
        var closed = false
        var reader: CheckedContinuation<String?, Never>?
        var holdsWrites = false
        var heldWriters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())
    private let script: @Sendable (String, FakeRealtimeSocket) -> Void

    init(script: @escaping @Sendable (String, FakeRealtimeSocket) -> Void) {
        self.script = script
    }

    var sent: [String] {
        state.withLock { $0.sent }
    }

    func send(_ text: String) async throws {
        await withCheckedContinuation { continuation in
            let held = state.withLock { state in
                guard state.holdsWrites else { return false }
                state.heldWriters.append(continuation)
                return true
            }
            if !held {
                continuation.resume()
            }
        }
        let closed = state.withLock { state in
            if !state.closed {
                state.sent.append(text)
            }
            return state.closed
        }
        if closed {
            throw RealtimeFailure(.disconnected)
        }
        script(text, self)
    }

    func receive() async throws -> String? {
        await withCheckedContinuation { continuation in
            let next: String?? = state.withLock { state in
                if !state.inbox.isEmpty {
                    return .some(state.inbox.removeFirst())
                }
                if state.closed {
                    return .some(nil)
                }
                state.reader = continuation
                return .none
            }
            if let next {
                continuation.resume(returning: next)
            }
        }
    }

    func close() async {
        serverClose()
    }

    /// Delivers a server message to the client.
    func post(_ text: String) {
        let reader = state.withLock { state -> CheckedContinuation<String?, Never>? in
            guard !state.closed else { return nil }
            if let reader = state.reader {
                state.reader = nil
                return reader
            }
            state.inbox.append(text)
            return nil
        }
        reader?.resume(returning: text)
    }

    /// Ends the socket: the client reads a clean close, and held writes go on.
    func serverClose() {
        let (reader, writers) = state.withLock { state in
            state.closed = true
            let reader = state.reader
            state.reader = nil
            let writers = state.heldWriters
            state.heldWriters = []
            state.holdsWrites = false
            return (reader, writers)
        }
        reader?.resume(returning: nil)
        writers.forEach { $0.resume() }
    }

    func holdWrites() {
        state.withLock { $0.holdsWrites = true }
    }

    func releaseWrites() {
        let writers = state.withLock { state in
            state.holdsWrites = false
            let writers = state.heldWriters
            state.heldWriters = []
            return writers
        }
        writers.forEach { $0.resume() }
    }
}

// MARK: - Fake server

/// A scripted live provider: it completes the handshake, answers every
/// prompt with "ok" (or holds the answers until released), and can refuse
/// screen images like a model that takes none.
final class FakeRealtimeServer: Sendable {
    enum Kind {
        case gemini
        case openAI
    }

    private struct State {
        var sockets: [FakeRealtimeSocket] = []
        var holdsAnswers = false
        var holdsInitialSetup = false
        var heldAnswers: [FakeRealtimeSocket] = []
        var rejectsImages = false
    }

    let kind: Kind
    private let state = Mutex(State())

    init(kind: Kind) {
        self.kind = kind
    }

    var factory: RealtimeSocketFactory {
        { [weak self] in
            guard let self else { throw RealtimeFailure(.disconnected) }
            let socket = FakeRealtimeSocket { [weak self] text, socket in
                self?.answer(text, on: socket)
            }
            state.withLock { $0.sockets.append(socket) }
            if kind == .openAI {
                socket.post(#"{"type":"session.created"}"#)
            }
            return socket
        }
    }

    var sockets: [FakeRealtimeSocket] {
        state.withLock { $0.sockets }
    }

    /// The messages the client sent on the socket at `index`, decoded.
    func sent(on index: Int) -> [[String: Any]] {
        let sockets = sockets
        guard sockets.indices.contains(index) else { return [] }
        return sockets[index].sent.map(decoded)
    }

    func holdInitialSetup() {
        state.withLock { $0.holdsInitialSetup = true }
    }

    func setHoldsAnswers(_ holds: Bool) {
        state.withLock { $0.holdsAnswers = holds }
    }

    func setRejectsImages(_ rejects: Bool) {
        state.withLock { $0.rejectsImages = rejects }
    }

    func releaseAnswers() {
        let sockets = state.withLock { state in
            state.holdsAnswers = false
            let sockets = state.heldAnswers
            state.heldAnswers = []
            return sockets
        }
        sockets.forEach(answerPrompt)
    }

    private func answer(_ text: String, on socket: FakeRealtimeSocket) {
        let message = decoded(text)
        switch kind {
        case .gemini:
            if message["setup"] != nil {
                if state.withLock({ $0.holdsInitialSetup && $0.sockets.first === socket }) { return }
                socket.post(#"{"setupComplete":{}}"#)
            } else if let input = message["realtimeInput"] as? [String: Any], input["text"] != nil {
                prompted(on: socket)
            }
        case .openAI:
            switch message["type"] as? String {
            case "session.update":
                socket.post(#"{"type":"session.updated"}"#)
            case "response.create":
                prompted(on: socket)
            case "conversation.item.create"
                where message["event_id"] as? String == "zencode_screen_frame"
                && state.withLock({ $0.rejectsImages }):
                socket.post(
                    #"{"type":"error","error":{"type":"invalid_request_error","code":"invalid_value","event_id":"zencode_screen_frame"}}"#
                )
            default:
                break
            }
        }
    }

    private func prompted(on socket: FakeRealtimeSocket) {
        let held = state.withLock { state in
            guard state.holdsAnswers else { return false }
            state.heldAnswers.append(socket)
            return true
        }
        if !held {
            answerPrompt(on: socket)
        }
    }

    private func answerPrompt(on socket: FakeRealtimeSocket) {
        switch kind {
        case .gemini:
            socket.post(#"{"serverContent":{"outputTranscription":{"text":"ok"}}}"#)
            socket.post(#"{"serverContent":{"turnComplete":true}}"#)
        case .openAI:
            socket.post(#"{"type":"response.created"}"#)
            socket.post(#"{"type":"response.output_audio_transcript.delta","delta":"ok"}"#)
            socket.post(#"{"type":"response.done","response":{"status":"completed"}}"#)
        }
    }
}
