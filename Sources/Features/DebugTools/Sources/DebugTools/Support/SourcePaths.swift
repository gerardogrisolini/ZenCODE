import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Paths of source files as debug adapters see them.
///
/// Debuggers match a breakpoint's source path against the path recorded in
/// the debug symbols, often as a plain string. Compilers record different
/// forms of the same file (the logical working directory, or the real path
/// with every symlink resolved), so a breakpoint path is never rewritten
/// through symlinks: it is normalised lexically, and the other names of the
/// same file are offered to the adapter as aliases.
enum SourcePaths {
    /// Absolute form of `path`: `~` expanded, relative paths anchored to
    /// `base`, `.`, `..` and repeated slashes removed. Symlinks are not
    /// resolved and no prefix (such as `/private` on macOS) is dropped.
    static func lexical(_ path: String, relativeTo base: String) -> String {
        let expanded = path.hasPrefix("~") ? NSString(string: path).expandingTildeInPath : path
        let absolute = expanded.hasPrefix("/") ? expanded : base + "/" + expanded
        var components: [Substring] = []
        for component in absolute.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !components.isEmpty { components.removeLast() }
            default: components.append(component)
            }
        }
        return "/" + components.joined(separator: "/")
    }

    /// The distinct paths that name the same file as `path` (already lexical):
    /// `path` itself first, then its real path and, on macOS, the variants
    /// with and without `/private`. Only paths that exist and are the same
    /// file (same device and inode) are kept; a missing file has no alias.
    static func aliases(of path: String) -> [String] {
        guard let identity = identity(of: path) else { return [path] }
        var candidates = [path]
        if let real = realPath(path) { candidates.append(real) }
        #if canImport(Darwin)
        for candidate in candidates {
            if candidate.hasPrefix("/private/") {
                candidates.append(String(candidate.dropFirst("/private".count)))
            } else {
                candidates.append("/private" + candidate)
            }
        }
        #endif
        var result: [String] = []
        for candidate in candidates where !result.contains(candidate) {
            if candidate == path || Self.identity(of: candidate) == identity { result.append(candidate) }
        }
        return result
    }

    struct FileIdentity: Equatable {
        var device: UInt64
        var inode: UInt64
    }

    static func identity(of path: String) -> FileIdentity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return FileIdentity(device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(truncatingIfNeeded: info.st_ino))
    }

    /// `realpath(3)`: unlike `URL.resolvingSymlinksInPath`, it keeps `/private`.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
