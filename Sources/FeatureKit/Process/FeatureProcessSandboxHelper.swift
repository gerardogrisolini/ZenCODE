#if os(macOS) || os(Linux)
import Foundation
import Synchronization

#if canImport(Darwin)
import Darwin
import MachO
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The program that confines itself and becomes the command:
/// `zen --sandboxed-command <policy> <executable> [<argument>…]`. Foundation's
/// `Process` has no step between its fork and its exec, where this belongs.
///
/// Internal: only ``FeatureProcessSandbox`` uses it, so no help lists it.
package enum FeatureProcessSandboxHelper {
    private static let argument = "--sandboxed-command"
    private static let registered = Mutex<URL?>(nil)

    /// To be called by `main` before anything else. It returns only when the
    /// program was not started as the helper, which from then on it can be for
    /// the commands it starts.
    package static func runIfRequested() {
        guard CommandLine.arguments.dropFirst().first == argument else {
            let program = runningExecutable()
            registered.withLock { $0 = program }
            return
        }
        let arguments = CommandLine.arguments
        guard arguments.count > 2 else {
            fail("\(argument) is not for direct use.")
        }
        let reason = confine(policy: arguments[2])
        // The command and its arguments go on as they arrived.
        let command = CommandLine.unsafeArgv + 3
        guard let executable = command[0] else {
            // None: the answer is whether it can confine itself.
            FileHandle.standardOutput.write(Data((reason ?? "").utf8))
            exit(reason == nil ? EXIT_SUCCESS : FeatureProcessSandbox.failureExitStatus)
        }
        if let reason {
            fail(FeatureProcessSandboxError.unavailable(reason).localizedDescription)
        }
        execv(executable, command)
        fail("\(String(cString: executable)): \(String(cString: strerror(errno)))")
    }

    /// Restricts this process to `policy`, as ``arguments(policy:)`` writes it. It
    /// returns why it could not, or `nil`.
    private static func confine(policy: String) -> String? {
        do {
            let policy = try JSONDecoder().decode(FeatureSandboxPolicy.self, from: Data(policy.utf8))
            #if os(macOS)
            try FeatureSeatbelt.restrict(to: policy)
            #else
            // The namespace is first, because Landlock would refuse what it writes.
            // The filter is last, because Landlock gives up the privileges that the
            // system wants given up for it.
            try FeatureNetworkNamespace.enter()
            try leaveControllingTerminal()
            try dropSystemAdministration()
            try FeatureLandlock.restrict(to: policy)
            try FeatureSeccomp.restrict()
            #endif
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The running program, if its `main` calls ``runIfRequested()``.
    static var registeredExecutable: URL? {
        registered.withLock { $0 }
    }

    /// Where the running program can be started again from, or `nil` when the
    /// system does not say it.
    static func runningExecutable() -> URL? {
        #if os(Linux)
        // The running version, also after an update replaced the file.
        return URL(fileURLWithPath: "/proc/\(getpid())/exe")
        #else
        // The path it was started with. Its links stay, because an update can
        // change where they lead and remove the file of the running version.
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        // The working directory can change later.
        return URL(fileURLWithPath: path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path)
        #endif
    }

    #if os(macOS)
    /// The files this process runs from: the program, and the libraries it loaded
    /// that are not of the system. `nil` when the system does not say them.
    ///
    /// The helper reads them before it confines itself, for the command to leave
    /// them as they are, and the next helper starts from the same ones. So none is
    /// ever replaced: the first helper starts before any command, and every command
    /// that runs was started with these files protected. A link to a library is
    /// not seen, because the loader reports only where it leads.
    static func runningFiles() -> [String]? {
        guard let program = runningExecutable() else { return nil }
        var files = [program.path]
        for index in 0 ..< _dyld_image_count() {
            guard let name = _dyld_get_image_name(index) else { return nil }
            let path = String(cString: name)
            // Every file of the user has a name in `/System/Volumes` too.
            let isOfTheSystem = path.hasPrefix("/usr/lib/")
                || path.hasPrefix("/System/") && !path.hasPrefix("/System/Volumes/")
            if !isOfTheSystem {
                files.append(path)
            }
        }
        return files
    }
    #endif

    /// What comes before the command in the arguments of the helper.
    static func arguments(policy: FeatureSandboxPolicy) throws(FeatureProcessSandboxError) -> [String] {
        do {
            return [argument, String(decoding: try JSONEncoder().encode(policy), as: UTF8.self)]
        } catch {
            throw .unavailable(error.localizedDescription)
        }
    }

    #if os(Linux)
    /// What each helper answered.
    private static let answers = Mutex<[URL: String?]>([:])

    /// Why `helper` cannot confine a command here, or `nil` when it can.
    ///
    /// It is known only by trying, because the system can refuse the namespaces in
    /// many ways, and this process cannot try: it has threads, and would stay in
    /// there. So the helper confines itself without a command, once for the life
    /// of this process.
    static func unavailabilityReason(of helper: URL, policy: FeatureSandboxPolicy) -> String? {
        answers.withLock { answers in
            if let answer = answers[helper] {
                return answer
            }
            let output = (try? arguments(policy: policy)).flatMap {
                FeatureProcessCapture.run(
                    [helper.path] + $0,
                    environment: ProcessInfo.processInfo.environment,
                    timeout: 30
                )
            }
            var reason: String?
            if output?.status != EXIT_SUCCESS {
                reason = output.map(\.stdout).flatMap { $0.isEmpty ? nil : $0 } ?? "\(helper.path) did not answer."
            }
            answers[helper] = .some(reason)
            return reason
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
    #endif

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("ZenCODE: \(message)\n".utf8))
        exit(FeatureProcessSandbox.failureExitStatus)
    }
}
#endif
