#if os(macOS)
import Darwin
import Foundation

/// The Seatbelt restrictions of a ``FeatureProcessSandbox``, which a process
/// puts on itself and on everything it starts.
///
/// Paths reach the profile only as parameters, never in its text, so no
/// character in them can change a rule. The last rule that matches decides.
enum FeatureSeatbelt {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Why this system cannot confine a command, or `nil` when it can.
    static func unavailabilityReason() -> String? {
        if initialize == nil {
            return "This version of macOS does not provide sandbox_init_with_parameters."
        }
        // The command would start inside it, where the system refuses ours.
        if isAlreadyConfined {
            return "This process already runs in another sandbox, and macOS does not nest them."
        }
        return nil
    }

    /// Restricts this process, for good: to be followed by `exec`. The system
    /// refuses it inside a sandbox with other rules.
    static func restrict(to policy: FeatureSandboxPolicy) throws {
        guard let initialize else {
            throw Failure(errorDescription: unavailabilityReason())
        }
        guard let files = FeatureProcessSandboxHelper.runningFiles() else {
            throw Failure(errorDescription: "The files of the running program are not known.")
        }
        let profile = Profile(
            policy: policy,
            controllingTerminal: try controllingTerminal(),
            helperFiles: files.map(FeatureSandboxPath.init)
        )
        // Name, value, name, value, …, `NULL`.
        let parameters = profile.parameters.map { strdup($0)! }
        defer { parameters.forEach { free($0) } }
        var message: UnsafeMutablePointer<CChar>?
        let status = initialize(
            profile.rules.joined(separator: "\n"),
            0,
            parameters.map { UnsafePointer($0) } + [nil],
            &message
        )
        guard status == 0 else {
            let reason = String(cString: message ?? strerror(errno))
            throw Failure(errorDescription: "Could not apply the Seatbelt profile: \(reason).")
        }
    }

    // MARK: - Profile

    private struct Profile {
        private(set) var rules: [String]
        /// The name of each parameter, followed by its value.
        private(set) var parameters: [String] = []

        /// - Parameters:
        ///   - controllingTerminal: The one the command will have.
        ///   - helperFiles: ``FeatureProcessSandboxHelper/runningFiles()``.
        init(policy: FeatureSandboxPolicy, controllingTerminal: String?, helperFiles: [FeatureSandboxPath]) {
            rules = [
                "(version 1)",
                "(allow default)",
                // A volume mounted over a directory replaces what it contains, also
                // when a daemon mounts it, as for `hdiutil`.
                "(deny file-write* file-mount)",
                "(allow file-mount (regex #\"^/Volumes/[^/]+$\"))",
                // `defaults write` has a daemon write for it, also the folders that
                // `zen` trusts.
                "(deny user-preference-write)",
                // A debugger writes with the permissions of the process it attaches
                // to.
                "(deny mach-priv-task-port)",
                "(allow mach-priv-task-port (target same-sandbox))",
                // An application opens outside the sandbox, and one that receives
                // Apple events works for who sends them.
                "(deny lsopen)",
                "(deny appleevent-send)",
                // Of the network, only the sockets of this computer that have a path.
                "(deny network*)",
                "(allow network* (local unix-socket) (remote unix-socket))",
                // Daemons that use the network for who asks: the first resolves names,
                // and a name can carry data out, and the other one downloads.
                "(deny network-outbound (literal \"/private/var/run/mDNSResponder\"))",
                "(deny mach-lookup (global-name \"com.apple.dnssd.service\" \"com.apple.nsurlsessiond\"))",
                FeatureSeatbelt.devices,
                // `TIOCSTI` types in the controlling terminal, also an answer to
                // `zen`. The terminals that the command creates stay free.
                "(deny file-ioctl (literal \"/dev/tty\"))"
            ]
            if let controllingTerminal {
                rules.append("(deny file-ioctl (literal \(parameter("TERMINAL", controllingTerminal))))")
            }
            var writable = policy.writablePaths.enumerated().map { parameter("WRITABLE_\($0)", $1) }
            rules += writable.map { "(allow file-write* file-mount (subpath \($0)))" }
            rules.append("(deny file-write* file-mount (subpath \(parameter("SUPPORT", policy.supportDirectory))))")
            for (index, path) in policy.supportDirectoryEntries.enumerated() {
                // The entry itself, not what it contains.
                rules.append("(deny file-write* file-mount (literal \(parameter("ENTRY_\(index)", path))))")
            }
            for (index, path) in policy.workspacesInSupportDirectory.enumerated() {
                let workspace = parameter("WORKSPACE_\(index)", path)
                rules.append("(allow file-write* file-mount (subpath \(workspace)))")
                writable.append(workspace)
            }
            // Nothing can take the place of a writable path, or of a name on the way
            // to it. The path itself can be created when it is missing, as a tool
            // does with its cache, but only as a directory.
            for path in writable {
                rules.append("(deny file-write-unlink file-mount (literal \(path)))")
                rules.append(
                    "(deny file-write-create (require-all (literal \(path)) (require-not (vnode-type DIRECTORY))))"
                )
            }
            for (index, path) in policy.writablePathEntries.enumerated() {
                denyReplacing(parameter("WRITABLE_ENTRY_\(index)", path))
            }
            // The helper of the next command starts from the same files, outside the
            // sandbox: what took the place of one would run there. After every rule
            // that allows, because they can lie in a writable path, such as the build
            // directory of the workspace.
            for (index, path) in Set(helperFiles.map(\.real)).sorted().enumerated() {
                rules.append("(deny file-write* file-mount (literal \(parameter("HELPER_\(index)", path))))")
            }
            for (index, path) in Set(helperFiles.flatMap(\.entries)).sorted().enumerated() {
                denyReplacing(parameter("HELPER_ENTRY_\(index)", path))
            }
        }

        private mutating func parameter(_ name: String, _ path: String) -> String {
            parameters += [name, path]
            return "(param \"\(name)\")"
        }

        /// What is at the path of `parameter` stays there. What it contains can
        /// change.
        private mutating func denyReplacing(_ parameter: String) {
            rules.append("(deny file-write-create file-write-unlink file-mount (literal \(parameter)))")
        }
    }

    /// The terminal, the standard streams by name, and the devices that discard
    /// what they receive.
    private static let devices = """
        (allow file-write*
            (literal "/dev/null")
            (literal "/dev/zero")
            (literal "/dev/tty")
            (literal "/dev/ptmx")
            (regex #"^/dev/ttys[0-9]+$")
            (subpath "/dev/fd"))
        """

    /// The device of the controlling terminal of this process, which the command
    /// keeps. From the kernel: the standard streams can be elsewhere.
    private static func controllingTerminal() throws -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else {
            throw Failure(errorDescription: "The controlling terminal is not known.")
        }
        let device = info.kp_eproc.e_tdev
        // `NODEV`: there is none.
        guard device != -1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard devname_r(device, S_IFCHR, &buffer, Int32(buffer.count)) != nil else {
            throw Failure(errorDescription: "The controlling terminal has no name.")
        }
        return "/dev/" + String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    // MARK: - System call

    /// The profile, the flags (0: the profile is its text), the parameters, and
    /// where to put the reason of a failure.
    private typealias Initialize = @Sendable @convention(c) (
        UnsafePointer<CChar>,
        UInt64,
        UnsafePointer<UnsafePointer<CChar>?>,
        UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
    ) -> Int32

    private static let initialize = systemFunction("sandbox_init_with_parameters")
        .map { unsafeBitCast($0, to: Initialize.self) }

    /// The process, the operation (`nil`: whether it is in a sandbox at all), and
    /// the kind of the arguments that follow (0: none).
    private typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32

    /// Without the function that says it, the process counts as not confined: the
    /// helper then fails, without running the command.
    private static var isAlreadyConfined: Bool {
        guard let check = systemFunction("sandbox_check") else { return false }
        return unsafeBitCast(check, to: Check.self)(getpid(), nil, 0) != 0
    }

    /// The system library has these without a declaration. -2 is `RTLD_DEFAULT`.
    private static func systemFunction(_ name: String) -> UnsafeMutableRawPointer? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
    }
}
#endif
