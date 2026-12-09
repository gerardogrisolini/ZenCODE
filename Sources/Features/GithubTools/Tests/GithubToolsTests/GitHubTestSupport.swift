import Foundation
import Synchronization
import ToolCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GithubTools

/// Scripted transport: records every request and answers from a queue.
final class FakeTransport: GitHubTransport, Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = "{}"
    }

    private struct State: Sendable {
        var replies: [Reply]
        var requests: [URLRequest] = []
    }

    private let state: Mutex<State>

    init(_ replies: [Reply] = []) {
        state = Mutex(State(replies: replies))
    }

    var requests: [URLRequest] { state.withLock { $0.requests } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply: Reply = state.withLock { state in
            state.requests.append(request)
            return state.replies.isEmpty ? Reply() : state.replies.removeFirst()
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers
        )!
        return (Data(reply.body.utf8), response)
    }
}

enum Fixture {
    static let secret = "ghp_TESTSECRETTOKENVALUE0123456789"

    static func runtime(
        _ transport: FakeTransport,
        token: Bool = true,
        origin: String? = "https://github.com/octo/demo.git"
    ) -> GHRuntime {
        GHRuntime(
            client: GitHubClient(
                token: token ? GitHubToken(value: secret, source: .environment("GH_TOKEN")) : nil,
                transport: transport
            ),
            originURL: { origin },
            environment: [:]
        )
    }

    static func json(_ text: String) -> JSONValue {
        try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    static func args(_ text: String) -> GHArgs {
        try! JSONDecoder().decode(GHArgs.self, from: Data(text.utf8))
    }

    static func bodyObject(_ request: URLRequest) -> [String: Any] {
        guard let data = request.httpBody else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
