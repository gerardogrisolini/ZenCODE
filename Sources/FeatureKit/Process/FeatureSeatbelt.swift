#if os(macOS)
import Darwin

/// The Seatbelt profile of a ``FeatureProcessSandbox``, for `sandbox-exec`.
///
/// Paths reach it only as parameters (`-D`), never in its text, so no character
/// in them can change a rule. The last rule that matches decides.
enum FeatureSeatbelt {
    static let executable = "/usr/bin/sandbox-exec"

    /// What comes before the command in the arguments of `sandbox-exec`.
    /// `controllingTerminal` is the one the command will have
    /// (``controllingTerminal()``).
    static func arguments(policy: FeatureSandboxPolicy, controllingTerminal: String?) -> [String] {
        var parameters: [String] = []
        func parameter(_ name: String, _ path: String) -> String {
            parameters += ["-D", "\(name)=\(path)"]
            return "(param \"\(name)\")"
        }

        var rules = [
            "(version 1)",
            "(allow default)",
            // A volume mounted over a directory replaces what it contains, also when
            // a daemon mounts it, as for `hdiutil`.
            "(deny file-write* file-mount)",
            "(allow file-mount (regex #\"^/Volumes/[^/]+$\"))",
            // `defaults write` has a daemon write for it, also the folders that
            // `zen` trusts.
            "(deny user-preference-write)",
            // A debugger writes with the permissions of the process it attaches to.
            "(deny mach-priv-task-port)",
            "(allow mach-priv-task-port (target same-sandbox))",
            // An application opens outside the sandbox, and one that receives
            // Apple events works for who sends them.
            "(deny lsopen)",
            "(deny appleevent-send)",
            devices,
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
        // to it. The path itself can be created when it is missing, as a tool does
        // with its cache, but only as a directory.
        for path in writable {
            rules.append("(deny file-write-unlink file-mount (literal \(path)))")
            rules.append("(deny file-write-create (require-all (literal \(path)) (require-not (vnode-type DIRECTORY))))")
        }
        for (index, path) in policy.writablePathEntries.enumerated() {
            let entry = parameter("WRITABLE_ENTRY_\(index)", path)
            rules.append("(deny file-write-create file-write-unlink file-mount (literal \(entry)))")
        }
        return parameters + ["-p", rules.joined(separator: "\n"), "--"]
    }

    /// The device of the controlling terminal of this process, which the processes
    /// it starts have too. From the kernel: the standard streams can be elsewhere.
    static func controllingTerminal() throws(FeatureProcessSandboxError) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else {
            throw .unavailable("The controlling terminal is not known.")
        }
        let device = info.kp_eproc.e_tdev
        // `NODEV`: there is none.
        guard device != -1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard devname_r(device, S_IFCHR, &buffer, Int32(buffer.count)) != nil else {
            throw .unavailable("The controlling terminal has no name.")
        }
        return "/dev/" + String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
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
}
#endif
