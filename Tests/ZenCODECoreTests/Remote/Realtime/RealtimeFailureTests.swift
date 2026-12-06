//
//  RealtimeFailureTests.swift
//  ZenCODE
//
//  The closed failure vocabulary of a live connection: HTTP and transport
//  mappings, messages that never carry provider text, URLs, or keys, the
//  recoverable-drop classification, and the wire JSON helpers shared by the
//  dialects.
//

import Foundation
import Testing
import ZenCODERuntime

@Suite("Realtime failure")
struct RealtimeFailureTests {
    // MARK: - HTTP mapping

    struct HTTPCase: CustomTestStringConvertible, Sendable {
        let status: Int
        let cause: RealtimeFailure.Cause

        var testDescription: String { "HTTP \(status)" }
    }

    static let httpCases: [HTTPCase] = [
        HTTPCase(status: 401, cause: .authRejected),
        HTTPCase(status: 403, cause: .accessDenied),
        HTTPCase(status: 404, cause: .modelUnavailable),
        HTTPCase(status: 429, cause: .rateLimited),
        HTTPCase(status: 500, cause: .serverError),
        HTTPCase(status: 502, cause: .serverError),
        HTTPCase(status: 599, cause: .serverError),
        HTTPCase(status: 400, cause: .httpRejected),
        HTTPCase(status: 402, cause: .httpRejected),
        HTTPCase(status: 426, cause: .httpRejected),
        HTTPCase(status: 301, cause: .httpRejected),
        HTTPCase(status: 600, cause: .httpRejected)
    ]

    @Test("an HTTP status maps to its cause and is kept as evidence", arguments: httpCases)
    func httpMapping(_ httpCase: HTTPCase) {
        let failure = RealtimeFailure.httpFailure(status: httpCase.status)

        #expect(failure.cause == httpCase.cause)
        #expect(failure.httpStatus == httpCase.status)
        #expect(failure.closeCode == nil)
        #expect(failure.providerCode == nil)
        #expect(failure.providerStatus == nil)
        #expect(failure.providerName == nil)
    }

    // MARK: - Transport mapping

    @Test("a realtime failure stays as it is")
    func realtimeFailurePassesThrough() {
        let failure = RealtimeFailure(
            .quota,
            providerCode: 429,
            providerStatus: "RESOURCE_EXHAUSTED",
            providerName: "Gemini"
        )

        #expect(RealtimeFailure.transportFailure(failure) == failure)
    }

    @Test("transport timeouts and closes map to their causes")
    func transportTimeoutAndClose() {
        #expect(RealtimeFailure.transportFailure(RemoteTransportError.timeout).cause == .timeout)
        #expect(RealtimeFailure.transportFailure(RemoteTransportError.closed).cause == .webSocketClosed)
    }

    @Test("a rejected upgrade keeps only its HTTP status, never its body")
    func upgradeRejectedDropsBody() {
        let body = #"{"error":"Incorrect API key sk-live-SECRET at wss://api.example.test/v1/realtime"}"#

        let rejected = RealtimeFailure.transportFailure(
            RemoteTransportError.upgradeRejected(status: 401, body: body)
        )
        #expect(rejected.cause == .authRejected)
        #expect(rejected.httpStatus == 401)
        #expect(rejected.providerStatus == nil)
        #expect(rejected.providerCode == nil)

        let teapot = RealtimeFailure.transportFailure(
            RemoteTransportError.upgradeRejected(status: 418, body: body)
        )
        #expect(teapot.cause == .httpRejected)
        #expect(teapot.httpStatus == 418)

        for failure in [rejected.attributed(to: "OpenAI"), teapot.attributed(to: "OpenAI")] {
            let description = failure.errorDescription ?? ""
            #expect(!description.contains("SECRET"))
            #expect(!description.contains("Incorrect"))
            #expect(!description.contains("wss://"))
            #expect(!"\(failure)".contains("SECRET"))
        }
    }

    @Test("connection, TLS, protocol and shutdown errors map to the network cause")
    func transportNetworkErrors() {
        let errors: [RemoteTransportError] = [
            .connectionFailure("connect to wss://api.example.test/v1?key=SECRET failed"),
            .tlsFailure("certificate for api.example.test"),
            .protocolViolation("unexpected opcode"),
            .shutdown
        ]
        for error in errors {
            let failure = RealtimeFailure.transportFailure(error)
            #expect(failure.cause == .network, "\(error)")
            #expect(failure.httpStatus == nil)
            #expect(!(failure.errorDescription ?? "").contains("SECRET"))
        }
    }

    @Test("other errors map to the unknown cause")
    func transportOtherErrors() {
        struct UnrelatedError: Error {}
        let errors: [any Error] = [
            RemoteTransportError.invalidURL("x"),
            RemoteTransportError.unsupportedScheme("ftp"),
            RemoteTransportError.invalidHTTPMethod("X"),
            RemoteTransportError.invalidHeader("h"),
            RemoteTransportError.invalidWebSocketFrameSize(0),
            RemoteTransportError.bodyAlreadyConsumed,
            RemoteTransportError.concurrentBodyRead,
            RemoteTransportError.concurrentWebSocketReceive,
            UnrelatedError(),
            CancellationError()
        ]
        for error in errors {
            #expect(RealtimeFailure.transportFailure(error).cause == .unknown, "\(error)")
        }
    }

    @Test("a close code is kept as evidence")
    func webSocketClosedCode() {
        let withCode = RealtimeFailure.webSocketClosed(code: 1011)
        #expect(withCode.cause == .webSocketClosed)
        #expect(withCode.closeCode == 1011)
        #expect(withCode.httpStatus == nil)

        let withoutCode = RealtimeFailure.webSocketClosed(code: nil)
        #expect(withoutCode.cause == .webSocketClosed)
        #expect(withoutCode.closeCode == nil)
    }

    // MARK: - Messages

    @Test("every cause has a message naming the provider and carrying no URL or key")
    func messagesNameTheProvider() {
        let forbidden = ["://", "http", "www.", ".com", "sk-", "AIza", "Bearer", "SECRET", "RESOURCE_EXHAUSTED"]
        var seen = Set<String>()

        for cause in RealtimeFailure.Cause.allCases {
            let failure = RealtimeFailure(
                cause,
                closeCode: 1008,
                providerCode: 429,
                providerStatus: "RESOURCE_EXHAUSTED",
                providerName: "Acme"
            )
            let message = failure.errorDescription ?? ""

            #expect(message.contains("Acme"), "\(cause)")
            #expect(!message.isEmpty, "\(cause)")
            #expect(message.hasSuffix("."), "\(cause)")
            for fragment in forbidden {
                #expect(!message.contains(fragment), "\(cause): \(fragment)")
            }
            #expect(seen.insert(message).inserted, "\(cause) repeats a message")
            #expect(failure.localizedDescription == message)
        }
    }

    @Test("without an attribution the message names the generic provider")
    func messagesWithoutProviderName() {
        for cause in RealtimeFailure.Cause.allCases {
            let message = RealtimeFailure(cause).errorDescription ?? ""

            #expect(message.contains("The live model provider"), "\(cause)")
        }
    }

    @Test("the message of a rejected key tells how to update it")
    func authRejectedMessage() {
        let failure = RealtimeFailure(.authRejected, httpStatus: 401).attributed(to: "OpenAI")

        #expect(failure.errorDescription == "OpenAI rejected the API key. Update it with zen --setup.")
    }

    @Test("a rejected connection may include the numeric HTTP status")
    func httpRejectedMessage() {
        let withStatus = RealtimeFailure.httpFailure(status: 418).attributed(to: "xAI")
        #expect(withStatus.errorDescription == "xAI rejected the connection (HTTP 418).")

        let withoutStatus = RealtimeFailure(.httpRejected, providerName: "xAI")
        #expect(withoutStatus.errorDescription == "xAI rejected the connection.")
    }

    @Test("attribution copies the failure with the provider name")
    func attribution() {
        let original = RealtimeFailure(
            .quota,
            httpStatus: 429,
            closeCode: 1008,
            providerCode: 8,
            providerStatus: "RESOURCE_EXHAUSTED"
        )

        let attributed = original.attributed(to: "  Gemini ")

        #expect(attributed.providerName == "Gemini")
        #expect(attributed.cause == .quota)
        #expect(attributed.httpStatus == 429)
        #expect(attributed.closeCode == 1008)
        #expect(attributed.providerCode == 8)
        #expect(attributed.providerStatus == "RESOURCE_EXHAUSTED")
        #expect(original.providerName == nil)
        #expect(attributed != original)
        #expect(attributed.attributed(to: "Gemini") == attributed)
        #expect(attributed.attributed(to: "  ").providerName == nil)
    }

    @Test("the cause identifiers are stable")
    func causeIdentifiers() {
        #expect(RealtimeFailure.Cause.allCases.count == 17)
        #expect(RealtimeFailure.Cause.rateLimited.rawValue == "rate_limited")
        #expect(RealtimeFailure.Cause.authRejected.rawValue == "auth_rejected")
        #expect(RealtimeFailure.Cause.accessDenied.rawValue == "access_denied")
        #expect(RealtimeFailure.Cause.modelUnavailable.rawValue == "model_unavailable")
        #expect(RealtimeFailure.Cause.serverError.rawValue == "server_error")
        #expect(RealtimeFailure.Cause.httpRejected.rawValue == "http_rejected")
        #expect(RealtimeFailure.Cause.providerError.rawValue == "provider_error")
        #expect(RealtimeFailure.Cause.sessionExpired.rawValue == "session_expired")
        #expect(RealtimeFailure.Cause.webSocketClosed.rawValue == "websocket_closed")
        #expect(RealtimeFailure.Cause.invalidEvent.rawValue == "invalid_event")
    }

    // MARK: - Recoverable drops

    @Test("only network drops are recoverable")
    func recoverableDrops() {
        let recoverable: Set<RealtimeFailure.Cause> = [
            .network, .timeout, .sessionExpired, .webSocketClosed, .disconnected
        ]
        for cause in RealtimeFailure.Cause.allCases {
            #expect(RealtimeFailure(cause).isRecoverableDrop == recoverable.contains(cause), "\(cause)")
        }
    }

    // MARK: - Wire JSON

    @Test("encoding sorts the keys and leaves the slashes unescaped")
    func wireJSONEncode() throws {
        let text = try RealtimeWireJSON.encode([
            "url": "https://example.test/a/b",
            "b": [2, 1],
            "a": ["z": true, "y": NSNull(), "x": 1.5]
        ])

        #expect(text == #"{"a":{"x":1.5,"y":null,"z":true},"b":[2,1],"url":"https://example.test/a/b"}"#)
    }

    @Test("encoding an object that is not JSON fails")
    func wireJSONEncodeInvalid() {
        #expect(throws: RealtimeFailure.self) {
            try RealtimeWireJSON.encode(["value": Double.nan])
        }
        #expect(throws: RealtimeFailure.self) {
            try RealtimeWireJSON.encode(["value": Date()])
        }
    }

    @Test("decoding returns the JSON object")
    func wireJSONDecode() throws {
        let object = try RealtimeWireJSON.decodeObject(#"{"type":"session.created","n":3,"nested":{"ok":true}}"#)

        #expect(object["type"] as? String == "session.created")
        #expect(object["n"] as? Int == 3)
        #expect((object["nested"] as? [String: Any])?["ok"] as? Bool == true)
    }

    @Test("decoding anything but a JSON object is an invalid event", arguments: [
        "", "   ", "not json", "{", "[1,2]", "\"text\"", "42", "null"
    ])
    func wireJSONDecodeInvalid(_ text: String) {
        do {
            _ = try RealtimeWireJSON.decodeObject(text)
            Issue.record("Expected an invalid event for \(text.debugDescription).")
        } catch let failure as RealtimeFailure {
            #expect(failure.cause == .invalidEvent)
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }

    @Test("a tool output that is JSON is sent as the parsed value")
    func toolOutputJSON() throws {
        let object = RealtimeWireJSON.toolOutputValue(#"{"count":2,"items":["a","b"],"ok":true}"#)
        let dictionary = try #require(object as? [String: Any])
        #expect(dictionary["count"] as? Int == 2)
        #expect(dictionary["items"] as? [String] == ["a", "b"])
        #expect(dictionary["ok"] as? Bool == true)

        let array = RealtimeWireJSON.toolOutputValue("[1, 2, 3]")
        #expect((array as? [Int]) == [1, 2, 3])

        let encoded = try RealtimeWireJSON.encode(["output": object])
        #expect(encoded == #"{"output":{"count":2,"items":["a","b"],"ok":true}}"#)
    }

    @Test("a long JSON tool output is cut to 16,000 characters of text")
    func toolOutputLongJSON() throws {
        let text = String(repeating: "x", count: 20_000)
        let output = #"{"text":"\#(text)"}"#
        let value = RealtimeWireJSON.toolOutputValue(output)

        let cut = try #require(value as? String)
        #expect(cut.count == RealtimeWireJSON.maximumToolOutputCharacters)
        #expect(cut == String(output.prefix(RealtimeWireJSON.maximumToolOutputCharacters)))
    }

    @Test("a tool output that is not JSON is sent as text")
    func toolOutputText() throws {
        let plain = RealtimeWireJSON.toolOutputValue("Done: 3 files changed")
        #expect(plain as? String == "Done: 3 files changed")

        let empty = RealtimeWireJSON.toolOutputValue("")
        #expect(empty as? String == "")

        let broken = RealtimeWireJSON.toolOutputValue(#"{"count": "#)
        #expect(broken as? String == #"{"count": "#)
    }

    @Test("a tool output that is not JSON is cut to 16,000 characters")
    func toolOutputTruncation() throws {
        let long = String(repeating: "é", count: 20_000)

        let value = try #require(RealtimeWireJSON.toolOutputValue(long) as? String)

        #expect(RealtimeWireJSON.maximumToolOutputCharacters == 16_000)
        #expect(value.count == 16_000)
        #expect(value == String(repeating: "é", count: 16_000))

        let exact = String(repeating: "a", count: 16_000)
        #expect(RealtimeWireJSON.toolOutputValue(exact) as? String == exact)
    }
}
