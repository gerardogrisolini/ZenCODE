//
//  NestedSandboxTrait.swift
//  ZenCODECoreTests
//
//  The same trait is in FeatureKitTests: the two targets share no support code.
//

#if os(macOS)
import Darwin
#else
import FeatureKit
import Foundation
#endif
import Testing

extension Trait where Self == ConditionTrait {
    /// For tests that start a sandbox of their own. Where the system refuses it
    /// these tests could only fail, or wait for a command that never ran: on macOS
    /// under `local.exec`, because sandboxes do not nest there, and on Linux
    /// without unprivileged namespaces, as in many containers.
    static var startsASandbox: Self {
        .disabled(if: sandboxRefusal != nil, "\(sandboxRefusal ?? "")")
    }
}

/// Why the system refuses a sandbox to this process, or `nil`.
private let sandboxRefusal: String? = {
    #if os(macOS)
    typealias SandboxCheck = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
    // RTLD_DEFAULT. Without the symbol the tests run.
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check"),
          unsafeBitCast(symbol, to: SandboxCheck.self)(getpid(), nil, 0) != 0 else {
        return nil
    }
    return "This process is already in a sandbox: use the swift.test tool or a terminal, not local.exec."
    #else
    return FeatureProcessSandbox(
        workspaceRoots: [],
        supportDirectory: URL(fileURLWithPath: "/zencode-sandbox-tests-support"),
        helperExecutable: SandboxTestSupport.helperExecutable
    ).unavailabilityReason()
    #endif
}()
