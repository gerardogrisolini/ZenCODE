//
//  GitExecutableResolver.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ToolCore

#if canImport(Darwin) || canImport(Glibc)
public enum GitExecutableResolver {
    public static func executableURL() -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let overridePath = environment["ZENCODE_GIT_EXECUTABLE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !overridePath.isEmpty,
           FileManager.default.isExecutableFile(atPath: overridePath) {
            return URL(fileURLWithPath: overridePath)
        }

        // A relative entry of `PATH` would find a `git` of the repository.
        let gitURL = DeveloperToolEnvironment.searchPathString()
            .split(separator: ":")
            .filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent("git") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }

        return gitURL ?? URL(fileURLWithPath: "/usr/bin/git")
    }
}
#endif
