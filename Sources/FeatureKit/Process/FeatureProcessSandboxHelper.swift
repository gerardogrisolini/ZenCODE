#if os(Linux)
import Foundation
import Synchronization

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The program that confines itself with Landlock and becomes the command:
/// `zen --sandbox-exec <policy> <executable> [<argument>…]`. Foundation's
/// `Process` has no step between its fork and its exec, where this belongs.
///
/// Internal: only ``FeatureProcessSandbox`` uses it, so no help lists it.
package enum FeatureProcessSandboxHelper {
    private static let argument = "--sandbox-exec"
    private static let isRegistered = Atomic(false)

    /// To be called by `main` before anything else. It returns only when the
    /// program was not started as the helper, which from then on it can be for
    /// the commands it starts.
    package static func runIfRequested() {
        guard CommandLine.arguments.dropFirst().first == argument else {
            isRegistered.store(true, ordering: .relaxed)
            return
        }
        // The command and its arguments go on as they arrived.
        let command = CommandLine.unsafeArgv + 3
        guard CommandLine.arguments.count > 3, let executable = command[0] else {
            fail("\(argument) is not for direct use.")
        }
        do {
            let policy = try JSONDecoder().decode(
                FeatureSandboxPolicy.self,
                from: Data(CommandLine.arguments[2].utf8)
            )
            try leaveControllingTerminal()
            try dropSystemAdministration()
            try FeatureLandlock.restrict(to: policy)
        } catch {
            fail(FeatureProcessSandboxError.unavailable(error.localizedDescription).localizedDescription)
        }
        execv(executable, command)
        fail("\(String(cString: executable)): \(String(cString: strerror(errno)))")
    }

    /// The running program, if its `main` calls ``runIfRequested()``. Through
    /// `/proc`, so that it is the running version also after an update replaced
    /// the file.
    static var registeredExecutable: URL? {
        isRegistered.load(ordering: .relaxed) ? URL(fileURLWithPath: "/proc/\(getpid())/exe") : nil
    }

    /// What comes before the command in the arguments of the helper.
    static func arguments(policy: FeatureSandboxPolicy) throws(FeatureProcessSandboxError) -> [String] {
        do {
            return [argument, String(decoding: try JSONEncoder().encode(policy), as: UTF8.self)]
        } catch {
            throw .unavailable(error.localizedDescription)
        }
    }

    /// Gives up the controlling terminal, the one of `zen`: `TIOCSTI` could type
    /// in it, also an answer to `zen`. The command cannot have it back, because it
    /// belongs to another session than any the command can start.
    private static func leaveControllingTerminal() throws {
        let terminal = open("/dev/tty", O_RDWR | O_NOCTTY | O_CLOEXEC)
        // `ENXIO`: there is none.
        if terminal < 0, errno == ENXIO {
            return
        }
        defer { _ = close(terminal) }
        guard terminal >= 0, ioctl(terminal, UInt(TIOCNOTTY), 0) == 0 else {
            throw FeatureLandlock.failure("leave the controlling terminal")
        }
    }

    /// Gives up `CAP_SYS_ADMIN`, if this process has it, as root does: with it
    /// `TIOCSTI` types in any terminal. The command cannot have it back, because
    /// ``FeatureLandlock/restrict(to:)`` gives up new privileges.
    private static func dropSystemAdministration() throws {
        typealias CapabilityCall = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32
        // The C library has them without a declaration.
        let capget = unsafeBitCast(dlsym(nil, "capget")!, to: CapabilityCall.self)
        let capset = unsafeBitCast(dlsym(nil, "capset")!, to: CapabilityCall.self)
        // `struct __user_cap_header_struct`: the version, and this process.
        var header: [UInt32] = [0x2008_0522, 0]
        // `struct __user_cap_data_struct`, twice: the effective, permitted, and
        // inheritable capabilities, 32 at a time.
        var capabilities = [UInt32](repeating: 0, count: 6)
        let systemAdministration: UInt32 = 1 << 21
        guard capget(&header, &capabilities) == 0 else {
            throw FeatureLandlock.failure("read the capabilities")
        }
        guard capabilities[..<3].contains(where: { $0 & systemAdministration != 0 }) else { return }
        for index in 0 ..< 3 {
            capabilities[index] &= ~systemAdministration
        }
        guard capset(&header, &capabilities) == 0 else {
            throw FeatureLandlock.failure("give up CAP_SYS_ADMIN")
        }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("ZenCODE: \(message)\n".utf8))
        exit(FeatureProcessSandbox.failureExitStatus)
    }
}
#endif
