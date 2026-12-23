import FeatureKit
import Foundation
import Synchronization
import Testing

/// Drives the setup page without a socket: `submit` parses raw bytes like a
/// real transport and waits for the answer.
private final class InMemoryTransport: FeatureSetupTransport {
    private let handler = Mutex<(any FeatureSetupRequestHandler)?>(nil)
    let isStopped = Mutex(false)

    func start(handler: any FeatureSetupRequestHandler) async throws -> UInt16 {
        self.handler.withLock { $0 = handler }
        return 4242
    }

    func stop() {
        isStopped.withLock { $0 = true }
    }

    func send(_ raw: String) async throws -> FeatureSetupHTTP.Response {
        let handler = try #require(handler.withLock { $0 })
        var reader = FeatureSetupHTTP.RequestReader()
        guard case let .request(request) = reader.append(Data(raw.utf8)) else {
            Issue.record("incomplete request")
            return handler.requestTooLarge
        }
        return await withCheckedContinuation { continuation in
            handler.handle(request) { continuation.resume(returning: $0) }
        }
    }

    func post(_ body: String, headers: [String] = ["Host: 127.0.0.1:4242", "Origin: http://127.0.0.1:4242"]) async throws
        -> FeatureSetupHTTP.Response {
        try await send((["POST / HTTP/1.1"] + headers + ["Content-Length: \(body.utf8.count)", "", body]).joined(separator: "\r\n"))
    }
}

private struct SetupError: Error, Equatable {
    let failure: FeatureSetupFailure
}

@Suite
struct FeatureSetupServerTests {
    private let transport = InMemoryTransport()

    /// The form page is just the token and the error, so a test can read both.
    private func server(transport: (any FeatureSetupTransport)? = nil) -> FeatureSetupServer<String> {
        FeatureSetupServer(
            form: FeatureSetupForm(
                form: { error, _, token in "\(token)|\(error ?? "")" },
                success: { "welcome \($0)" },
                notFound: "not found",
                foreignSubmissionMessage: "foreign",
                busyMessage: "busy",
                failure: { SetupError(failure: $0) },
                validate: { fields in
                    fields["token"] == "good token"
                        ? .success("me")
                        : .failure(FeatureSetupValidationError(message: "refused"))
                }
            ),
            transport: transport ?? self.transport
        )
    }

    private func formToken() async throws -> String {
        let page = try await transport.send("GET / HTTP/1.1\r\nHost: localhost:4242\r\n\r\n")
        #expect(page.statusCode == 200)
        return String(page.html.prefix { $0 != "|" })
    }

    private func run(timeout: TimeInterval = 30, _ browse: @escaping @Sendable () async throws -> Void) async throws -> String {
        let (opened, continuation) = AsyncStream.makeStream(of: URL.self)
        async let accepted = server().run(timeout: timeout) { continuation.yield($0) }
        for await url in opened {
            #expect(url.absoluteString == "http://127.0.0.1:4242/")
            break
        }
        try await browse()
        return try await accepted
    }

    @Test
    func onlyTheOwnPageOfALoopbackBrowserCanSubmit() async throws {
        let accepted = try await run { [self] in
            let token = try await formToken()
            let form = "state=\(token)&token=good+token"
            let foreignOrigin = try await transport.post(form, headers: ["Host: 127.0.0.1:4242", "Origin: https://evil.example"])
            #expect(foreignOrigin.statusCode == 403 && foreignOrigin.html.hasSuffix("|foreign"))
            let opaqueOrigin = try await transport.post(form, headers: ["Host: 127.0.0.1:4242", "Origin: null"])
            #expect(opaqueOrigin.statusCode == 403)
            let wrongToken = try await transport.post("state=wrong&token=good+token")
            #expect(wrongToken.statusCode == 403)
            let rebound = try await transport.post(form, headers: ["Host: evil.example"])
            #expect(rebound == .init(statusCode: 403, html: "not found"))
            #expect(try await transport.send("GET /other HTTP/1.1\r\n\r\n").statusCode == 404)
            #expect(try await transport.send("PUT / HTTP/1.1\r\n\r\n").statusCode == 405)
            #expect(try await transport.post(form) == .init(statusCode: 200, html: "welcome me"))
        }
        #expect(accepted == "me")
        #expect(transport.isStopped.withLock { $0 })
    }

    @Test
    func aRefusedSubmissionPermitsAnother() async throws {
        let accepted = try await run { [self] in
            let token = try await formToken()
            let refused = try await transport.post("state=\(token)&token=bad")
            #expect(refused.statusCode == 200 && refused.html.hasSuffix("|refused"))
            _ = try await transport.post("state=\(token)&token=good%20token")
        }
        #expect(accepted == "me")
    }

    @Test
    func timeoutReportsTheFeatureErrorAndClosesTheForm() async throws {
        await #expect(throws: SetupError(failure: .timedOut)) {
            _ = try await run(timeout: 1) {}
        }
        #expect(transport.isStopped.withLock { $0 })
        let token = try await formToken()
        #expect(try await transport.post("state=\(token)&token=good+token").statusCode == 409)
    }

    @Test
    func requestsAreBoundedAndResponsesAreNeverCached() {
        var reader = FeatureSetupHTTP.RequestReader()
        guard case .incomplete = reader.append(Data("POST / HTTP/1.1\r\nContent-Length: 5\r\n\r\nab".utf8)) else {
            Issue.record("a partial body is incomplete")
            return
        }
        guard case .tooLarge = reader.append(Data(count: FeatureSetupHTTP.maximumRequestSize)) else {
            Issue.record("the size limit applies before parsing")
            return
        }
        let message = String(decoding: FeatureSetupHTTP.Response(statusCode: 200, html: "\u{E8}").serialized(), as: UTF8.self)
        let lines = message.components(separatedBy: "\r\n")
        #expect(lines.first == "HTTP/1.1 200 OK" && lines.last == "\u{E8}")
        #expect(lines.contains("Content-Length: 2") && lines.contains("Cache-Control: no-store"))
    }

    #if os(macOS)
    @Test
    func theNetworkTransportServesTheFormOnLoopback() async throws {
        let (opened, continuation) = AsyncStream.makeStream(of: URL.self)
        async let accepted = server(transport: FeatureSetupNetworkTransport()).run(timeout: 30) { continuation.yield($0) }
        var pages = opened.makeAsyncIterator()
        let url = try #require(await pages.next())
        #expect(url.host() == "127.0.0.1")
        let session = URLSession(configuration: .ephemeral)
        let page = String(decoding: try await session.data(from: url).0, as: UTF8.self)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("state=\(page.prefix { $0 != "|" })&token=good+token".utf8)
        // The answer arrives although accepting the submission stops the server.
        #expect(String(decoding: try await session.data(for: request).0, as: UTF8.self) == "welcome me")
        #expect(try await accepted == "me")
    }
    #endif

    @Test
    func privateFilesAreOwnerOnlyAndReplacedWithoutLeftovers() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("secrets/token")
        for secret in ["first", "second"] {
            try FeaturePrivateFile.replace(url, with: Data(secret.utf8))
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == "second")
        func permissions(_ url: URL) throws -> Int? {
            (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        }
        #expect(try permissions(url) == 0o600)
        #expect(try permissions(url.deletingLastPathComponent()) == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["token"])
        #expect(try FeaturePrivateFile.remove(url))
        #expect(try !FeaturePrivateFile.remove(url))
    }
}
