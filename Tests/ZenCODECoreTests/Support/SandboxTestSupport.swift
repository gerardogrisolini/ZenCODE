//
//  SandboxTestSupport.swift
//  ZenCODECoreTests
//

import Foundation

enum SandboxTestSupport {
    /// The `zen` built next to these tests. On Linux it confines the commands of
    /// `local.exec`, which the program that runs the tests cannot do.
    static let helperExecutable: URL? = {
        #if os(Linux)
        URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .appendingPathComponent("zen")
        #else
        nil
        #endif
    }()
}
