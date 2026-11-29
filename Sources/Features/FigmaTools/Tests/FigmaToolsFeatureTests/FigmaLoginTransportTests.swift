import Foundation
import Synchronization
import Testing
@testable import figma_tools_feature

@Suite
struct FigmaBrowserLauncherTests {
    private let url = URL(string: "http://127.0.0.1:53682/")!




}

@Suite
struct FigmaLoginRequestLimitTests {



}

private extension Array where Element == String {
    /// The first part and the rest of the parts joined back: the header block and the body.
    func splitFirst() -> (String, String)? {
        guard let first else { return nil }
        return (first, dropFirst().joined(separator: "\r\n\r\n"))
    }
}

/// Holds a validation open until the test releases it.
private actor FigmaLoginGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}

private final class FigmaLoginRecorder: Sendable {
    private let entries = Mutex<[String]>([])

    func record(_ entry: String) { entries.withLock { $0.append(entry) } }
    var all: [String] { entries.withLock { $0 } }
}

/// A transport without sockets, so the shared rules run deterministically.
private final class FigmaLoginStubTransport: FigmaLoginTransport {
    private let stops = Mutex(0)

    var stopCount: Int { stops.withLock { $0 } }

    func start(flow _: FigmaLoginFlow) async throws -> UInt16 { 4242 }
    func stop() { stops.withLock { $0 += 1 } }
}

private let acceptedCredential = FigmaStoredCredential(
    accessToken: "figd_good",
    accountHandle: "Gerardo",
    accountEmail: nil,
    signedInAt: Date(timeIntervalSince1970: 1_800_000_000)
)

private func makeRequest(
    method: String = "GET",
    path: String = "/",
    headers: [String: String] = [:],
    body: String = ""
) throws -> FigmaLoginHTTP.Request {
    var allHeaders = headers
    if method == "POST" { allHeaders["Content-Length"] = String(body.utf8.count) }
    var raw = "\(method) \(path) HTTP/1.1\r\n"
    for (name, value) in allHeaders.sorted(by: { $0.key < $1.key }) {
        raw += "\(name): \(value)\r\n"
    }
    raw += "\r\n" + body
    return try #require(FigmaLoginHTTP.parse(Data(raw.utf8)))
}

private func respond(to flow: FigmaLoginFlow, _ request: FigmaLoginHTTP.Request) async -> FigmaLoginHTTP.Response {
    await withCheckedContinuation { continuation in
        flow.handle(request) { continuation.resume(returning: $0) }
    }
}

@Suite
struct FigmaLoginFlowRulesTests {
    private func makeFlow(
        validate: @escaping FigmaLoginFlow.Validator = { _ in .success(acceptedCredential) }
    ) -> FigmaLoginFlow {
        FigmaLoginFlow(reason: .notSignedIn, validate: validate)
    }


    @Test
    func postsNeedTheOneTimeTokenAndALoopbackOrigin() async throws {
        let calls = FigmaLoginRecorder()
        let flow = makeFlow { _ in
            calls.record("validate")
            return .success(acceptedCredential)
        }
        let loopback = ["Host": "127.0.0.1:5000", "Origin": "http://127.0.0.1:5000"]

        let wrongToken = await respond(to: flow, try makeRequest(method: "POST", headers: loopback, body: "state=nope&token=figd_good"))
        #expect(wrongToken.statusCode == 403)

        let missingToken = await respond(to: flow, try makeRequest(method: "POST", headers: loopback, body: "token=figd_good"))
        #expect(missingToken.statusCode == 403)

        let foreignOrigin = await respond(to: flow, try makeRequest(
            method: "POST",
            headers: ["Host": "127.0.0.1:5000", "Origin": "https://evil.example"],
            body: "state=\(flow.formToken)&token=figd_good"
        ))
        #expect(foreignOrigin.statusCode == 403)

        let foreignHost = await respond(to: flow, try makeRequest(
            method: "POST",
            headers: ["Host": "evil.example", "Origin": "http://127.0.0.1:5000"],
            body: "state=\(flow.formToken)&token=figd_good"
        ))
        #expect(foreignHost.statusCode == 403)

        #expect(calls.all.isEmpty)
    }

    @Test
    func onlyOneVerificationRunsAtATime() async throws {
        let gate = FigmaLoginGate()
        let flow = makeFlow { _ in
            await gate.wait()
            return .success(acceptedCredential)
        }
        let post = try makeRequest(
            method: "POST",
            headers: ["Host": "127.0.0.1:5000", "Origin": "http://127.0.0.1:5000"],
            body: "state=\(flow.formToken)&token=figd_good"
        )

        // The first submission claims the verification slot synchronously.
        let (answers, continuation) = AsyncStream.makeStream(of: FigmaLoginHTTP.Response.self)
        flow.handle(post) { response in
            continuation.yield(response)
            continuation.finish()
        }
        let second = await respond(to: flow, post)
        #expect(second.statusCode == 409)

        await gate.open()
        var iterator = answers.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first?.statusCode == 200)
        #expect(first?.html.contains("Connected as Gerardo.") == true)
    }
}

@Suite
struct FigmaLoginServerLifecycleTests {
    private func makeServer(
        transport: FigmaLoginStubTransport,
        validate: @escaping FigmaLoginServer.Validator = { _ in .success(acceptedCredential) }
    ) throws -> FigmaLoginServer {
        try FigmaLoginServer(reason: .manual, transport: transport, validate: validate)
    }


    @Test
    func stoppingCancelsTheWaiterAndRefusesLaterSubmissions() async throws {
        let transport = FigmaLoginStubTransport()
        let server = try makeServer(transport: transport)
        let waiter = Task { try await server.waitForResult(timeout: 30) }

        server.stop()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        #expect(transport.stopCount >= 1)

        let late = await respond(to: server.flow, try makeRequest(
            method: "POST",
            headers: ["Host": "127.0.0.1:5000", "Origin": "http://127.0.0.1:5000"],
            body: "state=\(server.formToken)&token=figd_good"
        ))
        #expect(late.statusCode == 409)
    }


}
