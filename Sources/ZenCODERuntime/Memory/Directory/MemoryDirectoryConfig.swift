//
//  MemoryDirectoryConfig.swift
//  ZenCODE
//
//  Configuration of the shared, network-free memory directory: where the JSONL
//  logs live and which device writes them.
//

import Foundation

/// Location of the shared memory directory and the identity of the device that
/// appends to it.
///
/// Every device only ever writes its own `log-<deviceId>.jsonl`, so a directory
/// synchronized by an external tool (Syncthing, iCloud Drive, a network share)
/// never has two writers on the same file. `directory` accepts a leading `~`,
/// which is expanded by `resolvedDirectoryURL` and by the store.
package struct MemoryDirectoryConfig: Sendable, Equatable {
    /// Base directory of the shared memory, for example
    /// `~/Syncthing/zencode-memory`. A leading `~` is expanded on use.
    package var directory: String

    /// Stable identity of this device, for example `macbook-a1b2`. It names the
    /// only log file this device writes.
    package var deviceId: String

    package init(
        directory: String,
        deviceId: String = MemoryDirectoryConfig.generateDeviceId()
    ) {
        self.directory = directory
        self.deviceId = deviceId
    }

    /// The configured directory as an absolute file URL, with `~` expanded.
    package var resolvedDirectoryURL: URL {
        URL(
            fileURLWithPath: (directory as NSString).expandingTildeInPath,
            isDirectory: true
        )
    }

    /// Normalizes a user-supplied directory: surrounding whitespace is trimmed,
    /// a leading `~` is expanded, and an empty result becomes `nil`.
    package static func normalizedDirectory(_ directory: String) -> String? {
        let trimmed = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return expanded.isEmpty ? nil : expanded
    }

    /// Filters a device identifier down to the characters allowed in a file
    /// name. Returns `nil` when nothing usable remains.
    package static func sanitizedDeviceId(_ deviceId: String) -> String? {
        sanitizedPathComponent(deviceId)
    }

    /// Generates a device identifier from the host name plus four random
    /// hexadecimal digits, for example `macbook-a1b2`.
    ///
    /// The host part falls back to `device` when the machine name has no
    /// usable characters, so the result always passes `sanitizedDeviceId`.
    package static func generateDeviceId() -> String {
        let hostLabel = ProcessInfo.processInfo.hostName
            .split(separator: ".")
            .first
            .map(String.init) ?? ""
        let sanitizedHost = hostLabel.lowercased().filter { character in
            character.isASCII
                && (character.isLetter || character.isNumber || character == "-")
        }
        let host = sanitizedHost.isEmpty ? "device" : sanitizedHost
        let suffix = String(format: "%04x", UInt16.random(in: UInt16.min...UInt16.max))
        return "\(host)-\(suffix)"
    }

    // MARK: - Shared Sanitization

    /// The only characters allowed in a directory component derived from an
    /// identifier, so a log path can never escape the memory directory.
    private static let allowedPathCharacters: Set<Character> = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"
    )

    /// Keeps the allowed identifier characters and drops every other character.
    /// Returns `nil` when the input has no allowed character left.
    static func sanitizedPathComponent(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let sanitized = trimmed.filter { allowedPathCharacters.contains($0) }
        return sanitized.isEmpty ? nil : sanitized
    }
}
