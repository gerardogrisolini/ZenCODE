//
//  LocalEmbeddingModelInstaller.swift
//  ZenCODE
//
//  Downloads, verifies and installs a GGUF embedding model of
//  `LocalEmbeddingCatalog` into `LocalEmbeddingLayout`:
//
//  1. checks the free disk space before the first request;
//  2. streams the body into the staging file next to the final one
//     (`modelStagingFileURL`), resuming an earlier partial download with a
//     `Range` request; a server that answers with the whole file restarts it
//     from zero;
//  3. hashes the whole file with SHA-256 while it is written (the bytes of a
//     resumed partial file are hashed first) and checks size and digest
//     against the catalog;
//  4. renames the staging file onto the model file, atomically.
//
//  Cancelling, or losing the connection, leaves the staging file in place so
//  the next install resumes it; only a file whose digest does not match is
//  deleted. A lock on the staging file keeps two installs of the same model
//  from writing it at once.
//

import Crypto
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

package enum LocalEmbeddingModelInstallError: LocalizedError, Equatable, Sendable {
    /// A file or directory of the layout could not be prepared or written.
    case fileSystem(path: String, reason: String)
    /// Another install of the same model is writing the staging file.
    case downloadInProgress(path: String)
    /// `availableBytes` are free where `requiredBytes` are needed.
    case insufficientDiskSpace(path: String, requiredBytes: Int64, availableBytes: Int64)
    case httpStatus(Int)
    case invalidRedirect(String)
    case tooManyRedirects
    /// `416`: the server cannot serve the requested range.
    case rangeNotSatisfiable
    /// A `206` answer whose `Content-Range` does not start at the requested offset.
    case unexpectedContentRange(String)
    /// The server announced, or sent, a file of another size.
    case sizeMismatch(expectedBytes: Int64, actualBytes: Int64)
    /// The body ended early; the partial file is kept for the next attempt.
    case incompleteDownload(receivedBytes: Int64, expectedBytes: Int64)
    /// The file does not hash to the catalog digest; it was deleted.
    case checksumMismatch(expected: String, actual: String)

    package var errorDescription: String? {
        switch self {
        case let .fileSystem(path, reason):
            return "Could not write the embedding model at \(path): \(reason)"
        case let .downloadInProgress(path):
            return "Another ZenCODE process is already downloading \(path)."
        case let .insufficientDiskSpace(path, requiredBytes, availableBytes):
            return "Not enough free disk space for the embedding model in \(path): "
                + "\(Self.formatted(requiredBytes)) are needed, \(Self.formatted(availableBytes)) are free."
        case let .httpStatus(status):
            return "The embedding model download failed with HTTP status \(status)."
        case let .invalidRedirect(location):
            return "The embedding model download was redirected to an invalid or non-HTTPS location: \(location)"
        case .tooManyRedirects:
            return "The embedding model download was redirected too many times."
        case .rangeNotSatisfiable:
            return "The server cannot resume the embedding model download."
        case let .unexpectedContentRange(value):
            return "The server resumed the embedding model download at the wrong position (Content-Range: \(value))."
        case let .sizeMismatch(expectedBytes, actualBytes):
            return "The embedding model on the server has \(actualBytes) bytes instead of \(expectedBytes)."
        case let .incompleteDownload(receivedBytes, expectedBytes):
            return "The embedding model download stopped after \(Self.formatted(receivedBytes)) of "
                + "\(Self.formatted(expectedBytes)); run setup again to resume it."
        case let .checksumMismatch(expected, actual):
            return "The downloaded embedding model has SHA-256 \(actual) instead of \(expected); "
                + "it was deleted, run setup again to download it."
        }
    }

    private static func formatted(_ bytes: Int64) -> String {
        if bytes >= 1_000_000_000 {
            return String(format: "%.2f GB", Double(bytes) / 1_000_000_000)
        }
        return String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }
}

package struct LocalEmbeddingModelInstaller: Sendable {
    package enum Step: Equatable, Sendable {
        /// Hashing the `bytes` of a partial download kept from an earlier
        /// attempt, before resuming it.
        case checkingPartialDownload(bytes: Int64)
        /// `receivedBytes` of the file are on disk, out of `totalBytes`.
        /// Reported when the transfer starts, then at least every
        /// ``progressStepBytes``, and when the last byte arrives.
        case downloading(receivedBytes: Int64, totalBytes: Int64)
        /// The verified model is in place at this URL.
        case installed(URL)
    }

    /// Bytes of disk space kept free on top of what the download needs.
    package static let freeSpaceMarginBytes: Int64 = 128 * 1_024 * 1_024
    /// Granularity of the `.downloading` progress.
    package static let progressStepBytes: Int64 = 1_024 * 1_024
    /// Read size when hashing a partial download.
    static let hashReadBytes = 4 * 1_024 * 1_024

    private let layout: LocalEmbeddingLayout
    private let downloader: any LocalEmbeddingModelDownloading
    private let availableCapacity: @Sendable (URL) throws -> Int64

    /// - Parameter availableCapacity: Free bytes on the volume of a directory;
    ///   tests substitute it.
    package init(
        layout: LocalEmbeddingLayout,
        downloader: any LocalEmbeddingModelDownloading = LocalEmbeddingHTTPModelDownloader(),
        availableCapacity: @escaping @Sendable (URL) throws -> Int64 = { try LocalEmbeddingModelInstaller.volumeAvailableCapacity(at: $0) }
    ) {
        self.layout = layout
        self.downloader = downloader
        self.availableCapacity = availableCapacity
    }

    /// Installs `model` unless it already is, and returns its file URL. Throws
    /// `LocalEmbeddingModelInstallError`, a transport error
    /// (`RemoteTransportError`), or `CancellationError`; the partial download
    /// stays for the next call except after a checksum mismatch.
    @discardableResult
    package func install(
        _ model: LocalEmbeddingModel,
        progress: @Sendable (Step) -> Void = { _ in }
    ) async throws -> URL {
        let modelURL = layout.modelFileURL(for: model)
        if layout.isModelInstalled(model) {
            progress(.installed(modelURL))
            return modelURL
        }
        let directory = layout.modelDirectory(for: model)
        do {
            try layout.createDirectories()
            try layout.createPrivateDirectoryChain(to: directory)
        } catch {
            throw LocalEmbeddingModelInstallError.fileSystem(path: directory.path, reason: error.localizedDescription)
        }

        let stagingURL = layout.modelStagingFileURL(for: model)
        let staging = try StagingFile(url: stagingURL)
        defer { staging.release() }

        try await download(model, into: staging, progress: progress)

        do {
            try staging.handle.synchronize()
        } catch {
            throw LocalEmbeddingModelInstallError.fileSystem(path: stagingURL.path, reason: error.localizedDescription)
        }
        // Same directory, so the model file appears complete or not at all.
        guard rename(stagingURL.path, modelURL.path) == 0 else {
            throw LocalEmbeddingModelInstallError.fileSystem(
                path: modelURL.path,
                reason: String(cString: strerror(errno))
            )
        }
        progress(.installed(modelURL))
        return modelURL
    }

    // MARK: Download

    private func download(
        _ model: LocalEmbeddingModel,
        into staging: StagingFile,
        progress: @Sendable (Step) -> Void
    ) async throws {
        let path = staging.url.path
        var existing = try staging.size()
        if existing > model.sizeBytes {
            try staging.truncate()
            existing = 0
        }

        let required = model.sizeBytes - existing + Self.freeSpaceMarginBytes
        let directory = staging.url.deletingLastPathComponent()
        let available = try availableCapacity(directory)
        guard available >= required else {
            throw LocalEmbeddingModelInstallError.insufficientDiskSpace(
                path: directory.path,
                requiredBytes: required,
                availableBytes: available
            )
        }

        var hasher = SHA256()
        if existing > 0 {
            progress(.checkingPartialDownload(bytes: existing))
            hasher = try staging.hashPrefix(length: existing)
        }
        var written = existing

        // A range the server cannot serve restarts the download once from zero.
        var restartedAfterRange = false
        while written < model.sizeBytes {
            var lastReported: Int64 = -1
            func report() {
                if written == model.sizeBytes || lastReported < 0 || written - lastReported >= Self.progressStepBytes {
                    lastReported = written
                    progress(.downloading(receivedBytes: written, totalBytes: model.sizeBytes))
                }
            }
            do {
                try await downloader.download(
                    model.downloadURL,
                    from: written,
                    onStart: { start in
                        if let total = start.totalBytes, total != model.sizeBytes {
                            throw LocalEmbeddingModelInstallError.sizeMismatch(
                                expectedBytes: model.sizeBytes,
                                actualBytes: total
                            )
                        }
                        if start.offset != written {
                            guard start.offset == 0 else {
                                throw LocalEmbeddingModelInstallError.unexpectedContentRange("bytes \(start.offset)-")
                            }
                            // The server sends the whole file: start over.
                            try staging.truncate()
                            hasher = SHA256()
                            written = 0
                        }
                        report()
                    },
                    onChunk: { chunk in
                        let end = written + Int64(chunk.count)
                        guard end <= model.sizeBytes else {
                            throw LocalEmbeddingModelInstallError.sizeMismatch(
                                expectedBytes: model.sizeBytes,
                                actualBytes: end
                            )
                        }
                        do {
                            try staging.handle.write(contentsOf: chunk)
                        } catch {
                            throw LocalEmbeddingModelInstallError.fileSystem(path: path, reason: error.localizedDescription)
                        }
                        hasher.update(data: chunk)
                        written = end
                        report()
                    }
                )
            } catch LocalEmbeddingModelInstallError.rangeNotSatisfiable where written > 0 && !restartedAfterRange {
                restartedAfterRange = true
                try staging.truncate()
                hasher = SHA256()
                written = 0
                continue
            }
            guard written == model.sizeBytes else {
                throw LocalEmbeddingModelInstallError.incompleteDownload(
                    receivedBytes: written,
                    expectedBytes: model.sizeBytes
                )
            }
        }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == model.sha256.lowercased() else {
            try? FileManager.default.removeItem(at: staging.url)
            throw LocalEmbeddingModelInstallError.checksumMismatch(expected: model.sha256, actual: digest)
        }
    }

    // MARK: Disk space

    /// Bytes available to an unprivileged user on the volume of `url`
    /// (`statvfs`: `f_bavail` blocks of `f_frsize` bytes).
    package static func volumeAvailableCapacity(at url: URL) throws -> Int64 {
        var info = statvfs()
        guard statvfs(url.path, &info) == 0 else {
            throw LocalEmbeddingModelInstallError.fileSystem(path: url.path, reason: String(cString: strerror(errno)))
        }
        let (bytes, overflow) = UInt64(info.f_bavail).multipliedReportingOverflow(by: UInt64(info.f_frsize))
        return overflow ? Int64.max : Int64(clamping: bytes)
    }
}

/// The open, locked staging file of one install.
private final class StagingFile: @unchecked Sendable {
    let url: URL
    let handle: FileHandle

    /// Opens (or creates, mode 0600) the staging file for reading and writing
    /// without following a symbolic link, and takes an exclusive `flock` on it.
    init(url: URL) throws {
        self.url = url
        let path = url.path
        if let attributes = try? FileManager.default.attributesOfItem(atPath: path),
           attributes[.type] as? FileAttributeType != FileAttributeType.typeRegular {
            throw LocalEmbeddingModelInstallError.fileSystem(path: path, reason: "it exists and is not a regular file")
        }
        let descriptor = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw LocalEmbeddingModelInstallError.fileSystem(path: path, reason: String(cString: strerror(errno)))
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            _ = close(descriptor)
            if code == EWOULDBLOCK {
                throw LocalEmbeddingModelInstallError.downloadInProgress(path: path)
            }
            throw LocalEmbeddingModelInstallError.fileSystem(path: path, reason: String(cString: strerror(code)))
        }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// Size of the file; leaves the file position at its end.
    func size() throws -> Int64 {
        do {
            return Int64(try handle.seekToEnd())
        } catch {
            throw LocalEmbeddingModelInstallError.fileSystem(path: url.path, reason: error.localizedDescription)
        }
    }

    /// Empties the file and moves the file position to its start.
    func truncate() throws {
        do {
            try handle.truncate(atOffset: 0)
        } catch {
            throw LocalEmbeddingModelInstallError.fileSystem(path: url.path, reason: error.localizedDescription)
        }
    }

    /// SHA-256 state of the first `length` bytes; leaves the file position
    /// at `length`. Stops when the calling task is cancelled.
    func hashPrefix(length: Int64) throws -> SHA256 {
        var hasher = SHA256()
        do {
            try handle.seek(toOffset: 0)
            var remaining = length
            while remaining > 0 {
                try Task.checkCancellation()
                let count = Int(min(remaining, Int64(LocalEmbeddingModelInstaller.hashReadBytes)))
                guard let data = try handle.read(upToCount: count), !data.isEmpty else {
                    throw LocalEmbeddingModelInstallError.fileSystem(path: url.path, reason: "the file is shorter than expected")
                }
                hasher.update(data: data)
                remaining -= Int64(data.count)
            }
        } catch let error as LocalEmbeddingModelInstallError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LocalEmbeddingModelInstallError.fileSystem(path: url.path, reason: error.localizedDescription)
        }
        return hasher
    }

    /// Closes the file, which releases the lock.
    func release() {
        try? handle.close()
    }
}
