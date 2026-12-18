//
//  LocalEmbeddingLiveTests.swift
//  ZenCODE
//
//  Opt-in checks of local memory embeddings against a REAL `llama-server` and a
//  REAL GGUF model, with the live launcher system and the real provider. They
//  never run in an ordinary `swift test` and never in CI: both suites are
//  disabled unless the environment asks for them.
//
//      ZENCODE_RUN_LIVE_LOCAL_EMBEDDINGS=1
//          enables `LocalEmbeddingLiveTests`.
//      ZENCODE_LIVE_LOCAL_EMBEDDINGS_SUPPORT_DIR=<dir>
//          a throwaway support directory that already holds the build of
//          `llama-server` and the default model (`embeddings/llama.cpp/builds/...`
//          and `embeddings/models/...` of `LocalEmbeddingLayout`). The tests start
//          and stop a server in its `embeddings/runtime`. The real `~/.zencode` is
//          refused: a test stops whatever server the directory records.
//      ZENCODE_LIVE_LOCAL_EMBEDDINGS_INSTALL_MODEL=1
//          with the first variable, also enables `LocalEmbeddingInstallerLiveTests`,
//          which downloads the default model (2.5 GB) into that directory with the
//          real `LocalEmbeddingModelInstaller`.
//
//  Example, from a directory prepared with `Scripts/build-llama-embedding-server.sh`:
//
//      ZENCODE_RUN_LIVE_LOCAL_EMBEDDINGS=1 \
//      ZENCODE_LIVE_LOCAL_EMBEDDINGS_SUPPORT_DIR=/tmp/zencode-live-emb-<uuid> \
//      swift test --filter LocalEmbeddingLiveTests
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The environment that switches the live local embedding suites on.
enum LocalEmbeddingLiveEnvironment {
    static let enableKey = "ZENCODE_RUN_LIVE_LOCAL_EMBEDDINGS"
    static let supportDirectoryKey = "ZENCODE_LIVE_LOCAL_EMBEDDINGS_SUPPORT_DIR"
    static let installModelKey = "ZENCODE_LIVE_LOCAL_EMBEDDINGS_INSTALL_MODEL"

    static var isEnabled: Bool {
        flag(enableKey)
    }

    static var installsModel: Bool {
        isEnabled && flag(installModelKey)
    }

    private static func flag(_ key: String) -> Bool {
        ProcessInfo.processInfo.environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    /// The layout of the support directory named by the environment.
    static func layout() throws -> LocalEmbeddingLayout {
        let path = ProcessInfo.processInfo.environment[supportDirectoryKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try #require(!path.isEmpty, "Set \(supportDirectoryKey) to a prepared throwaway support directory.")
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        try #require(
            url != AppStorageDirectory.defaultSupportDirectoryURL(),
            "\(supportDirectoryKey) must not be the real ~/.zencode."
        )
        return LocalEmbeddingLayout(supportDirectory: url)
    }
}

@Suite(.enabled(if: LocalEmbeddingLiveEnvironment.isEnabled), .serialized)
struct LocalEmbeddingLiveTests {
    // `.serialized`: every case starts and stops the one server of the support
    // directory, so two cases must not overlap.

    // MARK: - Fixture

    private struct Fixture {
        let layout: LocalEmbeddingLayout
        let model = LocalEmbeddingCatalog.defaultModel

        init() throws {
            layout = try LocalEmbeddingLiveEnvironment.layout()
            try #require(
                layout.isInstalled(model: model),
                "No llama-server and \(model.fileName) in \(layout.rootDirectory.path): prepare the support directory first."
            )
        }

        var configuration: LocalEmbeddingServerConfiguration {
            LocalEmbeddingServerConfiguration(model: model)
        }

        var binaryPath: String {
            layout.serverBinaryURL().path
        }

        /// A launcher on the real operating system. Each call returns a new one
        /// that shares nothing with the others but the layout, as two ZenCODE
        /// processes would.
        func launcher() -> LocalEmbeddingServerLauncher {
            LocalEmbeddingServerLauncher(layout: layout, system: .live)
        }

        /// The real provider of `launcher`; the settings check is the only seam
        /// opened, because the support directory has no `settings.json`. With a
        /// `lease` it takes it before the first start, as the provider of a real
        /// process does.
        func provider(
            on launcher: LocalEmbeddingServerLauncher,
            lease: LocalEmbeddingClientLease? = nil
        ) -> LocalLlamaEmbeddingProvider {
            LocalLlamaEmbeddingProvider(
                model: model,
                coordinator: LocalEmbeddingServerCoordinator(
                    launcher: launcher,
                    configuration: configuration,
                    isConfigured: { true },
                    lease: lease
                ),
                request: LocalLlamaEmbeddingProvider.openAICompatibleRequest
            )
        }

        /// The lease of one process on the real `clients.lock`: a lease of its
        /// own is a separate open file description, as in a separate process.
        func lease() -> LocalEmbeddingClientLease {
            LocalEmbeddingClientLease(launcher: launcher())
        }

        func isServer(_ pid: Int32) -> Bool {
            LocalEmbeddingServerPOSIX.isServerProcess(pid: pid, executablePath: binaryPath)
        }
    }

    /// Runs `body` against a support directory with no server running, and
    /// stops the server afterwards, whether `body` returns or throws.
    private func withLiveServer<T>(_ body: (Fixture) async throws -> T) async throws -> T {
        let fixture = try Fixture()
        // A server left by an interrupted run would be reused instead of started.
        try await fixture.launcher().stop()
        do {
            let result = try await body(fixture)
            try await fixture.launcher().stop()
            return result
        } catch {
            _ = try? await fixture.launcher().stop()
            throw error
        }
    }

    // MARK: - Texts and numbers

    private static let italianQuery = "Come si configura il server locale per gli embedding della memoria?"
    private static let englishQuery = "How do I set up the local server for the memory embeddings?"
    private static let unrelatedText = "La ricetta del tiramisù prevede mascarpone, savoiardi, uova e caffè."

    private static func isFinite(_ vector: [Float]) -> Bool {
        vector.allSatisfy { $0.isFinite }
    }

    private static func norm(_ vector: [Float]) -> Double {
        vector.reduce(0) { $0 + Double($1) * Double($1) }.squareRoot()
    }

    private static func digits(_ count: Int) -> String {
        String((0..<count).map { Character(String($0 % 10)) })
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    private static func log(_ line: String) {
        print("[live-local-embeddings] \(line)")
    }

    // MARK: - Start and embed

    @Test
    func ensureRunningStartsTheServerAndEmbedReturnsFiniteVectors() async throws {
        try await withLiveServer { fixture in
            let launcher = fixture.launcher()
            let endpoint = try await launcher.ensureRunning(fixture.configuration)

            let state = try #require(launcher.recordedState())
            #expect(state.port == endpoint.port)
            #expect(state.vectorModelID == fixture.model.vectorModelID)
            #expect(fixture.isServer(state.pid))

            let vector = try await fixture.provider(on: launcher).embed(Self.italianQuery)
            #expect(vector.count == 2_560)
            #expect(Self.isFinite(vector))
            #expect(vector.contains { $0 != 0 })
            let length = Self.norm(vector)
            Self.log("vector: \(vector.count) components, norm \(Self.format(length))")
            #expect((0.5...2.0).contains(length))

            // The server's standard output and error land in a private log file
            // (the log of llama.cpp v1.2.0 names no backend at its default
            // verbosity, so Metal is checked by hand, with `-lv 4`).
            let serverLog = (try? String(contentsOf: fixture.layout.logFileURL, encoding: .utf8)) ?? ""
            #expect(serverLog.contains("model loaded"))
            #expect(try localEmbeddingPOSIXMode(fixture.layout.logFileURL) == 0o600)
            #expect(try localEmbeddingPOSIXMode(fixture.layout.stateFileURL) == 0o600)
            #expect(try localEmbeddingPOSIXMode(fixture.layout.apiKeyFileURL) == 0o600)
        }
    }

    // MARK: - Long input

    @Test
    func theDensestInputWithinTheByteBudgetStillFitsTheContext() async throws {
        try await withLiveServer { fixture in
            let launcher = fixture.launcher()
            let endpoint = try await launcher.ensureRunning(fixture.configuration)
            let provider = fixture.provider(on: launcher)

            // One token per byte: digits are never merged by the tokenizer.
            let budget = LocalLlamaEmbeddingProvider.maximumInputBytes
            let vector = try await provider.embed(Self.digits(budget))
            #expect(vector.count == 2_560)
            #expect(Self.isFinite(vector))

            // Beyond the context the same input is rejected, so the budget is
            // what keeps it inside.
            await #expect(throws: OpenAICompatibleEmbeddingError.self) {
                _ = try await LocalLlamaEmbeddingProvider.openAICompatibleRequest(
                    endpoint,
                    Self.digits(LocalEmbeddingServerConfiguration.contextTokens + 64)
                )
            }
            // The provider cuts the same text to the budget and succeeds.
            let cut = try await provider.embed(Self.digits(LocalEmbeddingServerConfiguration.contextTokens + 64))
            #expect(cut.count == 2_560)
        }
    }

    // MARK: - Lease

    @Test
    func theServerStaysUntilTheLastLeaseIsReleasedAndThenStops() async throws {
        try await withLiveServer { fixture in
            // Two processes of one support directory, each with a lease of
            // its own on the real `clients.lock`, which its provider takes
            // before the first start.
            let firstLease = fixture.lease()
            let secondLease = fixture.lease()
            let firstLauncher = fixture.launcher()
            let first = fixture.provider(on: firstLauncher, lease: firstLease)
            let second = fixture.provider(on: fixture.launcher(), lease: secondLease)
            #expect(!firstLease.isHeld)

            let vector = try await first.embed(Self.italianQuery)
            #expect(vector.count == 2_560)
            #expect(firstLease.isHeld)
            let pid = try #require(firstLauncher.recordedState()).pid
            #expect(fixture.isServer(pid))
            // The second process reuses that server.
            _ = try await second.embed(Self.englishQuery)
            #expect(secondLease.isHeld)
            #expect(try #require(firstLauncher.recordedState()).pid == pid)

            // The first leaves: the other one is alive, the server stays and
            // keeps answering.
            #expect(firstLease.releaseAtExit() == .othersRemain)
            #expect(fixture.isServer(pid))
            #expect(kill(pid, 0) == 0)
            #expect(firstLauncher.recordedState() != nil)
            let afterFirst = try await second.embed(Self.unrelatedText)
            #expect(afterFirst.count == 2_560)

            // The second was the last: it stops the server, within the short
            // bound of the exit, and the pid is gone.
            var outcome: LocalEmbeddingClientLeaseRelease = .notHeld
            let elapsed = ContinuousClock().measure {
                outcome = secondLease.releaseAtExit()
            }
            Self.log("stop at exit took \(Self.format(Self.milliseconds(elapsed))) ms")
            #expect(outcome == .lastClient(stopped: true))
            #expect(elapsed < .seconds(5))
            #expect(!fixture.isServer(pid))
            let gone = try await waitForLocalEmbeddingCondition { kill(pid, 0) != 0 }
            #expect(gone)
            let killResult = kill(pid, 0)
            let killError = errno
            #expect(killResult != 0)
            #expect(killError == ESRCH)
            #expect(firstLauncher.recordedState() == nil)
            #expect(!localEmbeddingClientsLockIsHeld(fixture.layout))
            #expect(!localEmbeddingServerLockIsHeld(fixture.layout))

            // Releasing again does nothing, and the next use starts a server.
            #expect(secondLease.releaseAtExit() == .notHeld)
            _ = try await fixture.provider(on: fixture.launcher(), lease: secondLease).embed(Self.italianQuery)
            let restartedPID = try #require(firstLauncher.recordedState()).pid
            #expect(restartedPID != pid)
            #expect(fixture.isServer(restartedPID))
            #expect(secondLease.releaseAtExit() == .lastClient(stopped: true))
            let restartedGone = try await waitForLocalEmbeddingCondition { !fixture.isServer(restartedPID) }
            #expect(restartedGone)
        }
    }
}

/// Downloads the default model with the real installer into the support
/// directory of the environment, which must exist and be a throwaway one.
@Suite(.enabled(if: LocalEmbeddingLiveEnvironment.installsModel), .serialized)
struct LocalEmbeddingInstallerLiveTests {
    @Test
    func theRealInstallerDownloadsAndVerifiesTheDefaultModel() async throws {
        let layout = try LocalEmbeddingLiveEnvironment.layout()
        let model = LocalEmbeddingCatalog.defaultModel
        try #require(!layout.isModelInstalled(model), "The model is already installed in \(layout.rootDirectory.path).")

        let lastReported = Mutex<Int64>(0)
        let clock = ContinuousClock()
        let installed = try await clock.measure {
            let url = try await LocalEmbeddingModelInstaller(layout: layout).install(model) { step in
                switch step {
                case let .downloading(receivedBytes, totalBytes):
                    let decile = receivedBytes * 10 / totalBytes
                    let isNew = lastReported.withLock { last in
                        defer { last = max(last, decile) }
                        return decile > last
                    }
                    if isNew || receivedBytes == totalBytes {
                        print("[live-local-embeddings] download \(receivedBytes) / \(totalBytes) bytes")
                    }
                case let .checkingPartialDownload(bytes):
                    print("[live-local-embeddings] resuming a partial download of \(bytes) bytes")
                case let .installed(url):
                    print("[live-local-embeddings] installed \(url.path)")
                }
            }
            #expect(url == layout.modelFileURL(for: model))
        }
        print("[live-local-embeddings] download and verification took \(installed)")

        #expect(layout.isModelInstalled(model))
        #expect(layout.isInstalled(model: model) == layout.isServerBinaryInstalled())
        // The staging file was renamed, not copied.
        #expect(!FileManager.default.fileExists(atPath: layout.modelStagingFileURL(for: model).path))
    }
}
