//
//  NestedSandboxTrait.swift
//  ZenCODECoreTests
//
//  The same trait is in FeatureKitTests: the two targets share no support code.
//

#if os(macOS)
import Darwin
#endif
import Testing

extension Trait where Self == ConditionTrait {
    /// For tests that start a sandbox of their own. macOS does not nest them, so
    /// under `local.exec` these tests could only fail, or wait for a command that
    /// never ran. Linux does nest them: there they always run.
    static var startsASandbox: Self {
        .disabled(
            if: isAlreadySandboxed,
            "This process is already in a sandbox: use the swift.test tool or a terminal, not local.exec."
        )
    }
}

private let isAlreadySandboxed: Bool = {
    #if os(macOS)
    typealias SandboxCheck = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
    // RTLD_DEFAULT. Without the symbol the tests run.
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check") else {
        return false
    }
    return unsafeBitCast(symbol, to: SandboxCheck.self)(getpid(), nil, 0) != 0
    #else
    return false
    #endif
}()
