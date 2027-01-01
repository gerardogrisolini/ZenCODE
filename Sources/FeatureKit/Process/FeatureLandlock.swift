#if os(Linux)
import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The Landlock restrictions of a ``FeatureProcessSandbox``, which a process
/// puts on itself and on everything it starts.
///
/// Landlock has only rules that allow, and a rule on a directory covers all it
/// contains. So a directory that contains the support directory, such as the
/// home when it is the workspace, gets no rule of its own: each entry that is in
/// it when the command starts gets one, except the support directory. **New
/// files directly in that directory are therefore refused**, and its entries
/// cannot be renamed or removed, while their contents stay writable. Seatbelt
/// has no such limit.
enum FeatureLandlock {
    /// The first version that covers the truncation of a file. With an older one
    /// a command could empty any file of the user.
    private static let minimumVersion = 3

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Why this system cannot confine a command, or `nil` when it can.
    static func unavailabilityReason() -> String? {
        let version = systemCall(.createRuleset, 0, 0, Flag.createRulesetVersion)
        if version >= minimumVersion {
            return nil
        }
        let found = version > 0
            ? "This kernel has version \(version)."
            : "This kernel does not provide it (\(String(cString: strerror(errno))))."
        return "It needs Landlock version \(minimumVersion), that is Linux 6.2 or later with Landlock enabled. \(found)"
    }

    /// Restricts the calling thread, for good: to be followed by `exec`.
    static func restrict(to policy: FeatureSandboxPolicy) throws {
        if let reason = unavailabilityReason() {
            throw Failure(errorDescription: reason)
        }
        // `struct landlock_ruleset_attr`, up to its first field: the network is
        // for ``FeatureNetworkNamespace``, and the other scopes stay free.
        var handledAccess = Access.write
        let ruleset = withUnsafePointer(to: &handledAccess) { attributes in
            systemCall(.createRuleset, Int(bitPattern: attributes), MemoryLayout<UInt64>.size, 0)
        }
        guard ruleset >= 0 else { throw failure("create the Landlock rules") }
        defer { _ = close(Int32(ruleset)) }

        let rules = Rules(ruleset: ruleset, policy: policy)
        policy.writablePaths.forEach { rules.allow($0) }
        policy.workspacesInSupportDirectory.forEach { rules.allowAll(in: $0) }
        devices.forEach { rules.allowAll(in: $0) }

        guard processControl(Flag.setNoNewPrivileges, 1, 0, 0, 0) == 0 else {
            throw failure("give up new privileges")
        }
        guard systemCall(.restrictSelf, ruleset, 0, 0) == 0 else {
            throw failure("apply the Landlock rules")
        }
    }

    /// What the last system call reports, for a `step` that did not succeed.
    static func failure(_ step: String) -> Failure {
        Failure(errorDescription: "Could not \(step): \(String(cString: strerror(errno))).")
    }

    /// The terminals and the devices that discard what they receive.
    private static let devices = [
        "/dev/full", "/dev/null", "/dev/ptmx", "/dev/pts", "/dev/tty", "/dev/zero"
    ]

    // MARK: - Rules

    /// What changes a file system. What is not listed here stays free, such as
    /// reading and starting programs.
    private enum Access {
        private static let writeFile: UInt64 = 1 << 1
        /// Removing and creating entries of every kind, moving and linking them
        /// between directories.
        private static let changeDirectory: UInt64 = (4 ... 13).reduce(0) { $0 | 1 << UInt64($1) }
        private static let truncate: UInt64 = 1 << 14

        static let file = writeFile | truncate
        static let write = file | changeDirectory
    }

    /// The rules added to a ruleset. A path that cannot be opened gets none, so
    /// it is not writable: most tool caches do not exist.
    private struct Rules {
        let ruleset: Int
        let supportDirectory: String
        let supportIdentity: Identity?
        /// The directories above the support directory and above each link that
        /// leads to it. By identity, which finds them through any mount.
        let guardedDirectories: Set<Identity>

        init(ruleset: Int, policy: FeatureSandboxPolicy) {
            self.ruleset = ruleset
            supportDirectory = policy.supportDirectory
            supportIdentity = Identity(policy.supportDirectory)
            guardedDirectories = Set(
                policy.supportDirectoryEntries
                    .flatMap(FeatureSandboxPath.ancestors(of:))
                    .compactMap(Identity.init)
            )
        }

        /// Allows `path`, without the support directory if it is in there.
        func allow(_ path: String) {
            guard let identity = Identity(path),
                  identity != supportIdentity,
                  path != supportDirectory else {
                return
            }
            guard guardedDirectories.contains(identity) else {
                allowAll(in: path)
                return
            }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            names.forEach { allow(FeatureSandboxPath.path($0, in: path)) }
        }

        func allowAll(in path: String) {
            // A link opens nothing: paths are real, so one found here took the
            // place of a directory.
            var how = OpenHow(flags: Flag.openPath | UInt64(O_CLOEXEC), mode: 0, resolve: Flag.resolveNoSymlinks)
            let descriptor = path.withCString { name in
                withUnsafePointer(to: &how) { how in
                    systemCall(
                        .openat2,
                        Int(AT_FDCWD),
                        Int(bitPattern: name),
                        Int(bitPattern: how),
                        MemoryLayout<OpenHow>.size
                    )
                }
            }
            guard descriptor >= 0 else { return }
            defer { _ = close(Int32(descriptor)) }
            var info = stat()
            guard fstat(Int32(descriptor), &info) == 0 else { return }
            let access = info.st_mode & S_IFMT == S_IFDIR ? Access.write : Access.file
            // `struct landlock_path_beneath_attr`, which is packed.
            withUnsafeTemporaryAllocation(byteCount: 16, alignment: 8) { attributes in
                attributes.storeBytes(of: access, as: UInt64.self)
                attributes.storeBytes(of: Int32(descriptor), toByteOffset: 8, as: Int32.self)
                _ = systemCall(
                    .addRule,
                    ruleset,
                    Flag.pathBeneath,
                    Int(bitPattern: attributes.baseAddress),
                    0
                )
            }
        }
    }

    /// The device and inode of a file. A link has none: it is never followed.
    private struct Identity: Hashable {
        let device: UInt64
        let inode: UInt64

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return nil }
            device = UInt64(info.st_dev)
            inode = UInt64(info.st_ino)
        }
    }

    // MARK: - System calls

    /// The same numbers on every architecture.
    private enum Call: Int {
        case openat2 = 437
        case createRuleset = 444
        case addRule = 445
        case restrictSelf = 446
    }

    private enum Flag {
        static let createRulesetVersion = 1
        static let pathBeneath = 1
        static let setNoNewPrivileges: Int32 = 38
        /// `O_PATH`: the descriptor only names the file.
        static let openPath: UInt64 = 0o10_000_000
        static let resolveNoSymlinks: UInt64 = 0x04
    }

    /// `struct open_how`.
    private struct OpenHow {
        let flags: UInt64
        let mode: UInt64
        let resolve: UInt64
    }

    // `syscall` and `prctl` have variable arguments, which Swift does not import.
    // On Linux integers are passed to them as to any other function.
    private typealias SystemCall = @Sendable @convention(c) (Int, Int, Int, Int, Int) -> Int
    typealias ProcessControl = @Sendable @convention(c) (Int32, UInt, UInt, UInt, UInt) -> Int32

    private static let rawSystemCall = unsafeBitCast(dlsym(nil, "syscall")!, to: SystemCall.self)
    static let processControl = unsafeBitCast(dlsym(nil, "prctl")!, to: ProcessControl.self)

    private static func systemCall(_ call: Call, _ arguments: Int...) -> Int {
        let padded = arguments + Array(repeating: 0, count: 4 - arguments.count)
        return rawSystemCall(call.rawValue, padded[0], padded[1], padded[2], padded[3])
    }
}
#endif
