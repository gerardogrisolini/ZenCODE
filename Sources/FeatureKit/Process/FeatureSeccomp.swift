#if os(Linux)
import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The sockets of a ``FeatureProcessSandbox``, which a process limits for itself
/// and for everything it starts, with a seccomp filter: the local ones
/// (`AF_UNIX`), and those that stay in the ``FeatureNetworkNamespace``. Other
/// families can leave it, such as the one that reaches the host of a virtual
/// machine (`AF_VSOCK`).
enum FeatureSeccomp {
    /// Restricts the calling thread, for good: to be followed by `exec`. The
    /// system asks for a process that gave up new privileges, as
    /// ``FeatureLandlock/restrict(to:)`` does.
    static func restrict() throws {
        guard !filter.isEmpty else {
            throw FeatureLandlock.Failure(
                errorDescription: "It can filter the system calls only on arm64 and x86_64 processors."
            )
        }
        let status = filter.withUnsafeBufferPointer { instructions in
            withUnsafePointer(
                to: Program(count: UInt16(instructions.count), instructions: instructions.baseAddress)
            ) { program in
                // `PR_SET_SECCOMP` and `SECCOMP_MODE_FILTER`.
                FeatureLandlock.processControl(22, 2, UInt(bitPattern: program), 0, 0)
            }
        }
        guard status == 0 else { throw FeatureLandlock.failure("filter the system calls") }
    }

    // MARK: - Filter

    #if arch(arm64)
    /// `AUDIT_ARCH_AARCH64`.
    private static let filter = filter(architecture: 0xC000_00B7, socket: 198, socketPair: 199)
    #elseif arch(x86_64)
    /// `AUDIT_ARCH_X86_64`.
    private static let filter = filter(architecture: 0xC000_003E, socket: 41, socketPair: 53)
    #else
    private static let filter: [Instruction] = []
    #endif

    /// The filter of one architecture, from the numbers of its system calls. The
    /// system runs it at every call, with a `struct seccomp_data`.
    private static func filter(architecture: UInt32, socket: UInt32, socketPair: UInt32) -> [Instruction] {
        [
            // The numbers mean something else for a program of another
            // architecture, such as a 32-bit one. None of its calls could work, not
            // even the one to exit, so it ends here (`SIGSYS`).
            .load(offset: 4),
            .skip(1, ifEqualTo: architecture),
            .return(killProcess),

            // x32, the other numbers that x86_64 accepts: as on a kernel without it.
            .load(offset: 0),
            .skip(0, ifAtLeast: 0x4000_0000, otherwise: 1),
            .return(fail | UInt32(ENOSYS)),

            // `io_uring_setup`, `io_uring_enter`, and `io_uring_register`, the same
            // numbers everywhere: a ring creates sockets without a call that is seen
            // here. `ENOSYS` and not `EPERM`, because it is what an older kernel
            // answers, and programs then use the ordinary calls.
            .skip(0, ifAtLeast: 425, otherwise: 2),
            .skip(1, ifAtLeast: 428),
            .return(fail | UInt32(ENOSYS)),

            // The family of a socket is the first argument, an `int`: its low half.
            .skip(1, ifEqualTo: socket),
            .skip(0, ifEqualTo: socketPair, otherwise: 6),
            .load(offset: 16),
            .skip(4, ifEqualTo: UInt32(AF_UNIX)),
            .skip(3, ifEqualTo: UInt32(AF_INET)),
            .skip(2, ifEqualTo: UInt32(AF_INET6)),
            .skip(1, ifEqualTo: UInt32(AF_NETLINK)),
            .return(fail | UInt32(EPERM)),

            .return(allow)
        ]
    }

    /// `SECCOMP_RET_KILL_PROCESS`, `SECCOMP_RET_ERRNO` to be joined with the
    /// error, and `SECCOMP_RET_ALLOW`.
    private static let killProcess: UInt32 = 0x8000_0000
    private static let fail: UInt32 = 0x0005_0000
    private static let allow: UInt32 = 0x7FFF_0000

    /// `struct sock_filter`.
    private struct Instruction {
        let code: UInt16
        let skipWhenTrue: UInt8
        let skipWhenFalse: UInt8
        let value: UInt32

        /// Reads 32 bits of `struct seccomp_data`.
        static func load(offset: UInt32) -> Self {
            Self(code: 0x20, skipWhenTrue: 0, skipWhenFalse: 0, value: offset)
        }

        /// Skips the next `count` instructions when what was read is `value`.
        static func skip(_ count: UInt8, ifEqualTo value: UInt32, otherwise: UInt8 = 0) -> Self {
            Self(code: 0x15, skipWhenTrue: count, skipWhenFalse: otherwise, value: value)
        }

        static func skip(_ count: UInt8, ifAtLeast value: UInt32, otherwise: UInt8 = 0) -> Self {
            Self(code: 0x35, skipWhenTrue: count, skipWhenFalse: otherwise, value: value)
        }

        static func `return`(_ action: UInt32) -> Self {
            Self(code: 0x06, skipWhenTrue: 0, skipWhenFalse: 0, value: action)
        }
    }

    /// `struct sock_fprog`.
    private struct Program {
        let count: UInt16
        let instructions: UnsafePointer<Instruction>?
    }
}
#endif
