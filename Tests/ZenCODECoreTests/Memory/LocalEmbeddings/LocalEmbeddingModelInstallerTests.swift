//
//  LocalEmbeddingModelInstallerTests.swift
//  ZenCODE
//
//  `LocalEmbeddingModelInstaller` with a fake downloader serving bytes from
//  memory (no network), in a UUID-named support directory, and the pure HTTP
//  helpers of `LocalEmbeddingHTTPModelDownloader`.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

@Suite
struct LocalEmbeddingModelInstallerTests {
    private static let content = Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })

    private static func model(sha256: String? = nil) -> LocalEmbeddingModel {
        LocalEmbeddingModel(
            id: "test-install",
            displayName: "Test install",
            repository: "Example/Test-Install-GGUF",
            revision: "89abcdef0123456789abcdef0123456789abcdef",
            fileName: "test-install.gguf",
            sizeBytes: Int64(Self.content.count),
            sha256: sha256 ?? Self.content.sha256Hex(),
            dimensions: 4
        )
    }

    private static func installer(
        _ layout: LocalEmbeddingLayout,
        _ downloader: FakeModelDownloader
    ) -> LocalEmbeddingModelInstaller {
        LocalEmbeddingModelInstaller(layout: layout, downloader: downloader, availableCapacity: { _ in .max })
    }

    private static func writePartial(_ data: Data, for model: LocalEmbeddingModel, in layout: LocalEmbeddingLayout) throws {
        let url = layout.modelStagingFileURL(for: model)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    @Test
    func freshDownloadIsVerifiedAndMovedIntoPlace() async throws {
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        let model = Self.model()
        let downloader = FakeModelDownloader(content: Self.content)
        let steps = LockedSteps()

        let url = try await Self.installer(layout, downloader).install(model) { steps.append($0) }

        #expect(url == layout.modelFileURL(for: model))
        #expect(try Data(contentsOf: url) == Self.content)
        #expect(layout.isModelInstalled(model))
        #expect(!FileManager.default.fileExists(atPath: layout.modelStagingFileURL(for: model).path))
        #expect(try localEmbeddingPOSIXMode(url) == 0o600)
        #expect(try localEmbeddingPOSIXMode(layout.modelDirectory(for: model)) == 0o700)
        #expect(downloader.requestedOffsets == [0])
        #expect(downloader.requestedURLs == [model.downloadURL])
        #expect(steps.values == [
            .downloading(receivedBytes: 0, totalBytes: 10_000),
            .downloading(receivedBytes: 10_000, totalBytes: 10_000),
            .installed(url)
        ])
    }

    @Test
    func partialDownloadIsResumedWithARange() async throws {
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        let model = Self.model()
        try Self.writePartial(Self.content.prefix(4_000), for: model, in: layout)
        let downloader = FakeModelDownloader(content: Self.content)
        let steps = LockedSteps()

        let url = try await Self.installer(layout, downloader).install(model) { steps.append($0) }

        #expect(try Data(contentsOf: url) == Self.content)
        #expect(downloader.requestedOffsets == [4_000])
        #expect(steps.values.first == .checkingPartialDownload(bytes: 4_000))
        #expect(steps.values.dropFirst().first == .downloading(receivedBytes: 4_000, totalBytes: 10_000))
    }

    @Test
    func checksumMismatchDeletesTheDownload() async throws {
        let support = try makeLocalEmbeddingSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let layout = LocalEmbeddingLayout(supportDirectory: support)
        let wrong = String(repeating: "a", count: 64)
        let model = Self.model(sha256: wrong)
        let downloader = FakeModelDownloader(content: Self.content)

        await #expect(throws: LocalEmbeddingModelInstallError.checksumMismatch(
            expected: wrong,
            actual: Self.content.sha256Hex()
        )) {
            try await Self.installer(layout, downloader).install(model)
        }
        #expect(!FileManager.default.fileExists(atPath: layout.modelStagingFileURL(for: model).path))
        #expect(!FileManager.default.fileExists(atPath: layout.modelFileURL(for: model).path))
    }

    // MARK: HTTP helpers

    @Test
    func redirectsMustStayOnHTTPS() throws {
        let current = try #require(URL(string: "https://huggingface.co/Qwen/Model/resolve/abc/model.gguf"))
        #expect(
            try LocalEmbeddingHTTPModelDownloader.redirectTarget(
                location: "https://cas-bridge.xethub.hf.co/xet-bridge/abc?sig=1",
                from: current
            ).absoluteString == "https://cas-bridge.xethub.hf.co/xet-bridge/abc?sig=1"
        )
        #expect(
            try LocalEmbeddingHTTPModelDownloader.redirectTarget(
                location: "/api/resolve-cache/models/Qwen/Model/abc/model.gguf",
                from: current
            ).absoluteString == "https://huggingface.co/api/resolve-cache/models/Qwen/Model/abc/model.gguf"
        )
        for location in ["http://cdn.example.com/model.gguf", "ftp://cdn.example.com/model.gguf", ""] {
            #expect(throws: LocalEmbeddingModelInstallError.invalidRedirect(location)) {
                try LocalEmbeddingHTTPModelDownloader.redirectTarget(location: location, from: current)
            }
        }
        #expect(throws: LocalEmbeddingModelInstallError.invalidRedirect("")) {
            try LocalEmbeddingHTTPModelDownloader.redirectTarget(location: nil, from: current)
        }
    }
}

/// Progress steps collected from the installer.
final class LockedSteps: Sendable {
    private let steps = Mutex<[LocalEmbeddingModelInstaller.Step]>([])

    func append(_ step: LocalEmbeddingModelInstaller.Step) {
        steps.withLock { $0.append(step) }
    }

    var values: [LocalEmbeddingModelInstaller.Step] {
        steps.withLock { $0 }
    }
}

/// Serves `content` from memory like an HTTP server would.
final class FakeModelDownloader: LocalEmbeddingModelDownloading, Sendable {
    private struct State {
        var offsets: [Int64] = []
        var urls: [URL] = []
    }

    private let content: Data
    private let state = Mutex(State())

    init(content: Data) {
        self.content = content
    }

    var requestedOffsets: [Int64] {
        state.withLock { $0.offsets }
    }

    var requestedURLs: [URL] {
        state.withLock { $0.urls }
    }

    func download(
        _ url: URL,
        from offset: Int64,
        onStart: (LocalEmbeddingDownloadStart) throws -> Void,
        onChunk: (Data) throws -> Void
    ) async throws {
        state.withLock { state in
            state.offsets.append(offset)
            state.urls.append(url)
        }
        try onStart(LocalEmbeddingDownloadStart(offset: offset, totalBytes: Int64(content.count)))

        let body = Data(content[Int(offset)...])
        var sent = 0
        while sent < body.count {
            let end = min(sent + 1_000, body.count)
            try onChunk(Data(body[sent..<end]))
            sent = end
        }
    }
}
