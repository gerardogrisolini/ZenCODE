import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// What every ``FeatureProcessSandbox`` may write besides the workspace.
enum FeatureSandboxSharedPaths {
    /// Resolved once for the process, when its first sandbox is created and so
    /// before its first command. Resolved again for a later sandbox, they would
    /// follow a link that a command put meanwhile in the place of a cache.
    static let all = paths().map(FeatureSandboxPath.init)

    /// The one `TMPDIR` names is the last, because it can lie in any of the
    /// others (``FeatureSandboxPolicy``).
    private static func paths(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        let configured = [environment["TMPDIR"]].compactMap(\.self).filter { $0.hasPrefix("/") }
        return temporaryDirectories() + toolCaches() + configured
    }

    private static func temporaryDirectories() -> [String] {
        var paths = ["/tmp", "/var/tmp"]
        #if canImport(Darwin)
        // clang, xcrun, and the frameworks use these two whatever `TMPDIR` says.
        paths += [_CS_DARWIN_USER_TEMP_DIR, _CS_DARWIN_USER_CACHE_DIR].compactMap(userDirectory)
        #else
        // POSIX shared memory and semaphores.
        paths.append("/dev/shm")
        #endif
        return paths
    }

    /// The caches of the build tools: what a tool can build or download again.
    /// They can hold code that a tool runs later outside the sandbox, such as the
    /// packages in `_npx`. What no directory here has is programs on the `PATH`,
    /// as `~/.cargo/bin` and `~/Library/Developer/Toolchains` have, or
    /// configuration. So the `configuration` and `security` of SwiftPM are left
    /// out: `mirrors.json` decides where every project downloads its dependencies
    /// from. SwiftPM still reads them on Linux. On macOS it warns that it cannot
    /// write there, and ignores them.
    private static func toolCaches(home: String = homeDirectory()) -> [String] {
        var caches = [
            ".cache",
            ".cargo/git",
            ".cargo/registry",
            ".npm/_cacache",
            ".npm/_logs",
            ".npm/_npx"
        ]
        #if os(macOS)
        caches += [
            "Library/Caches",
            "Library/Developer/CoreSimulator",
            "Library/Developer/XCPGDevices",
            "Library/Developer/XCTestDevices",
            "Library/Developer/Xcode/DerivedData"
        ]
        #endif
        return caches.map { home + "/" + $0 }
    }

    #if os(Linux)
    /// Landlock can only allow a directory that exists, and compilers fail
    /// without this one. No other is created: a tool whose directory is missing
    /// has to run once outside the sandbox.
    static func createUserCache(home: String = homeDirectory()) {
        _ = mkdir(home + "/.cache", 0o700)
    }
    #endif

    /// The home the tools look at, which is `HOME` before the one of the account.
    private static func homeDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let configured = environment["HOME"], configured.hasPrefix("/") {
            return configured
        }
        return FileManager.default.homeDirectoryForCurrentUser.path
    }

    #if canImport(Darwin)
    private static func userDirectory(_ name: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let count = buffer.withUnsafeMutableBytes { bytes in
            confstr(name, bytes.baseAddress!.assumingMemoryBound(to: CChar.self), bytes.count)
        }
        guard count > 1, count <= buffer.count else { return nil }
        return String(decoding: buffer.prefix(count - 1), as: UTF8.self)
    }
    #endif
}

/// The Git directory that a workspace uses, when it is not inside it: without
/// it Git could not stage or commit there.
///
/// A command can write anything in the workspace, a `.git` file too, so that
/// file alone never widens the sandbox: what it names must be a Git directory
/// that already names this workspace as its worktree.
enum FeatureSandboxGitDirectory {
    /// - Parameter workspace: A real path.
    static func outside(workspace: String) -> String? {
        switch FeatureSandboxPath.kind(of: workspace + "/.git") {
        case .file:
            return commonDirectory(ofWorktree: workspace)
        case nil:
            return containingRepository(of: workspace)
        case .directory, .link, .other:
            return nil
        }
    }

    /// The `.git` of the repository that `workspace` is a part of. Only a
    /// directory: a file or a link there leads elsewhere.
    private static func containingRepository(of workspace: String) -> String? {
        for ancestor in FeatureSandboxPath.ancestors(of: workspace) {
            let candidate = FeatureSandboxPath.path(".git", in: ancestor)
            if let kind = FeatureSandboxPath.kind(of: candidate) {
                return kind == .directory && isGitDirectory(candidate) ? candidate : nil
            }
        }
        return nil
    }

    /// The directory shared by the worktrees of the repository: `<common>`, when
    /// `.git` names `<common>/worktrees/<name>` and the `gitdir` file in there
    /// names this `.git`.
    ///
    /// Git writes a real path in `gitdir`. One that goes through a link may name
    /// another worktree, which a command replaced with a link to this one. Only
    /// the links in `/` are followed, such as `/tmp` and `/var` on macOS: they are
    /// of the system, because only an administrator can create one there.
    private static func commonDirectory(ofWorktree workspace: String) -> String? {
        let link = workspace + "/.git"
        guard let contents = firstLine(of: link), contents.hasPrefix("gitdir: ") else { return nil }
        let worktree = FeatureSandboxPath(
            absolute(String(contents.dropFirst("gitdir: ".count)), from: workspace)
        ).real
        let worktrees = FeatureSandboxPath.parent(of: worktree)
        let common = FeatureSandboxPath.parent(of: worktrees)
        guard FeatureSandboxPath.components(of: worktrees).last == "worktrees",
              isGitDirectory(common),
              let named = firstLine(of: worktree + "/gitdir") else {
            return nil
        }
        let backLink = FeatureSandboxPath(absolute(named, from: worktree))
        guard backLink.real == link,
              backLink.links.allSatisfy({ FeatureSandboxPath.parent(of: $0) == "/" }) else {
            return nil
        }
        return common
    }

    /// The check of Git itself, by what every Git directory has.
    private static func isGitDirectory(_ path: String) -> Bool {
        FeatureSandboxPath.kind(of: path + "/HEAD") == .file
            && FeatureSandboxPath.kind(of: path + "/objects") == .directory
            && FeatureSandboxPath.kind(of: path + "/refs") == .directory
    }

    private static func absolute(_ path: String, from directory: String) -> String {
        path.hasPrefix("/") ? path : directory + "/" + path
    }

    private static func firstLine(of path: String) -> String? {
        guard FeatureSandboxPath.kind(of: path) == .file,
              let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        return contents.split(whereSeparator: \.isNewline).first.map(String.init)
    }
}
