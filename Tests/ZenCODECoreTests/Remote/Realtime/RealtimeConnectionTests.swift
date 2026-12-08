//
//  RealtimeConnectionTests.swift
//  ZenCODE
//
//  The live (realtime) connection: the dialect factory, the reassembly of
//  WebSocket frames, the upgrade request, and the connection actor driven by a
//  fake socket with both real dialects: the handshake order, the events, the
//  closures, the ready timeout, the outgoing queue limits, and the lifetime
//  watchdog.
//

import Foundation
import Synchronization
import Testing
import ZenCODERuntime

// MARK: - Dialect factory

@Suite("Realtime dialects")
struct RealtimeDialectsTests {
    @Test("the Gemini kind makes the Gemini Live dialect")
    func makesGeminiLive() {
        let dialect = RealtimeDialects.make(.geminiLive)

        #expect(dialect is GeminiLiveDialect)
        #expect(dialect.sendsConfigurationFirst)
        #expect(dialect.supportsResumption)
    }

    @Test("the OpenAI kinds make the OpenAI Realtime dialect with their style")
    func makesOpenAIRealtime() {
        let openAI = RealtimeDialects.make(.openAIRealtime(.openAI))
        let xAI = RealtimeDialects.make(.openAIRealtime(.xAI))

        #expect((openAI as? OpenAIRealtimeDialect)?.style == .openAI)
        #expect((xAI as? OpenAIRealtimeDialect)?.style == .xAI)
        #expect(!openAI.sendsConfigurationFirst)
        #expect(!xAI.supportsResumption)
    }

    @Test("every dialect kind of the registry entries has a dialect")
    func coversRegistryEntries() {
        for entry in RealtimeModelRegistry.entries {
            let dialect = RealtimeDialects.make(entry.dialect)
            switch entry.dialect {
            case .geminiLive:
                #expect(dialect is GeminiLiveDialect, "\(entry.id)")
            case let .openAIRealtime(style):
                #expect((dialect as? OpenAIRealtimeDialect)?.style == style, "\(entry.id)")
            }
        }
    }
}

// MARK: - Frame assembler

@Suite("Realtime connection frame assembler")
struct RealtimeConnectionFrameAssemblerTests {
    /// The failure thrown by `body`, or `nil` when it does not throw one.
    private func failure(of body: () throws -> Void) -> RealtimeFailure? {
        do {
            try body()
            return nil
        } catch {
            return error as? RealtimeFailure
        }
    }

    @Test("a complete text frame is a message")
    func completeText() throws {
        var assembler = RealtimeFrameAssembler()

        let output = try assembler.append(.text("{\"a\":1}"))

        #expect(output == .message("{\"a\":1}"))
    }

    @Test("a fragmented text message is joined with its continuations")
    func fragmentedText() throws {
        var assembler = RealtimeFrameAssembler()

        let first = try assembler.append(.text("{\"a\":", final: false))
        let second = try assembler.append(.continuation(Data("12".utf8), final: false))
        let third = try assembler.append(.continuation(Data("}".utf8), final: true))

        #expect(first == .pending)
        #expect(second == .pending)
        #expect(third == .message("{\"a\":12}"))
    }

    @Test("a binary message is read as UTF-8, also when a character is split across fragments")
    func fragmentedBinaryUTF8() throws {
        var assembler = RealtimeFrameAssembler()
        let bytes = Array("{\"t\":\"è€\"}".utf8)
        // Cut inside the two-byte character and inside the three-byte one.
        let euroStart = try #require(bytes.firstIndex(of: 0xE2))
        let accentStart = try #require(bytes.firstIndex(of: 0xC3))

        let first = try assembler.append(.binary(Data(bytes[..<(accentStart + 1)]), final: false))
        let second = try assembler.append(
            .continuation(Data(bytes[(accentStart + 1)..<(euroStart + 1)]), final: false)
        )
        let third = try assembler.append(.continuation(Data(bytes[(euroStart + 1)...]), final: true))

        #expect(first == .pending)
        #expect(second == .pending)
        #expect(third == .message("{\"t\":\"è€\"}"))
    }

    @Test("a complete binary frame is a message")
    func completeBinary() throws {
        var assembler = RealtimeFrameAssembler()

        let output = try assembler.append(.binary(Data("{}".utf8)))

        #expect(output == .message("{}"))
    }

    @Test("binary that is not UTF-8 is an invalid event, whole or fragmented")
    func binaryThatIsNotUTF8() {
        var whole = RealtimeFrameAssembler()
        let wholeFailure = failure { _ = try whole.append(.binary(Data([0x7B, 0xFF, 0xFE]))) }

        var fragmented = RealtimeFrameAssembler()
        let first = try? fragmented.append(.binary(Data([0x7B, 0xC3]), final: false))
        let fragmentedFailure = failure { _ = try fragmented.append(.continuation(Data([0x28]), final: true)) }

        #expect(wholeFailure == RealtimeFailure(.invalidEvent))
        #expect(first == .pending)
        #expect(fragmentedFailure == RealtimeFailure(.invalidEvent))
    }

    @Test("ping and pong frames are ignored, also between fragments")
    func controlFramesAreIgnored() throws {
        var assembler = RealtimeFrameAssembler()

        let ping = try assembler.append(.ping(Data([1, 2])))
        let pong = try assembler.append(.pong(Data()))
        _ = try assembler.append(.text("{\"a\"", final: false))
        let interleaved = try assembler.append(.ping(Data()))
        let last = try assembler.append(.continuation(Data(":1}".utf8), final: true))

        #expect(ping == .pending)
        #expect(pong == .pending)
        #expect(interleaved == .pending)
        #expect(last == .message("{\"a\":1}"))
    }

    @Test("the assembler starts over after a message")
    func startsOverAfterMessage() throws {
        var assembler = RealtimeFrameAssembler()

        _ = try assembler.append(.text("{", final: false))
        let first = try assembler.append(.continuation(Data("}".utf8), final: true))
        let second = try assembler.append(.text("{\"b\":2}"))

        #expect(first == .message("{}"))
        #expect(second == .message("{\"b\":2}"))
    }

    @Test("fragments out of sequence are an invalid event")
    func fragmentsOutOfSequence() {
        var orphan = RealtimeFrameAssembler()
        let orphanFailure = failure { _ = try orphan.append(.continuation(Data("x".utf8), final: true)) }

        var interrupted = RealtimeFrameAssembler()
        _ = try? interrupted.append(.text("{", final: false))
        let interruptedFailure = failure { _ = try interrupted.append(.text("{}")) }

        var binaryInterrupted = RealtimeFrameAssembler()
        _ = try? binaryInterrupted.append(.binary(Data("{".utf8), final: false))
        let binaryFailure = failure { _ = try binaryInterrupted.append(.binary(Data("{}".utf8))) }

        #expect(orphanFailure == RealtimeFailure(.invalidEvent))
        #expect(interruptedFailure == RealtimeFailure(.invalidEvent))
        #expect(binaryFailure == RealtimeFailure(.invalidEvent))
    }

    @Test("the default limit of a message is 16 MiB")
    func defaultLimit() {
        #expect(RealtimeFrameAssembler().maximumMessageBytes == 16 * 1_024 * 1_024)
        #expect(RealtimeFrameAssembler.defaultMaximumMessageBytes == 16 * 1_024 * 1_024)
    }

    @Test("a message above the limit is an overflow, whole or fragmented, and the limit itself is accepted")
    func limitOverflow() throws {
        var atLimit = RealtimeFrameAssembler(maximumMessageBytes: 8)
        let accepted = try atLimit.append(.text("12345678"))

        var text = RealtimeFrameAssembler(maximumMessageBytes: 8)
        let textFailure = failure { _ = try text.append(.text("123456789")) }

        var binary = RealtimeFrameAssembler(maximumMessageBytes: 8)
        let binaryFailure = failure { _ = try binary.append(.binary(Data(count: 9))) }

        var fragmented = RealtimeFrameAssembler(maximumMessageBytes: 8)
        let first = try? fragmented.append(.binary(Data(repeating: 0x41, count: 5), final: false))
        let fragmentedFailure = failure {
            _ = try fragmented.append(.continuation(Data(repeating: 0x41, count: 4), final: true))
        }

        #expect(accepted == .message("12345678"))
        #expect(textFailure == RealtimeFailure(.overflow))
        #expect(binaryFailure == RealtimeFailure(.overflow))
        #expect(first == .pending)
        #expect(fragmentedFailure == RealtimeFailure(.overflow))
    }

    // MARK: - Close

    @Test("a close without a code or with 1000 is clean")
    func cleanClose() throws {
        var assembler = RealtimeFrameAssembler()

        let withoutCode = try assembler.append(.close(code: nil, reason: nil))
        let normal = try assembler.append(.close(code: 1000, reason: "bye"))

        #expect(withoutCode == .closed)
        #expect(normal == .closed)
    }

    struct CloseCase: CustomTestStringConvertible, Sendable {
        let code: UInt16
        let cause: RealtimeFailure.Cause

        var testDescription: String { "close \(code)" }
    }

    static let closeCases: [CloseCase] = [
        CloseCase(code: 1001, cause: .webSocketClosed),
        CloseCase(code: 1003, cause: .providerError),
        CloseCase(code: 1007, cause: .providerError),
        CloseCase(code: 1008, cause: .providerError),
        CloseCase(code: 1011, cause: .serverError),
        CloseCase(code: 1012, cause: .serverError),
        CloseCase(code: 1013, cause: .serverError),
        CloseCase(code: 1002, cause: .webSocketClosed),
        CloseCase(code: 1006, cause: .webSocketClosed),
        CloseCase(code: 4000, cause: .webSocketClosed)
    ]

    @Test("a close code maps to its failure with the code as evidence", arguments: closeCases)
    func closeCodes(_ closeCase: CloseCase) {
        var assembler = RealtimeFrameAssembler()

        let thrown = failure { _ = try assembler.append(.close(code: closeCase.code, reason: nil)) }

        #expect(thrown == RealtimeFailure(closeCase.cause, closeCode: Int(closeCase.code)))
        #expect(RealtimeFrameAssembler.closeFailure(code: closeCase.code) == thrown)
    }

    struct DroppedReasonCase: CustomTestStringConvertible, Sendable {
        let code: UInt16
        let reason: String
        let expected: RealtimeFailure

        var testDescription: String { "close \(code)" }
    }

    static let droppedReasonCases: [DroppedReasonCase] = [
        DroppedReasonCase(
            code: 1008,
            reason: "secret-provider-text sk-live-123",
            expected: RealtimeFailure(.providerError, closeCode: 1008)
        ),
        // Here the reason is matched: its quota token decides the cause.
        DroppedReasonCase(
            code: 1011,
            reason: "Quota exceeded for key sk-live-123 at https://secret.example/v1",
            expected: RealtimeFailure(.quota, closeCode: 1011)
        )
    ]

    @Test("the reason of a close frame is never kept, also when it decides the cause", arguments: droppedReasonCases)
    func closeReasonIsDropped(_ dropped: DroppedReasonCase) {
        var assembler = RealtimeFrameAssembler()

        let thrown = failure { _ = try assembler.append(.close(code: dropped.code, reason: dropped.reason)) }

        // The failure is equal to one made of the cause and the code alone, so
        // no other field holds the reason.
        #expect(thrown == dropped.expected)
        #expect(thrown?.errorDescription?.contains("secret") == false)
        #expect(thrown?.errorDescription?.contains("sk-live") == false)
        #expect(thrown.map { String(describing: $0).contains("secret") } == false)
        #expect(thrown.map { String(describing: $0).contains("sk-live") } == false)
    }

    // MARK: - Close: quota

    static let creditsDepletedReason =
        "Your prepayment credits are depleted. Please go to AI Studio at https://ai.studio/projects to upgrade your plan."

    /// Reasons that a 1011 close turns into a quota failure. Each token of the
    /// list that the assembler matches is the only one present in at least one
    /// of them.
    static let quotaReasons = [
        // "credits are depleted".
        creditsDepletedReason,
        // The same token in capitals.
        "YOUR PREPAYMENT CREDITS ARE DEPLETED",
        // "quota" and "billing": the standard text of a Gemini 429 (a rate
        // limit), which a close frame cannot tell from a depleted balance.
        "You exceeded your current quota, please check your plan and billing details.",
        // "quota" alone.
        "Quota exceeded for metric generate_content_requests.",
        // "billing" alone.
        "The billing account is closed.",
        // "resource_exhausted" alone.
        "RESOURCE_EXHAUSTED"
    ]

    /// Reasons that leave a 1011 close a server error. A close without a
    /// reason is in `closeCases`.
    static let notQuotaReasons = [
        "",
        "   ",
        "Internal error encountered.",
        "The service is currently unavailable.",
        "Deadline expired before operation could complete."
    ]

    @Test("a 1011 close whose reason names depleted credits, quota, or billing is a quota failure", arguments: quotaReasons)
    func quotaClose(_ reason: String) {
        var assembler = RealtimeFrameAssembler()

        let thrown = failure { _ = try assembler.append(.close(code: 1011, reason: reason)) }

        #expect(thrown == RealtimeFailure(.quota, closeCode: 1011))
    }

    @Test("a 1011 close whose reason names none of them stays a server error", arguments: notQuotaReasons)
    func serverErrorClose(_ reason: String) {
        var assembler = RealtimeFrameAssembler()

        let thrown = failure { _ = try assembler.append(.close(code: 1011, reason: reason)) }

        #expect(thrown == RealtimeFailure(.serverError, closeCode: 1011))
    }

    static let closeCasesOtherThan1011 = closeCases.filter { $0.code != 1011 }

    @Test("a quota reason reclassifies only a 1011 close: any other code keeps its failure", arguments: closeCasesOtherThan1011)
    func quotaReasonOnOtherCodes(_ closeCase: CloseCase) {
        var assembler = RealtimeFrameAssembler()

        let thrown = failure {
            _ = try assembler.append(.close(code: closeCase.code, reason: Self.creditsDepletedReason))
        }

        #expect(thrown == RealtimeFailure(closeCase.cause, closeCode: Int(closeCase.code)))
    }

    @Test("a quota reason does not turn a clean close into a failure")
    func quotaReasonOnCleanClose() throws {
        var assembler = RealtimeFrameAssembler()

        let normal = try assembler.append(.close(code: 1000, reason: Self.creditsDepletedReason))
        let withoutCode = try assembler.append(.close(code: nil, reason: Self.creditsDepletedReason))

        #expect(normal == .closed)
        #expect(withoutCode == .closed)
    }

    @Test("a close drops the fragments in progress")
    func closeDropsFragments() throws {
        var assembler = RealtimeFrameAssembler()
        _ = try assembler.append(.text("{", final: false))
        _ = try assembler.append(.close(code: 1000, reason: nil))

        let next = try assembler.append(.text("{}"))

        #expect(next == .message("{}"))
    }
}

// MARK: - Upgrade request

@Suite("Realtime connection upgrade request")
struct RealtimeConnectionUpgradeRequestTests {
    static let key = "test-key-0123456789"

    enum ProviderCase: CaseIterable, Sendable, CustomTestStringConvertible {
        case gemini
        case openAI
        case xAI
        case custom

        var testDescription: String { "\(self)" }

        var provider: AgentRemoteProvider {
            switch self {
            case .gemini:
                return AgentRemoteProvider(
                    name: "Google Gemini",
                    baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
                    modelID: "gemini-live-2.5-flash-preview",
                    providerProfileID: .googleGemini
                )
            case .openAI:
                return AgentRemoteProvider(
                    name: "OpenAI",
                    baseURL: "https://api.openai.com/v1",
                    modelID: "gpt-realtime-2.1",
                    providerProfileID: .openAI
                )
            case .xAI:
                return AgentRemoteProvider(
                    name: "xAI",
                    baseURL: "https://api.x.ai/v1",
                    modelID: "grok-voice-latest",
                    providerProfileID: .xAI
                )
            case .custom:
                return AgentRemoteProvider(
                    name: "Local Gateway",
                    baseURL: "http://localhost:4000/v1",
                    modelID: "gpt-realtime",
                    providerProfileID: .custom
                )
            }
        }

        var expectedHeader: RemoteHTTPHeader {
            switch self {
            case .gemini:
                return RemoteHTTPHeader(name: "x-goog-api-key", value: RealtimeConnectionUpgradeRequestTests.key)
            case .openAI, .xAI, .custom:
                return RemoteHTTPHeader(
                    name: "Authorization",
                    value: "Bearer \(RealtimeConnectionUpgradeRequestTests.key)"
                )
            }
        }
    }

    @Test("the request uses the endpoint without the key and the key only in the header", arguments: ProviderCase.allCases)
    func requestCarriesTheKeyOnlyInTheHeader(_ providerCase: ProviderCase) throws {
        let match = try #require(
            RealtimeModelRegistry.match(provider: providerCase.provider, modelID: nil, apiKey: Self.key)
        )

        let request = RealtimeSockets.webSocketRequest(for: match)

        #expect(request.url == match.endpoint)
        #expect(!request.url.absoluteString.contains(Self.key))
        #expect(request.headers == [providerCase.expectedHeader])
        #expect(request.headers == match.headers)
        let headersWithKey = request.headers.filter { $0.value.contains(Self.key) }
        #expect(headersWithKey.count == 1)
        #expect(request.timeout == .seconds(30))
    }

    @Test("without an API key the request has no headers", arguments: ProviderCase.allCases)
    func requestWithoutKey(_ providerCase: ProviderCase) throws {
        let match = try #require(
            RealtimeModelRegistry.match(provider: providerCase.provider, modelID: nil, apiKey: nil)
        )

        let request = RealtimeSockets.webSocketRequest(for: match)

        #expect(request.url == match.endpoint)
        #expect(request.headers.isEmpty)
    }

    @Test("the production factory opens the socket over the transport and maps its errors")
    func productionFactoryFailsOnAnUnsupportedScheme() async throws {
        // The scheme is rejected before any network access.
        let entry = try #require(RealtimeModelRegistry.entries.first)
        let match = RealtimeModelMatch(
            entry: entry,
            modelID: "model",
            endpoint: try #require(URL(string: "ftp://example.invalid/live")),
            headers: [],
            providerDisplayName: "Test"
        )
        let factory = RealtimeSockets.production(transport: RemoteTransportCore(), match: match)

        var thrown: (any Error)?
        do {
            _ = try await factory()
        } catch {
            thrown = error
        }

        let error = try #require(thrown)
        #expect(error is RemoteTransportError)
        #expect(RealtimeFailure.transportFailure(error) == RealtimeFailure(.unknown))
    }
}

// MARK: - Test doubles

/// A scripted socket: it records what the connection sends and delivers the
/// messages, closures, and errors that the test injects. It polls instead of
/// parking continuations, so that cancellation needs no extra handling.
final class RealtimeFakeSocket: RealtimeSocket {
    enum Inbound: Sendable {
        case text(String)
        case closed
        case failure(any Error)
    }

    private struct State {
        var sent: [String] = []
        var sendAttempts = 0
        var inbound: [Inbound] = []
        var sendsBlocked = false
        var sendFailure: (any Error)?
        var closeCalls = 0
        var isClosed = false
    }

    private let state = Mutex(State())

    // MARK: RealtimeSocket

    func send(_ text: String) async throws {
        let failure: (any Error)? = state.withLock { state in
            state.sendAttempts += 1
            return state.sendFailure
        }
        if let failure {
            throw failure
        }
        while state.withLock({ $0.sendsBlocked && !$0.isClosed }) {
            try await Task.sleep(for: .milliseconds(2))
        }
        let closed = state.withLock { state in
            if !state.isClosed {
                state.sent.append(text)
            }
            return state.isClosed
        }
        if closed {
            throw RemoteTransportError.closed
        }
    }

    func receive() async throws -> String? {
        while true {
            let next: Inbound? = state.withLock { state in
                if !state.inbound.isEmpty {
                    return state.inbound.removeFirst()
                }
                return state.isClosed ? .closed : nil
            }
            switch next {
            case let .text(text)?:
                return text
            case .closed?:
                return nil
            case let .failure(error)?:
                throw error
            case nil:
                try await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    func close() async {
        state.withLock { state in
            state.closeCalls += 1
            state.isClosed = true
        }
    }

    // MARK: Script

    func deliver(_ text: String) {
        state.withLock { $0.inbound.append(.text(text)) }
    }

    func deliverClose() {
        state.withLock { $0.inbound.append(.closed) }
    }

    func deliverFailure(_ error: any Error) {
        state.withLock { $0.inbound.append(.failure(error)) }
    }

    func blockSends() {
        state.withLock { $0.sendsBlocked = true }
    }

    func unblockSends() {
        state.withLock { $0.sendsBlocked = false }
    }

    func failSends(with error: any Error) {
        state.withLock { $0.sendFailure = error }
    }

    // MARK: Observation

    /// The messages that were written, in order.
    var sent: [String] { state.withLock { $0.sent } }
    /// How many sends started, including a blocked one.
    var sendAttempts: Int { state.withLock { $0.sendAttempts } }
    var closeCalls: Int { state.withLock { $0.closeCalls } }
}

/// Records the events of a connection until its stream ends.
final class RealtimeEventLog: Sendable {
    private struct State {
        var events: [RealtimeConnectionEvent] = []
        var isFinished = false
    }

    private let state = Mutex(State())

    static func start(_ stream: AsyncStream<RealtimeConnectionEvent>) -> RealtimeEventLog {
        let log = RealtimeEventLog()
        Task {
            for await event in stream {
                log.state.withLock { $0.events.append(event) }
            }
            log.state.withLock { $0.isFinished = true }
        }
        return log
    }

    var events: [RealtimeConnectionEvent] { state.withLock { $0.events } }
    var isFinished: Bool { state.withLock { $0.isFinished } }
}

/// A thread-safe counter.
final class RealtimeCounter: Sendable {
    private let state = Mutex(0)

    func increment() {
        state.withLock { $0 += 1 }
    }

    var value: Int { state.withLock { $0 } }
}

/// A `open(configuration:)` call that runs in the background.
struct RealtimeOpenAttempt: Sendable {
    let task: Task<Void, any Error>
    private let completedFlag: RealtimeCounter

    init(task: Task<Void, any Error>, completedFlag: RealtimeCounter) {
        self.task = task
        self.completedFlag = completedFlag
    }

    /// Whether `open` has returned successfully.
    var isCompleted: Bool { completedFlag.value > 0 }

    /// Waits for `open` and rethrows its error.
    func value() async throws {
        try await task.value
    }

    /// The error `open` threw, or `nil` when it returned.
    func error() async -> (any Error)? {
        do {
            try await task.value
            return nil
        } catch {
            return error
        }
    }
}

/// Polls `condition` until it holds, up to `timeout`. Returns whether it held.
func realtimeEventually(
    timeout: Duration = .seconds(30),
    _ condition: () async -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while true {
        if await condition() {
            return true
        }
        if clock.now >= deadline {
            return false
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// A scripted conversation with one real dialect.
struct RealtimeDialectFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let dialect: any RealtimeDialect
    /// The server message that asks for the configuration, `nil` when the
    /// client speaks first.
    let awaitingConfigurationMessage: String?
    let readyMessage: String
    /// A text inside the configuration message that identifies it.
    let configurationMarker: String
    /// A server message without effect.
    let ignoredMessage: String
    /// Server messages after the handshake and the events they produce.
    let traffic: [String]
    let trafficEvents: [RealtimeServerEvent]
    let failureMessage: String
    let failureCause: RealtimeFailure.Cause

    var testDescription: String { name }

    static let gemini = RealtimeDialectFixture(
        name: "Gemini Live",
        dialect: GeminiLiveDialect(),
        awaitingConfigurationMessage: nil,
        readyMessage: "{\"setupComplete\":{}}",
        configurationMarker: "\"setup\"",
        ignoredMessage: "{\"usageMetadata\":{\"totalTokenCount\":3}}",
        traffic: [
            "{\"serverContent\":{\"outputTranscription\":{\"text\":\"Ciao\"}}}",
            "{\"serverContent\":{\"turnComplete\":true}}"
        ],
        trafficEvents: [.responseStarted, .outputTranscription("Ciao"), .turnComplete],
        failureMessage: "{\"error\":{\"code\":429,\"status\":\"RESOURCE_EXHAUSTED\"}}",
        failureCause: .rateLimited
    )

    static let openAI = RealtimeDialectFixture(
        name: "OpenAI Realtime",
        dialect: OpenAIRealtimeDialect(style: .openAI),
        awaitingConfigurationMessage: "{\"type\":\"session.created\"}",
        readyMessage: "{\"type\":\"session.updated\"}",
        configurationMarker: "\"session.update\"",
        ignoredMessage: "{\"type\":\"rate_limits.updated\"}",
        traffic: [
            "{\"type\":\"response.created\"}",
            "{\"type\":\"response.output_audio_transcript.delta\",\"delta\":\"Ciao\"}",
            "{\"type\":\"response.done\",\"response\":{\"status\":\"completed\"}}"
        ],
        trafficEvents: [.responseStarted, .outputTranscription("Ciao"), .turnComplete],
        failureMessage: "{\"type\":\"error\",\"error\":{\"code\":\"insufficient_quota\"}}",
        failureCause: .quota
    )

    static let all: [RealtimeDialectFixture] = [gemini, openAI]
}

/// A connection wired to a fake socket and an event log.
struct RealtimeConnectionHarness: Sendable {
    static let configuration = RealtimeSessionConfiguration(modelID: "live-model", instructions: "Be brief.")

    let dialect: any RealtimeDialect
    let socket: RealtimeFakeSocket
    let connection: RealtimeConnection
    let log: RealtimeEventLog
    let factoryCalls: RealtimeCounter

    init(
        dialect: any RealtimeDialect,
        readyTimeout: Duration = .seconds(30),
        outgoingCapacity: Int = 64,
        lifetimeOverride: Duration? = nil,
        factoryError: (any Error)? = nil
    ) {
        let socket = RealtimeFakeSocket()
        let factoryCalls = RealtimeCounter()
        let connection = RealtimeConnection(
            dialect: dialect,
            socketFactory: {
                factoryCalls.increment()
                if let factoryError {
                    throw factoryError
                }
                return socket
            },
            readyTimeout: readyTimeout,
            outgoingCapacity: outgoingCapacity,
            lifetimeOverride: lifetimeOverride
        )
        self.dialect = dialect
        self.socket = socket
        self.connection = connection
        self.log = RealtimeEventLog.start(connection.events)
        self.factoryCalls = factoryCalls
    }

    /// Starts `open` in the background.
    func startOpening() -> RealtimeOpenAttempt {
        let completed = RealtimeCounter()
        let connection = connection
        let task = Task {
            try await connection.open(configuration: Self.configuration)
            completed.increment()
        }
        return RealtimeOpenAttempt(task: task, completedFlag: completed)
    }

    /// Waits until the socket was requested, so that `open` is in progress.
    func waitUntilConnecting() async throws {
        let connecting = await realtimeEventually { factoryCalls.value >= 1 }
        try #require(connecting)
    }

    /// Plays the server side of the handshake of `fixture`.
    func completeHandshake(_ fixture: RealtimeDialectFixture) async throws {
        if let awaiting = fixture.awaitingConfigurationMessage {
            socket.deliver(awaiting)
        }
        let configurationSent = await realtimeEventually { socket.sent.count >= 1 }
        try #require(configurationSent)
        socket.deliver(fixture.readyMessage)
    }

    /// Opens the connection with the handshake of `fixture`.
    func open(_ fixture: RealtimeDialectFixture) async throws {
        let attempt = startOpening()
        try await completeHandshake(fixture)
        try await attempt.value()
    }

    /// Waits until the event stream ended.
    func waitUntilFinished() async throws {
        let finished = await realtimeEventually { log.isFinished }
        try #require(finished)
    }
}

/// Runs `body` with a harness and always closes the connection afterwards.
func withRealtimeHarness(
    _ dialect: any RealtimeDialect,
    readyTimeout: Duration = .seconds(30),
    outgoingCapacity: Int = 64,
    lifetimeOverride: Duration? = nil,
    factoryError: (any Error)? = nil,
    body: (RealtimeConnectionHarness) async throws -> Void
) async throws {
    let harness = RealtimeConnectionHarness(
        dialect: dialect,
        readyTimeout: readyTimeout,
        outgoingCapacity: outgoingCapacity,
        lifetimeOverride: lifetimeOverride,
        factoryError: factoryError
    )
    do {
        try await body(harness)
    } catch {
        await harness.connection.close()
        throw error
    }
    await harness.connection.close()
}

// MARK: - Connection

@Suite("Realtime connection")
struct RealtimeConnectionTests {
    private static let audioChunk = Data([1, 2, 3, 4])

    // MARK: - Handshake

    @Test("the handshake follows the dialect and open returns when the session is ready", arguments: RealtimeDialectFixture.all)
    func handshakeOrder(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            let attempt = harness.startOpening()
            try await harness.waitUntilConnecting()

            if let awaiting = fixture.awaitingConfigurationMessage {
                // The server speaks first: nothing is sent until it asks.
                #expect(harness.socket.sent.isEmpty)
                harness.socket.deliver(awaiting)
            }
            let configurationSent = await realtimeEventually { harness.socket.sent.count == 1 }
            try #require(configurationSent)

            let expected = try RealtimeWireJSON.encode(
                fixture.dialect.configurationMessage(RealtimeConnectionHarness.configuration)
            )
            #expect(harness.socket.sent == [expected])
            #expect(expected.contains(fixture.configurationMarker))

            // The session is not ready until the server says so.
            #expect(!attempt.isCompleted)
            let readyBefore = await harness.connection.isReady
            #expect(!readyBefore)

            harness.socket.deliver(fixture.readyMessage)
            try await attempt.value()

            let readyAfter = await harness.connection.isReady
            let closedAfter = await harness.connection.isClosed
            #expect(readyAfter)
            #expect(!closedAfter)
            // The handshake events are consumed, not forwarded.
            #expect(harness.log.events.isEmpty)
            #expect(harness.socket.sent == [expected])
        }
    }

    @Test("the configuration is sent once even if the server asks again")
    func configurationIsSentOnce() async throws {
        let fixture = RealtimeDialectFixture.openAI
        try await withRealtimeHarness(fixture.dialect) { harness in
            let attempt = harness.startOpening()
            try await harness.waitUntilConnecting()
            let awaiting = try #require(fixture.awaitingConfigurationMessage)
            harness.socket.deliver(awaiting)
            harness.socket.deliver(awaiting)
            harness.socket.deliver(fixture.readyMessage)
            try await attempt.value()

            #expect(harness.socket.sent.count == 1)
        }
    }

    @Test("a server that opens with conversation.created gets the configuration once, as xAI documents")
    func conversationCreatedAsksForTheConfiguration() async throws {
        try await withRealtimeHarness(OpenAIRealtimeDialect(style: .xAI)) { harness in
            let attempt = harness.startOpening()
            try await harness.waitUntilConnecting()
            #expect(harness.socket.sent.isEmpty)

            harness.socket.deliver(#"{"type":"conversation.created","conversation":{"id":"conv_1"}}"#)
            let configurationSent = await realtimeEventually { harness.socket.sent.count == 1 }
            try #require(configurationSent)
            // The `session.created` that follows does not send it again.
            harness.socket.deliver(#"{"type":"session.created","session":{"id":"sess_1"}}"#)
            harness.socket.deliver(#"{"type":"session.updated"}"#)
            try await attempt.value()

            #expect(harness.socket.sent.count == 1)
            #expect(harness.socket.sent.first?.contains("\"session.update\"") == true)
        }
    }

    @Test("a second open fails and leaves the connection as it is", arguments: RealtimeDialectFixture.all)
    func openTwice(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)

            var thrown: (any Error)?
            do {
                try await harness.connection.open(configuration: RealtimeConnectionHarness.configuration)
            } catch {
                thrown = error
            }

            #expect(thrown as? RealtimeFailure == RealtimeFailure(.disconnected))
            let ready = await harness.connection.isReady
            #expect(ready)
            #expect(harness.factoryCalls.value == 1)
        }
    }

    @Test("a closed connection cannot be opened")
    func openAfterClose() async throws {
        try await withRealtimeHarness(GeminiLiveDialect()) { harness in
            await harness.connection.close()

            var thrown: (any Error)?
            do {
                try await harness.connection.open(configuration: RealtimeConnectionHarness.configuration)
            } catch {
                thrown = error
            }
            try await harness.waitUntilFinished()

            #expect(thrown as? RealtimeFailure == RealtimeFailure(.disconnected))
            #expect(harness.factoryCalls.value == 0)
            #expect(harness.log.events == [.closed(nil)])
        }
    }

    // MARK: - Open failures

    @Test("a ready timeout fails open with a timeout and closes the socket", arguments: RealtimeDialectFixture.all)
    func readyTimeout(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect, readyTimeout: .milliseconds(100)) { harness in
            let attempt = harness.startOpening()

            let error = await attempt.error()
            try await harness.waitUntilFinished()

            #expect(error as? RealtimeFailure == RealtimeFailure(.timeout))
            #expect(harness.log.events == [.closed(RealtimeFailure(.timeout))])
            #expect(harness.socket.closeCalls == 1)
            let closed = await harness.connection.isClosed
            #expect(closed)
        }
    }

    @Test("a failure event before ready fails open with that failure", arguments: RealtimeDialectFixture.all)
    func failureBeforeReady(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            let attempt = harness.startOpening()
            try await harness.waitUntilConnecting()
            harness.socket.deliver(fixture.failureMessage)

            let error = await attempt.error()
            try await harness.waitUntilFinished()

            let failure = try #require(error as? RealtimeFailure)
            #expect(failure.cause == fixture.failureCause)
            #expect(harness.log.events == [.closed(failure)])
            #expect(harness.socket.closeCalls == 1)
        }
    }

    @Test("a clean close by the peer before ready fails open", arguments: RealtimeDialectFixture.all)
    func peerCloseBeforeReady(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            let attempt = harness.startOpening()
            try await harness.waitUntilConnecting()
            harness.socket.deliverClose()

            let error = await attempt.error()
            try await harness.waitUntilFinished()

            let failure = RealtimeFailure.webSocketClosed(code: nil)
            #expect(error as? RealtimeFailure == failure)
            #expect(harness.log.events == [.closed(failure)])
        }
    }

    @Test("a socket error before ready fails open", arguments: RealtimeDialectFixture.all)
    func socketErrorBeforeReady(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            let attempt = harness.startOpening()
            try await harness.waitUntilConnecting()
            harness.socket.deliverFailure(RealtimeFailure(.providerError, closeCode: 1008))

            let error = await attempt.error()
            try await harness.waitUntilFinished()

            let failure = RealtimeFailure(.providerError, closeCode: 1008)
            #expect(error as? RealtimeFailure == failure)
            #expect(harness.log.events == [.closed(failure)])
        }
    }

    @Test("a failure to connect fails open with the mapped failure and never shows the body")
    func factoryFailure() async throws {
        let rejection = RemoteTransportError.upgradeRejected(status: 401, body: "secret-provider-body")
        try await withRealtimeHarness(GeminiLiveDialect(), factoryError: rejection) { harness in
            let attempt = harness.startOpening()

            let error = await attempt.error()
            try await harness.waitUntilFinished()

            let failure = RealtimeFailure(.authRejected, httpStatus: 401)
            #expect(error as? RealtimeFailure == failure)
            #expect(harness.log.events == [.closed(failure)])
            #expect(failure.errorDescription?.contains("secret") == false)
        }
    }

    @Test("cancelling the task of open closes the connection and rethrows the cancellation", arguments: RealtimeDialectFixture.all)
    func cancellationDuringOpen(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            let attempt = harness.startOpening()
            try await harness.waitUntilConnecting()

            attempt.task.cancel()
            let error = await attempt.error()
            try await harness.waitUntilFinished()

            #expect(error is CancellationError)
            #expect(harness.log.events == [.closed(nil)])
            #expect(harness.socket.closeCalls == 1)
        }
    }

    @Test("closing while opening fails open with a disconnection")
    func closeWhileOpening() async throws {
        try await withRealtimeHarness(OpenAIRealtimeDialect(style: .openAI)) { harness in
            let attempt = harness.startOpening()
            try await harness.waitUntilConnecting()

            await harness.connection.close()
            let error = await attempt.error()
            try await harness.waitUntilFinished()

            #expect(error as? RealtimeFailure == RealtimeFailure(.disconnected))
            #expect(harness.log.events == [.closed(nil)])
        }
    }

    // MARK: - Events

    @Test("events after ready are forwarded in order without the ignored ones", arguments: RealtimeDialectFixture.all)
    func forwardsEventsInOrder(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)

            harness.socket.deliver(fixture.ignoredMessage)
            for message in fixture.traffic {
                harness.socket.deliver(message)
            }
            let expected = fixture.trafficEvents.map(RealtimeConnectionEvent.event)
            let received = await realtimeEventually { harness.log.events.count >= expected.count }
            try #require(received)

            #expect(harness.log.events == expected)
        }
    }

    @Test("a failure event after ready is forwarded and does not close the connection", arguments: RealtimeDialectFixture.all)
    func failureAfterReadyIsForwarded(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)

            harness.socket.deliver(fixture.failureMessage)
            let received = await realtimeEventually { harness.log.events.count == 1 }
            try #require(received)

            guard case let .event(.failure(failure))? = harness.log.events.first else {
                Issue.record("expected a failure event, got \(harness.log.events)")
                return
            }
            #expect(failure.cause == fixture.failureCause)
            let ready = await harness.connection.isReady
            let closed = await harness.connection.isClosed
            #expect(ready)
            #expect(!closed)

            await harness.connection.close()
            try await harness.waitUntilFinished()
            #expect(harness.log.events == [.event(.failure(failure)), .closed(nil)])
        }
    }

    // MARK: - Closing

    @Test("a clean close by the peer ends the stream with a websocket closure", arguments: RealtimeDialectFixture.all)
    func peerCloseAfterReady(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)

            harness.socket.deliverClose()
            try await harness.waitUntilFinished()
            await harness.connection.close()

            #expect(harness.log.events == [.closed(RealtimeFailure.webSocketClosed(code: nil))])
            #expect(harness.socket.closeCalls == 1)
            let closed = await harness.connection.isClosed
            let ready = await harness.connection.isReady
            #expect(closed)
            #expect(!ready)
        }
    }

    @Test("a socket error ends the stream with the mapped failure", arguments: RealtimeDialectFixture.all)
    func socketErrorAfterReady(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)

            harness.socket.deliverFailure(RemoteTransportError.connectionFailure("boom"))
            try await harness.waitUntilFinished()

            #expect(harness.log.events == [.closed(RealtimeFailure(.network))])
        }
    }

    @Test("a message that does not parse ends the stream with an invalid event", arguments: RealtimeDialectFixture.all)
    func invalidMessageAfterReady(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)

            harness.socket.deliver("this is not json")
            try await harness.waitUntilFinished()
            // Waits for the socket to be closed.
            await harness.connection.close()

            #expect(harness.log.events == [.closed(RealtimeFailure(.invalidEvent))])
            #expect(harness.socket.closeCalls == 1)
        }
    }

    @Test("a local close ends the stream with one nil closure and closes the socket once", arguments: RealtimeDialectFixture.all)
    func localClose(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)

            await harness.connection.close()
            await harness.connection.close()
            try await harness.waitUntilFinished()

            #expect(harness.log.events == [.closed(nil)])
            #expect(harness.socket.closeCalls == 1)
            let closed = await harness.connection.isClosed
            let ready = await harness.connection.isReady
            #expect(closed)
            #expect(!ready)
        }
    }

    // MARK: - Sending

    @Test("control messages and audio are written in order", arguments: RealtimeDialectFixture.all)
    func sendsInOrder(_ fixture: RealtimeDialectFixture) async throws {
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)
            let expectedToolResult = try RealtimeWireJSON.encode(
                fixture.dialect.toolResult(callID: "call-1", wireName: "echo", output: "{\"ok\":true}")
            )
            let expectedAudio = try RealtimeWireJSON.encode(fixture.dialect.audioInput(pcm16: Self.audioChunk))
            let expectedText = try RealtimeWireJSON.encode(
                try #require(fixture.dialect.textInput("ciao").first)
            )

            try await harness.connection.send(
                fixture.dialect.toolResult(callID: "call-1", wireName: "echo", output: "{\"ok\":true}")
            )
            await harness.connection.sendAudio(Self.audioChunk)
            let textMessage = try #require(fixture.dialect.textInput("ciao").first)
            try await harness.connection.send(textMessage)
            let written = await realtimeEventually { harness.socket.sent.count == 4 }
            try #require(written)

            #expect(Array(harness.socket.sent.dropFirst()) == [expectedToolResult, expectedAudio, expectedText])
        }
    }

    @Test("an already serialized control message is queued as it is")
    func sendsEncodedMessage() async throws {
        let fixture = RealtimeDialectFixture.gemini
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)

            try await harness.connection.send(encoded: "{\"n\":1}")
            let written = await realtimeEventually { harness.socket.sent.count == 2 }
            try #require(written)

            #expect(harness.socket.sent.last == "{\"n\":1}")
        }
    }

    @Test("control messages are refused before ready and audio is dropped")
    func sendBeforeReady() async throws {
        let fixture = RealtimeDialectFixture.gemini
        try await withRealtimeHarness(fixture.dialect) { harness in
            var beforeOpen: (any Error)?
            do {
                try await harness.connection.send(encoded: "{\"n\":0}")
            } catch {
                beforeOpen = error
            }
            #expect(beforeOpen as? RealtimeFailure == RealtimeFailure(.disconnected))
            await harness.connection.sendAudio(Self.audioChunk)

            let attempt = harness.startOpening()
            let configurationSent = await realtimeEventually { harness.socket.sent.count == 1 }
            try #require(configurationSent)
            var whileOpening: (any Error)?
            do {
                try await harness.connection.send(encoded: "{\"n\":1}")
            } catch {
                whileOpening = error
            }
            #expect(whileOpening as? RealtimeFailure == RealtimeFailure(.disconnected))
            await harness.connection.sendAudio(Self.audioChunk)

            harness.socket.deliver(fixture.readyMessage)
            try await attempt.value()
            try await harness.connection.send(encoded: "{\"n\":2}")
            let written = await realtimeEventually { harness.socket.sent.count == 2 }
            try #require(written)

            // Only the configuration and the message after ready were written.
            #expect(harness.socket.sent.last == "{\"n\":2}")
            #expect(harness.socket.sent.count == 2)
        }
    }

    @Test("sending on a closed connection throws a disconnection and drops audio")
    func sendAfterClose() async throws {
        let fixture = RealtimeDialectFixture.gemini
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)
            await harness.connection.close()

            var thrown: (any Error)?
            do {
                try await harness.connection.send(encoded: "{\"n\":1}")
            } catch {
                thrown = error
            }
            await harness.connection.sendAudio(Self.audioChunk)

            #expect(thrown as? RealtimeFailure == RealtimeFailure(.disconnected))
            #expect(harness.socket.sent.count == 1)
        }
    }

    @Test("a message that is not valid JSON is refused and the connection stays ready")
    func invalidControlMessage() async throws {
        let fixture = RealtimeDialectFixture.gemini
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)

            var thrown: (any Error)?
            do {
                try await harness.connection.send(["value": Double.nan])
            } catch {
                thrown = error
            }

            #expect(thrown as? RealtimeFailure == RealtimeFailure(.unknown))
            let ready = await harness.connection.isReady
            #expect(ready)
        }
    }

    // MARK: - Outgoing queue

    @Test("audio only fills half of the outgoing queue, so a control message is still queued")
    func audioLeavesRoomForControlMessages() async throws {
        let fixture = RealtimeDialectFixture.gemini
        // Capacity 4: audio may have two messages waiting or being written.
        try await withRealtimeHarness(fixture.dialect, outgoingCapacity: 4) { harness in
            try await harness.open(fixture)
            let expectedAudio = try RealtimeWireJSON.encode(fixture.dialect.audioInput(pcm16: Self.audioChunk))

            // The writer takes the first chunk and blocks inside the socket.
            harness.socket.blockSends()
            await harness.connection.sendAudio(Self.audioChunk)
            let inFlight = await realtimeEventually { harness.socket.sendAttempts == 2 }
            try #require(inFlight)

            // One more chunk is queued; the other four are dropped without an error.
            for _ in 0..<5 {
                await harness.connection.sendAudio(Self.audioChunk)
            }
            let ready = await harness.connection.isReady
            let closed = await harness.connection.isClosed
            #expect(ready)
            #expect(!closed)

            // The queue holds one chunk and has room for three more messages.
            try await harness.connection.send(encoded: "{\"n\":1}")
            try await harness.connection.send(encoded: "{\"n\":2}")
            try await harness.connection.send(encoded: "{\"n\":3}")
            let stillReady = await harness.connection.isReady
            #expect(stillReady)

            harness.socket.unblockSends()
            let drained = await realtimeEventually { harness.socket.sent.count == 6 }
            try #require(drained)
            // The messages that wait or are written no longer count: audio is accepted again.
            await harness.connection.sendAudio(Self.audioChunk)
            let accepted = await realtimeEventually { harness.socket.sent.count == 7 }
            try #require(accepted)

            // Configuration, two chunks, the control messages, then the new chunk:
            // none of the dropped chunks came back.
            let sent = harness.socket.sent
            #expect(Array(sent[1...2]) == [String](repeating: expectedAudio, count: 2))
            #expect(Array(sent[3...5]) == ["{\"n\":1}", "{\"n\":2}", "{\"n\":3}"])
            #expect(sent[6] == expectedAudio)
            #expect(harness.log.events.isEmpty)
        }
    }

    @Test("the control messages beyond the full capacity still overflow after audio filled its half")
    func controlOverflowsOnlyAtFullCapacity() async throws {
        let fixture = RealtimeDialectFixture.gemini
        try await withRealtimeHarness(fixture.dialect, outgoingCapacity: 4) { harness in
            try await harness.open(fixture)

            harness.socket.blockSends()
            await harness.connection.sendAudio(Self.audioChunk)
            let inFlight = await realtimeEventually { harness.socket.sendAttempts == 2 }
            try #require(inFlight)
            await harness.connection.sendAudio(Self.audioChunk)
            for number in 1...3 {
                try await harness.connection.send(encoded: "{\"n\":\(number)}")
            }

            // The audio chunk and three control messages fill the four queue slots.
            var thrown: (any Error)?
            do {
                try await harness.connection.send(encoded: "{\"n\":4}")
            } catch {
                thrown = error
            }
            try await harness.waitUntilFinished()

            #expect(thrown as? RealtimeFailure == RealtimeFailure(.overflow))
            #expect(harness.log.events == [.closed(RealtimeFailure(.overflow))])
        }
    }

    @Test("a control message beyond the outgoing capacity closes the connection with an overflow")
    func controlBeyondCapacityOverflows() async throws {
        let fixture = RealtimeDialectFixture.gemini
        try await withRealtimeHarness(fixture.dialect, outgoingCapacity: 2) { harness in
            try await harness.open(fixture)

            harness.socket.blockSends()
            try await harness.connection.send(encoded: "{\"n\":1}")
            let inFlight = await realtimeEventually { harness.socket.sendAttempts == 2 }
            try #require(inFlight)
            try await harness.connection.send(encoded: "{\"n\":2}")
            try await harness.connection.send(encoded: "{\"n\":3}")

            var thrown: (any Error)?
            do {
                try await harness.connection.send(encoded: "{\"n\":4}")
            } catch {
                thrown = error
            }
            try await harness.waitUntilFinished()

            #expect(thrown as? RealtimeFailure == RealtimeFailure(.overflow))
            #expect(harness.log.events == [.closed(RealtimeFailure(.overflow))])
            let closed = await harness.connection.isClosed
            #expect(closed)
            let socketClosed = await realtimeEventually { harness.socket.closeCalls == 1 }
            #expect(socketClosed)
        }
    }

    @Test("a write error closes the connection with the mapped failure")
    func writeErrorClosesTheConnection() async throws {
        let fixture = RealtimeDialectFixture.gemini
        try await withRealtimeHarness(fixture.dialect) { harness in
            try await harness.open(fixture)

            harness.socket.failSends(with: RemoteTransportError.connectionFailure("boom"))
            await harness.connection.sendAudio(Self.audioChunk)
            try await harness.waitUntilFinished()

            #expect(harness.log.events == [.closed(RealtimeFailure(.network))])
            let socketClosed = await realtimeEventually { harness.socket.closeCalls == 1 }
            #expect(socketClosed)
        }
    }

    // MARK: - Lifetime

    @Test("a connection that outlives its lifetime closes with an expired session")
    func watchdogExpiresTheSession() async throws {
        let fixture = RealtimeDialectFixture.gemini
        try await withRealtimeHarness(fixture.dialect, lifetimeOverride: .milliseconds(100)) { harness in
            try await harness.open(fixture)

            try await harness.waitUntilFinished()

            #expect(harness.log.events == [.closed(RealtimeFailure(.sessionExpired))])
            let closed = await harness.connection.isClosed
            #expect(closed)
            let socketClosed = await realtimeEventually { harness.socket.closeCalls == 1 }
            #expect(socketClosed)
        }
    }

    @Test("the dialect lifetime applies without an override")
    func dialectLifetime() {
        #expect(GeminiLiveDialect().connectionLifetime == .seconds(600))
        #expect(OpenAIRealtimeDialect(style: .openAI).connectionLifetime == nil)
    }

    @Test("a goAway before the lifetime elapses leaves the closing to the owner")
    func goAwayDisarmsTheWatchdog() async throws {
        let fixture = RealtimeDialectFixture.gemini
        try await withRealtimeHarness(fixture.dialect, lifetimeOverride: .milliseconds(150)) { harness in
            let attempt = harness.startOpening()
            let configurationSent = await realtimeEventually { harness.socket.sent.count == 1 }
            try #require(configurationSent)
            // The goAway comes with the ready message, so the watchdog starts after it is known.
            harness.socket.deliver("{\"setupComplete\":{},\"goAway\":{\"timeLeft\":\"1s\"}}")
            try await attempt.value()
            let forwarded = await realtimeEventually { harness.log.events.count == 1 }
            try #require(forwarded)

            // The lifetime elapses: the watchdog must not close the connection.
            let checked = await realtimeEventually { await harness.connection.lifetimeChecks >= 1 }
            try #require(checked)

            let closed = await harness.connection.isClosed
            let ready = await harness.connection.isReady
            #expect(!closed)
            #expect(ready)
            #expect(harness.log.events == [.event(.goAway)])

            await harness.connection.close()
            try await harness.waitUntilFinished()
            #expect(harness.log.events == [.event(.goAway), .closed(nil)])
        }
    }
}
