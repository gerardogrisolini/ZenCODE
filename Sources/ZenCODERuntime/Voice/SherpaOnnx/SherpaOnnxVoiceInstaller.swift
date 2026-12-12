//
//  SherpaOnnxVoiceInstaller.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Downloads, verifies and installs the pinned Linux voice-message
//  transcription files.
//  Every file is streamed into a private staging directory while its SHA-256
//  is computed, checked against the pinned size and checksum, unpacked with
//  the system `tar` when it is an archive, and only then moved into place.
//  A failure at any step leaves the previous installation untouched.
//

import Crypto
import Dispatch
import Foundation

/// Streams a download. Production uses `SherpaOnnxHTTPDownloader`; tests
/// inject local data.
package protocol SherpaOnnxAssetDownloading: Sendable {
    /// Delivers the body of `url` to `onChunk`, refusing more than
    /// `maximumByteCount` bytes.
    func download(
        _ url: URL,
        maximumByteCount: Int64,
        onChunk: (Data) throws -> Void
    ) async throws
}

/// HTTPS download over the shared SwiftNIO transport. GitHub release
/// downloads redirect to a signed storage URL, so redirects are followed
/// (HTTPS only, bounded); a body that stalls for a minute is aborted.
struct SherpaOnnxHTTPDownloader: SherpaOnnxAssetDownloading {
    static let maximumRedirects = 5
    static let idleTimeoutNanoseconds: UInt64 = 60 * 1_000_000_000

    let transport: RemoteTransportCore

    init(transport: RemoteTransportCore = RemoteTransportCore()) {
        self.transport = transport
    }

    func download(
        _ url: URL,
        maximumByteCount: Int64,
        onChunk: (Data) throws -> Void
    ) async throws {
        var currentURL = url
        for _ in 0...Self.maximumRedirects {
            let response = try await transport.openHTTPStream(
                RemoteHTTPStreamingRequest(url: currentURL, timeout: .seconds(60))
            )
            switch response.status {
            case 301, 302, 303, 307, 308:
                response.body.cancel()
                guard let location = response.headers.firstValue(for: "location"),
                      let next = URL(string: location, relativeTo: currentURL)?.absoluteURL,
                      next.scheme?.lowercased() == "https" else {
                    throw RemoteTransportError.protocolViolation(
                        "Invalid HTTP redirect while downloading \(url.lastPathComponent)."
                    )
                }
                currentURL = next
            case 200..<300:
                var iterator = response.body.makeAsyncIterator()
                var received: Int64 = 0
                while let chunk = try await iterator.next(
                    idleTimeoutNanoseconds: Self.idleTimeoutNanoseconds
                ) {
                    received += Int64(chunk.count)
                    guard received <= maximumByteCount else {
                        response.body.cancel()
                        throw SherpaOnnxVoiceInstallError.sizeMismatch(
                            fileName: url.lastPathComponent,
                            expected: maximumByteCount,
                            actual: received
                        )
                    }
                    try onChunk(chunk)
                }
                return
            default:
                response.body.cancel()
                throw SherpaOnnxVoiceInstallError.httpStatus(response.status)
            }
        }
        throw RemoteTransportError.protocolViolation(
            "Too many HTTP redirects while downloading \(url.lastPathComponent)."
        )
    }
}

package struct SherpaOnnxVoiceInstaller: Sendable {
    package enum Step: Sendable, Equatable {
        case downloading(SherpaOnnxAsset, receivedBytes: Int64)
        case unpacking(SherpaOnnxAsset)
        case installed(SherpaOnnxAsset)
    }

    static let bzip2Candidates = [
        "/usr/bin/bzip2",
        "/bin/bzip2",
        "/usr/local/bin/bzip2",
        "/opt/homebrew/bin/bzip2"
    ]

    let installation: SherpaOnnxVoiceInstallation
    let downloader: any SherpaOnnxAssetDownloading

    package init(
        installation: SherpaOnnxVoiceInstallation,
        downloader: any SherpaOnnxAssetDownloading = SherpaOnnxHTTPDownloader()
    ) {
        self.installation = installation
        self.downloader = downloader
    }

    /// Installs every transcription file that is missing or not usable, which
    /// replaces a damaged copy. Voices and files of earlier versions are left
    /// where they are: ``removeUnusedFiles()`` deletes them.
    package func installTranscriptionAssets(
        progress: @Sendable (Step) -> Void = { _ in }
    ) async throws {
        guard let missing = installation.transcriptionAssetsToDownload() else {
            throw SherpaOnnxVoiceInstallError.unsupportedArchitecture
        }
        if missing.contains(where: { $0.kind != .file }) {
            try Self.checkUnpackingTools()
        }
        try? FileManager.default.removeItem(at: installation.stagingDirectoryURL)
        for asset in missing {
            try await install(asset, progress: progress)
        }
    }

    /// Downloads, verifies and installs one asset, replacing an existing copy.
    func install(
        _ asset: SherpaOnnxAsset,
        progress: @Sendable (Step) -> Void = { _ in }
    ) async throws {
        let fileManager = FileManager.default
        let staging = installation.stagingDirectoryURL
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: staging)
            if let remaining = try? fileManager.contentsOfDirectory(
                atPath: installation.stagingDirectoryURL.path
            ), remaining.isEmpty {
                try? fileManager.removeItem(at: installation.stagingDirectoryURL)
            }
        }

        let downloadURL = staging.appendingPathComponent(asset.fileName)
        guard fileManager.createFile(atPath: downloadURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: downloadURL.path])
        }
        let handle = try FileHandle(forWritingTo: downloadURL)
        var hasher = SHA256()
        var received: Int64 = 0
        do {
            try await downloader.download(asset.url, maximumByteCount: asset.byteCount) { chunk in
                try handle.write(contentsOf: chunk)
                hasher.update(data: chunk)
                received += Int64(chunk.count)
                progress(.downloading(asset, receivedBytes: received))
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        guard received == asset.byteCount else {
            throw SherpaOnnxVoiceInstallError.sizeMismatch(
                fileName: asset.fileName,
                expected: asset.byteCount,
                actual: received
            )
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == asset.sha256 else {
            throw SherpaOnnxVoiceInstallError.checksumMismatch(fileName: asset.fileName)
        }

        let source: URL
        switch asset.kind {
        case .file:
            source = downloadURL
        case let .archive(directoryName):
            progress(.unpacking(asset))
            let unpackURL = staging.appendingPathComponent("unpacked", isDirectory: true)
            try fileManager.createDirectory(at: unpackURL, withIntermediateDirectories: true)
            try await Self.unpack(archive: downloadURL, into: unpackURL, fileName: asset.fileName)
            source = unpackURL.appendingPathComponent(directoryName, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw SherpaOnnxVoiceInstallError.unexpectedLayout(asset.fileName)
            }
        }

        let destination = installation.installedURL(for: asset)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: source, to: destination)
        progress(.installed(asset))
    }

    /// Deletes from the folder every top-level entry that is not the installed
    /// name of a transcription asset: the Piper voices and the other files of
    /// earlier versions. The `.staging` scratch space, which ``install(_:progress:)``
    /// manages, is left alone, and nothing is removed when this architecture
    /// has no prebuilt programs. Entries are removed with `removeItem`, which
    /// deletes a symbolic link itself and never follows it out of the folder.
    /// Best effort: an entry that cannot be removed stays and is tried again
    /// next time. Returns whether anything was removed.
    package func removeUnusedFiles() -> Bool {
        let fileManager = FileManager.default
        var removedAny = false
        for name in installation.unusedEntryNames() {
            let url = installation.directoryURL.appendingPathComponent(name)
            if (try? fileManager.removeItem(at: url)) != nil {
                removedAny = true
            }
        }
        return removedAny
    }

    /// Deletes the whole folder of the downloaded files, including voices
    /// downloaded by earlier versions. Setup does it when it finishes with
    /// voice messages disabled.
    package func removeAll() throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: installation.directoryURL.path) else {
            return
        }
        try fileManager.removeItem(at: installation.directoryURL)
    }

    /// `tar` and `bzip2` unpack the `.tar.bz2` archives; both are checked
    /// before anything is downloaded.
    static func checkUnpackingTools(fileManager: FileManager = .default) throws {
        guard SupportDirectoryArchive.locateTarExecutable(fileManager: fileManager) != nil else {
            throw SherpaOnnxVoiceInstallError.missingTool("tar")
        }
        guard bzip2Candidates.contains(where: { fileManager.isExecutableFile(atPath: $0) }) else {
            throw SherpaOnnxVoiceInstallError.missingTool("bzip2")
        }
    }

    /// Runs the blocking `tar` off the cooperative thread pool.
    static func unpack(archive: URL, into destination: URL, fileName: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    _ = try SupportDirectoryArchive.runTar(
                        ["--no-same-owner", "-xjf", archive.path, "-C", destination.path],
                        fileManager: .default
                    )
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: SherpaOnnxVoiceInstallError.extractionFailed(
                        fileName: fileName,
                        reason: error.localizedDescription
                    ))
                }
            }
        }
    }
}
