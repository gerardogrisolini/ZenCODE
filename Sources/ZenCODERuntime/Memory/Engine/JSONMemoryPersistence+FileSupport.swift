//
//  JSONMemoryPersistence+FileSupport.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
// MemberImportVisibility credits the C struct `stat` to CoreFoundation or to
// CDispatch depending on the build configuration: import both.
import CoreFoundation
import CDispatch
import Glibc
#endif

extension JSONMemoryPersistence {
    /// Clears every mode bit outside `allowed`. Never adds a bit, never throws:
    /// a store that cannot be tightened (foreign owner, read-only mount) must
    /// still be readable.
    @discardableResult
    static func restrictIfPermissive(_ url: URL, to allowed: Int) -> Bool {
        let fileManager = FileManager.default
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let current = (attributes[.posixPermissions] as? NSNumber)?.intValue else {
            return false
        }
        let restricted = current & allowed
        guard restricted != current else { return false }
        return (try? fileManager.setAttributes(
            [.posixPermissions: restricted],
            ofItemAtPath: url.path
        )) != nil
    }

    static func errnoError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    /// Attempts to take a lock whose directory keeps being deleted meanwhile.
    /// Each one is lost to a deletion that completed while this process waited,
    /// so the bound only keeps an unusable file system from looping forever.
    private static let lockAttempts = 100

    /// Runs `body` while holding the graph's exclusive lock, creating the
    /// directory and the lock file when they are missing.
    func withExclusiveFileLock<T>(_ body: () throws -> T) throws -> T {
        for _ in 0..<Self.lockAttempts {
            try Self.prepareOwnerOnlyDirectory(lockURL.deletingLastPathComponent())
            guard let descriptor = try lockedDescriptor() else { continue }
            defer { Self.unlock(descriptor) }
            return try body()
        }
        throw POSIXError(.EAGAIN)
    }

    /// Deletes the graph's whole directory, every file in it included, in
    /// agreement with the other processes that use the graph.
    ///
    /// The directory is renamed away while the lock is held, so no transaction is
    /// running, and the graph, its vectors and its lock disappear in one step:
    /// nobody can take a new lock next to a graph that is only half deleted. A
    /// process waiting for the lock then finds that it is no longer the one at
    /// that path (see `lockedDescriptor`). The renamed directory stays next to the
    /// others if its removal fails or is interrupted, where setup still lists it.
    /// A directory that does not exist is already deleted.
    package func deleteDirectory() async throws {
        let directory = url.deletingLastPathComponent()
        let detached = directory.deletingLastPathComponent().appendingPathComponent(
            ".\(UUID().uuidString).deleting",
            isDirectory: true
        )
        for _ in 0..<Self.lockAttempts {
            guard FileManager.default.fileExists(atPath: directory.path) else { return }
            guard let descriptor = try lockedDescriptor() else { continue }
            defer { Self.unlock(descriptor) }
            guard rename(directory.path, detached.path) == 0 else { throw Self.errnoError() }
            forgetDurableCopies()
            try FileManager.default.removeItem(at: detached)
            return
        }
        throw POSIXError(.EAGAIN)
    }

    /// Removes the directory when the lock is all it holds: what taking the lock
    /// leaves where a deleted graph was. The caller holds the lock. Best effort:
    /// `rmdir` refuses a directory in which another process has just made its own.
    func removeDirectoryHoldingOnlyTheLock() {
        let directory = lockURL.deletingLastPathComponent()
        let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        guard names == [lockURL.lastPathComponent] else { return }
        _ = unlink(lockURL.path)
        _ = rmdir(directory.path)
    }

    /// Opens the lock file and waits for its exclusive lock. `nil` when the lock
    /// was deleted with its directory in the meantime: the inode held here is then
    /// no longer the one the other processes lock, so it protects nothing and the
    /// caller has to start again.
    private func lockedDescriptor() throws -> Int32? {
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else {
            // The directory was deleted just before the file could be created.
            if errno == ENOENT { return nil }
            throw Self.errnoError()
        }
        // `open(..., 0600)` only governs creation, so a lock file left
        // group/other-writable by an older build keeps that mode. Tighten it
        // here too; like every other upgrade this is best effort and never
        // turns a permission quirk into a failed memory operation.
        Self.restrictIfPermissive(lockURL, to: 0o600)
        guard flock(descriptor, LOCK_EX) == 0 else {
            let error = Self.errnoError()
            _ = close(descriptor)
            throw error
        }
        // The open descriptor keeps its inode number from being reused, so equal
        // numbers do mean the same file.
        var held = stat()
        var current = stat()
        guard fstat(descriptor, &held) == 0,
              stat(lockURL.path, &current) == 0,
              held.st_dev == current.st_dev,
              held.st_ino == current.st_ino else {
            Self.unlock(descriptor)
            return nil
        }
        return descriptor
    }

    private static func unlock(_ descriptor: Int32) {
        _ = flock(descriptor, LOCK_UN)
        _ = close(descriptor)
    }

    /// Minimal envelope used only to read `graph_version` before full decoding.
    struct GraphVersionEnvelope: Decodable {
        let graphVersion: UInt32?
    }
}
