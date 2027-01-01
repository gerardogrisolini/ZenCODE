//
//  PackageRootResolverTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODERuntime

struct PackageRootResolverTests {
    /// `zen` keeps the path it was compiled from: a temporary one can later hold
    /// a package written by a sandboxed command.
    @Test
    func aSourceFileInATemporaryDirectoryHasNoPackageRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("package-root-\(UUID().uuidString)")
        let sources = root.appendingPathComponent("Sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("Package.swift"))

        let sourcePath = sources.appendingPathComponent("a.swift").path
        #expect(PackageRootResolver.packageRoot(forSourceFilePath: sourcePath) == nil)

        for path in ["/private/var/folders/x/T/a.swift", "/tmp/a/b.swift"] {
            #expect(PackageRootResolver.isInTemporaryDirectory(path))
        }
        for path in ["/Users/a/Projects/Z/Sources/a.swift", "/tmpfoo/a.swift"] {
            #expect(!PackageRootResolver.isInTemporaryDirectory(path))
        }
    }
}
