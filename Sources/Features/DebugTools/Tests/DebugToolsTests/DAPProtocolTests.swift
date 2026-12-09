import Foundation
import Testing
import ToolCore
@testable import DebugTools

@Suite
struct DAPFramingTests {
    @Test
    func encodesContentLengthOfTheUTF8Body() throws {
        let frame = try DAPFraming.encode(.object(["text": .string("è")]))
        let text = String(decoding: frame, as: UTF8.self)
        let body = #"{"text":"è"}"#
        #expect(text == "Content-Length: \(body.utf8.count)\r\n\r\n\(body)")
    }

    @Test
    func parsesFramesSplitAcrossChunksAndSeveralFramesInOneChunk() throws {
        let first = try DAPFraming.encode(Fixture.json(#"{"seq":1,"type":"event","event":"initialized"}"#))
        let second = try DAPFraming.encode(Fixture.json(#"{"seq":2,"type":"event","event":"stopped","body":{"reason":"step"}}"#))
        var parser = DAPFraming.Parser()
        var messages: [JSONValue] = []
        let stream = first + second
        // Byte by byte: headers and bodies are cut at every possible position.
        for byte in stream { messages += try parser.append(Data([byte])) }
        #expect(messages.count == 2)
        #expect(messages[1]["body"]?["reason"]?.stringValue == "step")

        var whole = DAPFraming.Parser()
        #expect(try whole.append(stream + first).count == 3)
    }

    @Test
    func acceptsCaseInsensitiveHeadersAndExtraHeaders() throws {
        let body = #"{"type":"event","event":"x"}"#
        var parser = DAPFraming.Parser()
        let frame = Data("Content-Type: application/json\r\ncontent-length:  \(body.utf8.count)\r\n\r\n\(body)".utf8)
        #expect(try parser.append(frame).count == 1)
    }

    @Test
    func rejectsAHeaderWithoutContentLengthAndOversizedFrames() {
        var parser = DAPFraming.Parser()
        #expect(throws: DAPFraming.FramingError.missingContentLength) {
            _ = try parser.append(Data("X-Other: 1\r\n\r\n{}".utf8))
        }
        var large = DAPFraming.Parser()
        #expect(throws: DAPFraming.FramingError.frameTooLarge(DAPFraming.maximumFrameBytes + 1)) {
            _ = try large.append(Data("Content-Length: \(DAPFraming.maximumFrameBytes + 1)\r\n\r\n".utf8))
        }
    }

    @Test
    func skipsAMalformedBodyAndKeepsTheStreamInSync() throws {
        var parser = DAPFraming.Parser()
        let good = try DAPFraming.encode(Fixture.json(#"{"type":"event","event":"ok"}"#))
        let messages = try parser.append(Data("Content-Length: 5\r\n\r\n{oops".utf8) + good)
        #expect(messages.count == 1)
        #expect(messages[0]["event"]?.stringValue == "ok")
    }

    @Test
    func parsesRequestsResponsesAndEvents() {
        #expect(DAPMessage(Fixture.json(#"{"seq":4,"type":"request","command":"runInTerminal","arguments":{"a":1}}"#))
            == .request(seq: 4, command: "runInTerminal", arguments: Fixture.json(#"{"a":1}"#)))
        #expect(DAPMessage(Fixture.json(#"{"seq":5,"type":"response","request_seq":2,"success":true,"command":"threads","body":{}}"#))
            == .response(requestSeq: 2, success: true, command: "threads", message: nil, body: .object([:])))
        #expect(DAPMessage(Fixture.json(#"{"seq":6,"type":"event","event":"exited","body":{"exitCode":3}}"#))
            == .event(name: "exited", body: Fixture.json(#"{"exitCode":3}"#)))
        #expect(DAPMessage(Fixture.json(#"{"seq":7,"type":"other"}"#)) == nil)
        #expect(DAPMessage(Fixture.json(#"{"seq":7,"type":"response"}"#)) == nil)
    }

    @Test
    func errorTextPrefersTheFormattedBodyError() {
        let body = Fixture.json(#"{"error":{"id":1,"format":"no symbol {name} in {scope}","variables":{"name":"x","scope":"main"}}}"#)
        #expect(DAPMessage.errorText(message: "failed", body: body) == "no symbol x in main")
        #expect(DAPMessage.errorText(message: "cancelled", body: nil) == "cancelled")
        #expect(DAPMessage.errorText(message: nil, body: nil) == "unknown error")
    }
}

@Suite
struct DAPConnectionTests {
    private func connect(_ adapter: FakeAdapter) async -> (DAPConnection, EventLog) {
        let connection = DAPConnection(transport: adapter)
        let log = EventLog()
        await connection.start(onEvent: { name, _ in await log.append(name) }, onClose: { await log.append("<closed>") })
        return (connection, log)
    }

    actor EventLog {
        private(set) var names: [String] = []
        func append(_ name: String) { names.append(name) }
    }

    @Test
    func correlatesConcurrentRequestsWithTheirResponses() async throws {
        let (connection, _) = await connect(FakeAdapter())
        async let threads = connection.request("threads")
        async let evaluated = connection.request("evaluate", .object(["expression": .string("1")]))
        async let scopes = connection.request("scopes", .object(["frameId": .int(1000)]))
        let results = try await (threads, evaluated, scopes)
        #expect(results.0["threads"]?.arrayValue?.count == 2)
        #expect(results.1["result"]?.stringValue == "42")
        #expect(results.2["scopes"]?.arrayValue?.count == 2)
    }

    @Test
    func sequenceNumbersIncreaseAndEventsArriveInOrder() async throws {
        let adapter = FakeAdapter()
        let (connection, log) = await connect(adapter)
        _ = try await connection.request("initialize")
        _ = try await connection.request("continue", .object(["threadId": .int(1)]))
        #expect(await eventually { await log.names == ["initialized", "continued", "stopped"] })
        #expect(adapter.commands == ["initialize", "continue"])
    }

    @Test
    func aFailedResponseCarriesTheAdapterMessage() async {
        let (connection, _) = await connect(FakeAdapter())
        let message = await errorMessage { try await connection.request("evaluate", .object(["expression": .string("fail")])) }
        #expect(message == "Debug adapter rejected evaluate: use of undeclared identifier 'fail'")
    }

    @Test
    func aRequestTimesOutWhenTheAdapterIsSilent() async {
        final class Silent: DAPTransport, Sendable {
            let incoming = AsyncStream<Data> { _ in }
            func send(_: Data) throws {}
            func close() {}
        }
        let connection = DAPConnection(transport: Silent())
        await connection.start(onEvent: { _, _ in }, onClose: {})
        let message = await errorMessage { try await connection.request("threads", timeout: 0.1) }
        #expect(message?.contains("did not answer threads") == true)
    }

    @Test
    func closingFailsPendingRequestsAndLaterOnes() async {
        let adapter = FakeAdapter()
        let (connection, log) = await connect(adapter)
        adapter.close()
        #expect(await eventually { await log.names.contains("<closed>") })
        let message = await errorMessage { try await connection.request("threads") }
        #expect(message?.contains("connection is closed") == true)
    }

    @Test(arguments: ["runInTerminal", "startDebugging"])
    func reverseRequestsGetAWellFormedErrorResponse(command: String) async {
        let adapter = FakeAdapter()
        let (connection, _) = await connect(adapter)
        adapter.sendReverseRequest(command)
        #expect(await eventually { adapter.clientResponses.count == 1 })
        let response = adapter.clientResponses[0]
        #expect(response["type"]?.stringValue == "response")
        #expect(response["command"]?.stringValue == command)
        #expect(response["success"]?.boolValue == false)
        #expect(response["request_seq"]?.intValue != nil)
        #expect(response["body"]?["error"]?["format"]?.stringValue?.contains(command) == true)
        #expect(await connection.rejectedReverseRequests == [command])
    }
}

@Suite
struct TruncationTests {
    @Test
    func truncatesByBytesAtACharacterBoundaryAndByLines() {
        let text = String(repeating: "è", count: 100)
        let cut = DebugText.truncate(text, maxBytes: 51)
        #expect(cut.hasPrefix(String(repeating: "è", count: 25) + "\n… [truncated: 150 more bytes]"))
        let lines = (1 ... 10).map(String.init).joined(separator: "\n")
        #expect(DebugText.truncate(lines, maxBytes: 1000, maxLines: 3) == "1\n2\n3\n… [truncated: 7 more lines]")
        #expect(DebugText.truncate("short", maxBytes: 100) == "short")
    }

    @Test
    func outputBufferPagesByOffsetAndBudget() {
        var buffer = OutputBuffer(capacity: 1000)
        buffer.append(category: "stdout", text: "one\ntwo\n")
        buffer.append(category: "stderr", text: "oops\n")
        buffer.append(category: "stdout", text: "three\n")
        let all = buffer.read(from: 0, maxBytes: 1000, maxLines: 100)
        #expect(all.text == "[stdout]\none\ntwo\n[stderr]\noops\n[stdout]\nthree\n")
        #expect(all.nextOffset == buffer.endOffset)

        let firstLine = buffer.read(from: 0, maxBytes: 1000, maxLines: 1)
        #expect(firstLine.text == "[stdout]\none\n")
        #expect(firstLine.nextOffset == 4)
        let rest = buffer.read(from: firstLine.nextOffset, maxBytes: 6, maxLines: 100)
        #expect(rest.text == "[stdout]\ntwo\n[stderr]\noo")
        #expect(rest.nextOffset == 10)

        let onlyErrors = buffer.read(from: 0, categories: ["stderr"], maxBytes: 1000, maxLines: 100)
        #expect(onlyErrors.text == "[stderr]\noops\n")
        #expect(onlyErrors.nextOffset == buffer.endOffset)
    }

    @Test
    func outputBufferDropsTheOldestOutputAndReportsIt() {
        var buffer = OutputBuffer(capacity: 20)
        for index in 0 ..< 10 { buffer.append(category: "stdout", text: "line \(index)\n") }
        #expect(buffer.firstAvailableOffset > 0)
        let slice = buffer.read(from: 0, maxBytes: 1000, maxLines: 100)
        #expect(slice.skippedDropped)
        #expect(slice.text.hasSuffix("line 9\n"))
        #expect(slice.text.utf8.count <= 20 + "[stdout]\n".utf8.count)
        #expect(slice.endOffset == 70)

        var huge = OutputBuffer(capacity: 8)
        huge.append(category: "stdout", text: String(repeating: "x", count: 100))
        #expect(huge.read(from: 0, maxBytes: 1000, maxLines: 10).text == "[stdout]\nxxxxxxxx")
    }
}
