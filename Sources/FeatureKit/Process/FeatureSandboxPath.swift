import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Where an absolute path really leads: the form in which the system that
/// enforces a sandbox compares paths. Every link is followed, `/tmp` becomes
/// `/private/tmp` on macOS, and each name has the letter case the file system
/// stores. A part that does not exist is appended as it is written.
struct FeatureSandboxPath {
    let real: String

    /// Every name met on the way, links included, as real paths. Who can replace
    /// one of them decides where the path leads next time.
    let entries: [String]

    /// Those of ``entries`` that are links.
    let links: [String]

    /// Beyond this many links the path is a loop, which no system call follows.
    private static let maximumLinks = 40

    init(_ path: String) {
        var real = "/"
        var entries: [String] = []
        var links: [String] = []
        var pending = Array(Self.components(of: path).reversed())
        while let name = pending.popLast() {
            if name == ".." {
                real = Self.parent(of: real)
                continue
            }
            let entry = Self.stored(Self.path(name, in: real))
            entries.append(entry)
            if links.count < Self.maximumLinks, let target = Self.linkTarget(at: entry) {
                links.append(entry)
                if target.utf8.first == Self.slash {
                    real = "/"
                }
                pending.append(contentsOf: Self.components(of: target).reversed())
            } else {
                real = entry
            }
        }
        self.real = real
        self.entries = entries
        self.links = links
    }

    private static let slash = UInt8(ascii: "/")

    /// Split on bytes, as the file system does: a name that starts with a
    /// combining mark makes one `Character` with the slash before it.
    static func components(of path: String) -> [String] {
        path.utf8.split(separator: slash)
            .map { String(decoding: $0, as: UTF8.self) }
            .filter { $0 != "." }
    }

    static func path(_ name: String, in directory: String) -> String {
        directory == "/" ? "/" + name : directory + "/" + name
    }

    static func parent(of path: String) -> String {
        "/" + components(of: path).dropLast().joined(separator: "/")
    }

    /// The directories above `path`, the nearest first.
    static func ancestors(of path: String) -> [String] {
        path == "/" ? [] : Array(sequence(first: parent(of: path)) { $0 == "/" ? nil : parent(of: $0) })
    }

    /// Whether `path` is `directory` or lies under it, both real.
    static func isPath(_ path: String, insideOrEqualTo directory: String) -> Bool {
        directory == "/"
            || path.utf8.elementsEqual(directory.utf8)
            || path.utf8.starts(with: (directory + "/").utf8)
    }

    enum Kind {
        case directory, file, link, other
    }

    /// What is at `path` itself, without following a link.
    static func kind(of path: String) -> Kind? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return switch info.st_mode & S_IFMT {
        case S_IFDIR: .directory
        case S_IFREG: .file
        case S_IFLNK: .link
        default: .other
        }
    }

    /// `entry` with the letter case it is stored with, and without the volume
    /// prefix (`/System/Volumes/Data`) that macOS hides.
    private static func stored(_ entry: String) -> String {
        #if canImport(Darwin)
        let descriptor = open(entry, O_EVTONLY | O_SYMLINK | O_CLOEXEC)
        guard descriptor >= 0 else { return entry }
        defer { _ = close(descriptor) }
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return entry }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        #else
        return entry
        #endif
    }

    private static func linkTarget(at path: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4_097)
        let count = buffer.withUnsafeMutableBytes { bytes in
            readlink(path, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), bytes.count)
        }
        guard count > 0 else { return nil }
        return String(decoding: buffer.prefix(count), as: UTF8.self)
    }
}
