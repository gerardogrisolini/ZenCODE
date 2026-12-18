//
//  LocalLlamaEmbeddingProviderTests.swift
//  ZenCODE
//
//  The local provider and its process-wide coordinator, over the fake
//  operating system and a scripted request seam: no process, no network.
//

import Foundation
import Synchronization
@testable import ZenCODERuntime
import Testing

@Suite
struct LocalLlamaEmbeddingProviderTests {
    /// Scripted `/v1/embeddings` answers, consumed in order.
    private final class ScriptedRequests: Sendable {
        private struct State {
            var script: [Result<[Float], any Error>]
            var calls: [(endpoint: LocalEmbeddingServerEndpoint, input: String)] = []
        }

        private let state: Mutex<State>

        init(_ script: [Result<[Float], any Error>]) {
            state = Mutex(State(script: script))
        }

        var calls: [(endpoint: LocalEmbeddingServerEndpoint, input: String)] {
            state.withLock { $0.calls }
        }

        var request: @Sendable (LocalEmbeddingServerEndpoint, String) async throws -> [Float] {
            { [self] endpoint, input in
                let next = state.withLock { state -> Result<[Float], any Error> in
                    state.calls.append((endpoint, input))
                    return state.script.isEmpty ? .success([0, 0, 0, 1]) : state.script.removeFirst()
                }
                return try next.get()
            }
        }
    }

    private struct Fixture {
        let support: URL
        let layout: LocalEmbeddingLayout
        let fake = FakeLocalEmbeddingSystem()
        let coordinator: LocalEmbeddingServerCoordinator

        init() throws {
            support = try makeLocalEmbeddingSupportDirectory()
            layout = LocalEmbeddingLayout(supportDirectory: support)
            try installLocalEmbedding(localEmbeddingTestModel, in: layout)
            coordinator = LocalEmbeddingServerCoordinator(
                launcher: LocalEmbeddingServerLauncher(
                    layout: layout,
                    system: fake.system,
                    startupTimeout: .seconds(30),
                    stopTimeout: .seconds(5),
                    pollInterval: .milliseconds(250),
                    lockTimeout: .seconds(60)
                ),
                configuration: LocalEmbeddingServerConfiguration(model: localEmbeddingTestModel),
                isConfigured: { true },
                failureBackoff: .seconds(30)
            )
        }

        func provider(_ requests: ScriptedRequests) -> LocalLlamaEmbeddingProvider {
            LocalLlamaEmbeddingProvider(model: localEmbeddingTestModel, coordinator: coordinator, request: requests.request)
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: support)
        }
    }

    // MARK: - Identity and input

    @Test
    func inputIsCutToTheContextBudgetAtAScalarBoundary() {
        let maximum = LocalLlamaEmbeddingProvider.maximumInputBytes
        #expect(maximum == 8_128)

        let short = "memoria breve"
        #expect(LocalLlamaEmbeddingProvider.truncatedInput(short) == short)

        let exact = String(repeating: "a", count: maximum)
        #expect(LocalLlamaEmbeddingProvider.truncatedInput(exact) == exact)

        let ascii = String(repeating: "a", count: maximum + 500)
        #expect(LocalLlamaEmbeddingProvider.truncatedInput(ascii).utf8.count == maximum)

        for unit in ["é", "€", "𝄞", "👩‍💻"] {
            let text = String(repeating: unit, count: maximum)
            let cut = LocalLlamaEmbeddingProvider.truncatedInput(text)
            #expect(cut.utf8.count <= maximum)
            #expect(cut.utf8.count > maximum - 4)
            #expect(text.unicodeScalars.starts(with: cut.unicodeScalars))
        }
    }

    // MARK: - Requests

    @Test
    func embedEnsuresTheServerAndSendsTheTruncatedInputWithItsKey() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let requests = ScriptedRequests([.success([0.1, 0.2, 0.3, 0.4])])
        let text = String(repeating: "x", count: 20_000)

        let vector = try await fixture.provider(requests).embed(text)
        #expect(vector == [0.1, 0.2, 0.3, 0.4])
        let call = try #require(requests.calls.first)
        #expect(call.endpoint.port == 51_000)
        #expect(call.endpoint.apiKey == "test-key-1")
        #expect(call.input.utf8.count == LocalLlamaEmbeddingProvider.maximumInputBytes)
        #expect(fixture.fake.spawnCount == 1)

        // The endpoint is cached: no new health check, no new start.
        let checks = fixture.fake.state.withLock { $0.healthChecks }
        _ = try await fixture.provider(requests).embed("again")
        #expect(fixture.fake.state.withLock { $0.healthChecks } == checks)
        #expect(fixture.fake.spawnCount == 1)
    }

    @Test(arguments: [
        RetryCase.connection,
        RetryCase.closed,
        RetryCase.loading
    ])
    func connectionErrorsAnd503AreRetriedOnceAfterEnsuringTheServer(_ retryCase: RetryCase) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let requests = ScriptedRequests([.failure(retryCase.error), .success([1, 2, 3, 4])])

        let vector = try await fixture.provider(requests).embed("ciao")
        #expect(vector == [1, 2, 3, 4])
        #expect(requests.calls.count == 2)
        // The second attempt re-ensured the server (a health check of the reuse path).
        #expect(fixture.fake.state.withLock { $0.healthChecks } == 4)
        #expect(fixture.fake.spawnCount == 1)
    }

    enum RetryCase: Sendable, CustomTestStringConvertible {
        case connection
        case closed
        case loading

        var error: any Error {
            switch self {
            case .connection:
                return RemoteTransportError.connectionFailure("connection refused")
            case .closed:
                return RemoteTransportError.closed
            case .loading:
                return OpenAICompatibleEmbeddingError.httpStatus(503, #"{"error":{"message":"Loading model"}}"#)
            }
        }

        var testDescription: String {
            "\(self)"
        }
    }

    @Test
    func aVectorOfTheWrongLengthIsRejected() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let requests = ScriptedRequests([.success([1, 2, 3])])

        await #expect(throws: LocalEmbeddingServerError.unexpectedDimensions(expected: 4, actual: 3)) {
            _ = try await fixture.provider(requests).embed("ciao")
        }
    }

    // MARK: - Coordinator

    @Test
    func concurrentCallersShareOneStart() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let provider = fixture.provider(ScriptedRequests([]))

        try await withThrowingTaskGroup(of: [Float].self) { group in
            for index in 0..<8 {
                group.addTask { try await provider.embed("testo \(index)") }
            }
            for try await vector in group {
                #expect(vector.count == localEmbeddingTestModel.dimensions)
            }
        }
        #expect(fixture.fake.spawnCount == 1)
    }
}
