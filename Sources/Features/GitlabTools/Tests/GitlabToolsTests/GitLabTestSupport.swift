import Foundation
import Synchronization
import ToolCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import GitlabTools

/// Scripted transport: records every request and answers from a queue. No
/// test ever touches the network.
final class FakeTransport: GitLabTransport, Sendable {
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
    static let secret = "glpat-TESTSECRETTOKENVALUE0123456789"
    static let otherSecret = "glpat-OTHERSECRETTOKENVALUE987654321"

    /// A store rooted in a fresh UUID-named temporary directory.
    static func temporaryStore() -> (store: GitLabBindingStore, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitlab-tools-tests-\(UUID().uuidString)", isDirectory: true)
        let store = GitLabBindingStore(
            rootURL: root.appendingPathComponent("gitlab", isDirectory: true).appendingPathComponent("projects", isDirectory: true)
        )
        return (store, root)
    }

    static func identity(_ name: String = "demo") -> GitLabProjectIdentity {
        GitLabProjectIdentity(workingDirectory: URL(fileURLWithPath: "/tmp/gitlab-tools-fixture/\(name)", isDirectory: true))
    }

    static func binding(
        url: String = "https://gitlab.com",
        token: String = secret,
        project: GitLabProjectIdentity = identity()
    ) -> GitLabBindingState {
        let instance = try! GitLabInstance.parse(url)
        return .valid(GitLabBinding(
            configuration: GitLabBindingConfiguration(
                baseURL: instance.baseURL, username: "octo", projectName: project.name,
                workingDirectory: project.workingDirectory.path, savedAt: "2026-12-08T17:00:00Z"
            ),
            instance: instance,
            token: token
        ))
    }

    /// A runtime with a fake transport. By default the project has a valid
    /// binding to gitlab.com and an origin remote on gitlab.com.
    static func runtime(
        _ transport: FakeTransport,
        binding: GitLabBindingState? = nil,
        origin: String? = "https://gitlab.com/acme/tools/demo.git",
        environment: [String: String] = [:],
        project: GitLabProjectIdentity = identity(),
        store: GitLabBindingStore? = nil
    ) -> GLRuntime {
        GLRuntime(
            project: project,
            store: store ?? GitLabBindingStore(
                rootURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("gitlab-tools-unused-\(UUID().uuidString)", isDirectory: true)
            ),
            binding: binding ?? Fixture.binding(project: project),
            transport: transport,
            originURL: { origin },
            environment: environment
        )
    }

    static func json(_ text: String) -> JSONValue {
        try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    static func args(_ text: String) -> GLArgs {
        try! JSONDecoder().decode(GLArgs.self, from: Data(text.utf8))
    }

    static func bodyObject(_ request: URLRequest) -> [String: Any] {
        guard let data = request.httpBody else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func permissions(atPath path: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777
    }
}
