//
//  LocalPathResolution.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Where an absolute path leads once its symlinks are followed, for the
/// decisions taken before a file is touched.
///
/// `URL.resolvingSymlinksInPath()` returns a path that does not exist as it is,
/// symlinks included, so a file about to be created through a symlinked
/// directory, or through a link whose target is missing, would look as if it
/// stayed where it is written. Here the part that does not exist is only
/// appended to the part that does.
public enum LocalPathResolution {
    /// The device and inode of a file, equal for every path that leads to it: a
    /// hard link, another letter case, a mount seen from two places.
    struct FileIdentity: Hashable {
        let device: UInt64
        let inode: UInt64

        /// `nil` when nothing can be read at `path`. A link in the last component
        /// is followed only when `followingLastLink` is true.
        init?(_ path: String, followingLastLink: Bool = true) {
            var info = stat()
            let status = followingLastLink ? stat(path, &info) : lstat(path, &info)
            guard status == 0 else { return nil }
            device = UInt64(truncatingIfNeeded: info.st_dev)
            inode = UInt64(truncatingIfNeeded: info.st_ino)
        }
    }

    /// Beyond this many links the path is a loop, which no system call follows.
    private static let maximumLinks = 40

    /// `path`, absolute, with every symlink resolved. The last component is
    /// resolved too, unless `followingLastLink` is false: an operation on the
    /// entry itself, such as a deletion, does not go through a link.
    public static func resolved(_ path: String, followingLastLink: Bool = true) -> String {
        resolved(path, followingLastLink: followingLastLink) { _ in }
    }

    /// Like ``resolved(_:followingLastLink:)``, passing to `visit` every entry met
    /// on the way: the directories that lead to the result and the links followed.
    static func resolved(
        _ path: String,
        followingLastLink: Bool,
        visit: (String) -> Void
    ) -> String {
        var resolved: [String] = []
        var pending = Array(components(of: path).reversed())
        var links = 0
        while let component = pending.popLast() {
            if component == ".." {
                _ = resolved.popLast()
                continue
            }
            let entry = self.path(of: resolved + [component])
            visit(canonicalAlias(of: entry))
            if followingLastLink || !pending.isEmpty, links < maximumLinks, let target = linkTarget(at: entry) {
                links += 1
                if target.utf8.first == slash {
                    resolved = []
                }
                pending.append(contentsOf: components(of: target).reversed())
                continue
            }
            resolved.append(component)
        }
        return canonicalAlias(of: self.path(of: resolved))
    }

    /// Whether `path` is `directory` or lies under it, both already resolved. An
    /// existing directory is compared by identity too, which finds it under
    /// another letter case where the file system ignores it. With
    /// `ignoringLetterCase` the names are compared so everywhere: a wrong yes must
    /// then only be able to refuse or to ask, never to allow.
    public static func isPath(
        _ path: String,
        insideOrEqualTo directory: String,
        ignoringLetterCase: Bool
    ) -> Bool {
        let identity = FileIdentity(directory)
        let foldedDirectory = folded(directory)
        return sequence(first: path) { $0 == "/" ? nil : parent(of: $0) }.contains { ancestor in
            ignoringLetterCase
                ? isSameDirectory(ancestor, foldedPath: foldedDirectory, identity: identity)
                : ancestor.utf8.elementsEqual(directory.utf8)
                    || (identity != nil && FileIdentity(ancestor) == identity)
        }
    }

    static func isSameDirectory(_ path: String, foldedPath: String, identity: FileIdentity?) -> Bool {
        folded(path) == foldedPath || (identity != nil && FileIdentity(path) == identity)
    }

    private static let slash = UInt8(ascii: "/")

    /// The names in `path`. Split on bytes, as the file system does: a name that
    /// starts with a combining mark makes one `Character` with the slash before it.
    static func components(of path: String) -> [String] {
        path.utf8.split(separator: slash)
            .map { String(decoding: $0, as: UTF8.self) }
            .filter { $0 != "." }
    }

    static func path(of components: some Collection<String>) -> String {
        "/" + components.joined(separator: "/")
    }

    static func parent(of path: String) -> String {
        Self.path(of: components(of: path).dropLast())
    }

    /// `name` as a file system that ignores letter case compares it. Through the
    /// upper case, so that characters with the same upper case (`s` and `ſ`) are
    /// the same letter.
    static func folded(_ name: String) -> String {
        name.uppercased().lowercased()
    }

    /// `path` without the `/private` that macOS puts behind `/tmp`, `/var`, and
    /// `/etc`, the form Foundation gives to these paths, but whether or not the
    /// file exists.
    public static func canonicalAlias(of path: String) -> String {
        #if canImport(Darwin)
        let prefix = "/private"
        guard path.hasPrefix(prefix + "/") else { return path }
        let alias = String(path.dropFirst(prefix.count))
        return ["/tmp", "/var", "/etc"].contains { alias == $0 || alias.hasPrefix($0 + "/") } ? alias : path
        #else
        return path
        #endif
    }

    private static func linkTarget(at path: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4097)
        let count = buffer.withUnsafeMutableBytes { bytes in
            readlink(path, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), bytes.count)
        }
        guard count > 0 else { return nil }
        return String(decoding: buffer.prefix(count), as: UTF8.self)
    }
}
