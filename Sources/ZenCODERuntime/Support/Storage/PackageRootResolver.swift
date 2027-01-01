//
//  PackageRootResolver.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

/// Locates a Swift package manifest from a source file without relying on a
/// fixed number of parent-directory traversals.
enum PackageRootResolver {
    static func packageRoot(
        forSourceFilePath sourceFilePath: String,
        fileManager: FileManager = .default
    ) -> URL? {
        // `#filePath` outlives the installer's temporary checkout, and a
        // sandboxed command can write there: a package found from it would be
        // compiled outside the sandbox.
        guard !isInTemporaryDirectory(sourceFilePath) else {
            return nil
        }

        var directoryURL = sourceDirectory(forSourceFilePath: sourceFilePath)

        while true {
            if fileManager.fileExists(
                atPath: directoryURL.appendingPathComponent("Package.swift").path
            ) {
                return directoryURL
            }

            let parentURL = directoryURL.deletingLastPathComponent()
            guard parentURL.path != directoryURL.path else {
                return nil
            }
            directoryURL = parentURL
        }
    }

    /// The directory of the source file, where the search starts.
    private static func sourceDirectory(forSourceFilePath sourceFilePath: String) -> URL {
        URL(fileURLWithPath: sourceFilePath)
            .deletingLastPathComponent()
            .standardizedFileURL
    }

    /// Whether `path` is, or lies below, a temporary directory. The comparison
    /// is textual: a build path usually no longer exists.
    static func isInTemporaryDirectory(
        _ path: String,
        temporaryDirectory: String = NSTemporaryDirectory()
    ) -> Bool {
        // On macOS `/private/var` and `/private/tmp` are `/var` and `/tmp`.
        func normalized(_ path: String) -> String {
            var path = path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
            while path.count > 1, path.hasSuffix("/") {
                path.removeLast()
            }
            return path
        }
        let path = normalized(path)
        let roots = ["/tmp", "/var/tmp", "/var/folders", normalized(temporaryDirectory)]
        return roots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}
