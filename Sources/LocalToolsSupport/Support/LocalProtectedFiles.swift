//
//  LocalProtectedFiles.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import FeatureKit
import Foundation

/// How a tool touches a path.
public enum LocalPathAccess: Sendable {
    /// Reads, writes, or creates what the path leads to, through a symlink too.
    case contents
    /// Removes, moves, or replaces the entry itself, with everything in it: of a
    /// symlink, only the link.
    case entry
}

/// The files of one directory that no local tool may read, search, change, move,
/// or delete, whatever path leads to them: a symlink, a hard link, another letter
/// case. The refusal is not a consent, so nothing can approve it.
///
/// The host binds ``current`` around a call, and the tools consult it where they
/// resolve their paths, so no spelling of an argument escapes it.
public struct LocalProtectedFiles: Sendable {
    /// `nil`, the default, protects nothing.
    @TaskLocal public static var current: LocalProtectedFiles?

    private let isProtectedName: @Sendable (String) -> Bool
    /// The directory, resolved and folded, and its identity when it exists.
    private let directory: String
    private let directoryIdentity: LocalPathResolution.FileIdentity?
    /// The protected files that exist, wherever another path to them is.
    private let files: Set<LocalPathResolution.FileIdentity>
    /// The directories and links that lead to the directory, which included: to
    /// remove or replace one is to do it to the files.
    private let containers: Set<String>
    private let containerIdentities: Set<LocalPathResolution.FileIdentity>

    /// `isProtectedName` receives the names in `directory` in lower case.
    public init(directory: URL, isProtectedName: @escaping @Sendable (String) -> Bool) {
        var containers: Set<String> = ["/"]
        let resolved = LocalPathResolution.resolved(
            directory.standardizedFileURL.path,
            followingLastLink: true
        ) { containers.insert($0) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: resolved)) ?? []
        self.isProtectedName = isProtectedName
        self.directory = LocalPathResolution.folded(resolved)
        directoryIdentity = LocalPathResolution.FileIdentity(resolved)
        files = Set(names.filter { isProtectedName(LocalPathResolution.folded($0)) }.compactMap {
            LocalPathResolution.FileIdentity(resolved + "/" + $0)
        })
        containerIdentities = Set(containers.compactMap {
            LocalPathResolution.FileIdentity($0, followingLastLink: false)
        })
        self.containers = Set(containers.map(LocalPathResolution.folded))
    }

    /// Throws when `access` to `url` would touch a protected file.
    public func check(_ url: URL, _ access: LocalPathAccess) throws {
        if covers(url.path, access) {
            throw LocalProtectedFileError(path: url.path, isContainer: false)
        }
        if access == .entry, isContainer(url.path) {
            throw LocalProtectedFileError(path: url.path, isContainer: true)
        }
    }

    func covers(_ path: String, _ access: LocalPathAccess = .contents) -> Bool {
        let followsLastLink = access == .contents
        if let identity = LocalPathResolution.FileIdentity(path, followingLastLink: followsLastLink),
           files.contains(identity) {
            return true
        }
        // By name too, for a file that does not exist yet, or a path under it.
        let components = LocalPathResolution.components(
            of: LocalPathResolution.resolved(path, followingLastLink: followsLastLink)
        )
        return components.indices.contains { index in
            isProtectedName(LocalPathResolution.folded(components[index]))
                && LocalPathResolution.isSameDirectory(
                    LocalPathResolution.path(of: components[..<index]),
                    foldedPath: directory,
                    identity: directoryIdentity
                )
        }
    }

    private func isContainer(_ path: String) -> Bool {
        if let identity = LocalPathResolution.FileIdentity(path, followingLastLink: false),
           containerIdentities.contains(identity) {
            return true
        }
        return containers.contains(
            LocalPathResolution.folded(LocalPathResolution.resolved(path, followingLastLink: false))
        )
    }
}

/// The refusal of a call that would touch a protected file.
public struct LocalProtectedFileError: LocalizedError, Sendable {
    let path: String
    let isContainer: Bool

    public var errorDescription: String? {
        let reason = isContainer
            ? "\(path) contains ZenCODE's own settings, credentials, and saved approvals: local tools cannot move, replace, or delete it."
            : "\(path) holds ZenCODE's own settings, credentials, or saved approvals: local tools cannot read, search, or change it."
        return reason + " No approval can allow this. Ask the user to run `zen --setup`, or to make the change themselves."
    }
}

extension LocalToolsSupport {
    /// `path` as `context` resolves it, refused when it leads to a protected file.
    /// Every local tool gets its paths from here.
    static func resolve(
        _ path: String,
        for access: LocalPathAccess = .contents,
        context: FeatureContext
    ) throws -> URL {
        // A NUL ends the path for the system, so another path would be checked.
        guard !path.utf8.contains(0) else {
            throw LocalToolsFeatureError.permissionDenied("A path cannot contain a NUL character.")
        }
        let url = context.resolvePath(path)
        try LocalProtectedFiles.current?.check(url, access)
        return url
    }
}
