#if os(Linux)
import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The network of a ``FeatureProcessSandbox``, which a process enters with
/// everything it starts: a new one, with no way out and only a loopback of its
/// own. A command can therefore use a server that it starts itself, but not one
/// of this computer, and nobody else can use its own.
///
/// A seccomp filter alone cannot do it. It does not see where a socket connects
/// to, and refusing the IP sockets stops programs that use them only inside:
/// `swift build` never ends, because Foundation wakes itself with two of them.
enum FeatureNetworkNamespace {
    /// Enters the namespace, for good. To be called before the other restrictions,
    /// which refuse what it writes, and while the process has one thread.
    ///
    /// An unprivileged process can create a network only in a user namespace of
    /// its own. There its user and group keep their identifiers, and every other
    /// one appears as `nobody` and `nogroup`.
    static func enter() throws {
        let (user, group) = (geteuid(), getegid())
        guard unshare(newUser | newNetwork) == 0 else { throw failure("create them") }
        // The system accepts the group only from who can no longer change groups.
        try set("deny", in: "/proc/self/setgroups")
        try set("\(user) \(user) 1", in: "/proc/self/uid_map")
        try set("\(group) \(group) 1", in: "/proc/self/gid_map")
        try startLoopback()
    }

    /// The system makes the whole map from one write.
    private static func set(_ text: String, in path: String) throws {
        let descriptor = open(path, O_WRONLY | O_CLOEXEC)
        defer { _ = close(descriptor) }
        guard descriptor >= 0, write(descriptor, text, text.utf8.count) == text.utf8.count else {
            throw failure("write \(path)")
        }
    }

    private static func startLoopback() throws {
        let descriptor = socket(AF_INET, Int32(SOCK_DGRAM.rawValue), 0)
        defer { _ = close(descriptor) }
        // `struct ifreq`: the name of the interface, in 16 bytes, and its flags.
        var request = [UInt8](repeating: 0, count: 40)
        request.replaceSubrange(0 ..< 2, with: Array("lo".utf8))
        request[16] = 1 // `IFF_UP`
        guard descriptor >= 0, ioctl(descriptor, setInterfaceFlags, &request) == 0 else {
            throw failure("start the loopback")
        }
    }

    /// What the last system call reports. A system can refuse any step: with a
    /// limit (`user.max_user_namespaces`), AppArmor, or the filter of a container.
    private static func failure(_ step: String) -> FeatureLandlock.Failure {
        FeatureLandlock.Failure(
            errorDescription: "It needs unprivileged user and network namespaces, and this system does not let "
                + "ZenCODE \(step) (\(String(cString: strerror(errno))))."
        )
    }

    /// `CLONE_NEWUSER`, `CLONE_NEWNET`, and `SIOCSIFFLAGS`.
    private static let newUser: Int32 = 0x1000_0000
    private static let newNetwork: Int32 = 0x4000_0000
    private static let setInterfaceFlags: UInt = 0x8914

    /// The C library has it without a declaration that Swift imports.
    private static let unshare = unsafeBitCast(
        dlsym(nil, "unshare")!,
        to: (@Sendable @convention(c) (Int32) -> Int32).self
    )
}
#endif
