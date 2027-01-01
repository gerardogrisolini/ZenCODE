//
//  SandboxTestSupport.swift
//  ZenCODECoreTests
//

import Foundation
#if os(macOS)
import Darwin
#endif

enum SandboxTestSupport {
    /// The `zen` built next to these tests. It confines the commands of
    /// `local.exec`, which the program that runs the tests cannot do.
    static let helperExecutable: URL? = {
        #if os(Linux)
        return URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .appendingPathComponent("zen")
        #else
        // These tests are `<directory>/<name>.xctest/Contents/MacOS/<name>`.
        var image = Dl_info()
        guard dladdr(#dsohandle, &image) != 0, let path = image.dli_fname else { return nil }
        return URL(fileURLWithPath: String(cString: path))
            .appendingPathComponent("../../../../zen").standardizedFileURL
        #endif
    }()
}
