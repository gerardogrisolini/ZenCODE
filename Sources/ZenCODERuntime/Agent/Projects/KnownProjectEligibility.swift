//
//  KnownProjectEligibility.swift
//  ZenCODE
//
//  Which folders may be a known project.
//

import Foundation

/// Decides which folders the registry of known projects accepts, when a
/// session registers its working directory and again when the registry is
/// read. A folder is eligible when it is an existing directory that is neither
/// the support directory nor inside it, and neither a temporary directory nor
/// inside one.
///
/// Every comparison uses both the standardized path and the path with symbolic
/// links resolved, on both sides, so `/tmp` and `/private/tmp` are the same
/// folder whichever spelling a session was launched with.
struct KnownProjectEligibility {
    /// The temporary roots checked instead of the system ones, `nil` outside
    /// tests. Task-local, so tests that run in parallel never see each
    /// other's roots.
    @TaskLocal private static var temporaryRootsOverride: [String]?

    /// Runs `operation` with `roots` as the only temporary directories, so
    /// tests whose folders live under the real temporary directory can still
    /// register them.
    static func withTemporaryRoots<T>(
        _ roots: [String],
        operation: () throws -> T
    ) rethrows -> T {
        try $temporaryRootsOverride.withValue(roots, operation: operation)
    }

    static func withTemporaryRoots<T>(
        _ roots: [String],
        operation: () async throws -> T
    ) async rethrows -> T {
        try await $temporaryRootsOverride.withValue(roots) {
            try await operation()
        }
    }

    /// Every spelling of the folders no project may be or live in.
    private let excludedRoots: [String]

    /// Captures the exclusions in force now: the support directory and the
    /// temporary directories.
    init(fileManager: FileManager = .default) {
        var roots = [AppStorageDirectory.appSupportDirectoryURL(fileManager: fileManager).path]
        roots += Self.temporaryRootsOverride ?? [
            NSTemporaryDirectory(),
            fileManager.temporaryDirectory.path,
            "/tmp",
            "/private/tmp",
            "/var/tmp",
            "/private/var/tmp",
            "/var/folders",
            "/private/var/folders"
        ]
        excludedRoots = roots.flatMap(Self.spellings(ofPath:))
    }

    /// Whether `directory` is an existing directory outside every excluded
    /// root.
    func isEligible(_ directory: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }
        return !Self.spellings(ofPath: directory.path).contains { spelling in
            excludedRoots.contains { Self.path(spelling, isEqualToOrInside: $0) }
        }
    }

    /// The standardized path and the one with symbolic links resolved.
    private static func spellings(ofPath path: String) -> [String] {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL
        let resolved = standardized.resolvingSymlinksInPath().path
        return resolved == standardized.path ? [resolved] : [standardized.path, resolved]
    }

    private static func path(_ path: String, isEqualToOrInside root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }
}
