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

    func withExclusiveFileLock<T>(_ body: () throws -> T) throws -> T {
        try Self.prepareOwnerOnlyDirectory(lockURL.deletingLastPathComponent())
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw Self.errnoError() }
        defer { _ = close(descriptor) }
        // `open(..., 0600)` only governs creation, so a lock file left
        // group/other-writable by an older build keeps that mode. Tighten it
        // here too; like every other upgrade this is best effort and never
        // turns a permission quirk into a failed memory operation.
        Self.restrictIfPermissive(lockURL, to: 0o600)
        guard flock(descriptor, LOCK_EX) == 0 else {
            throw Self.errnoError()
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }

    /// Minimal envelope used only to read `graph_version` before full decoding.
    struct GraphVersionEnvelope: Decodable {
        let graphVersion: UInt32?
    }
}
