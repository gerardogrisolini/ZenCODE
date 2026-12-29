//
//  KnownProjectFolders.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//

import Foundation

/// The project folders ZenCODE knows, to choose one from: the `paths` of each
/// `<support>/projects/*/project.json` of version 1, which ZenApp writes, and
/// the `workspacePath` of each `agents.json`
/// (``ProjectAgentSelectionStore``). The files are only read, never written nor
/// migrated, and one that cannot be read is skipped.
///
/// As in ZenApp's `ZenProjectRegistry`, only existing directories outside the
/// support and temporary directories count, each once by standardized path.
package enum KnownProjectFolders {
    private struct ProjectManifest: Decodable {
        var paths: [String]
        var version: Int
    }

    private struct AgentSelection: Decodable {
        var workspacePath: String
    }

    /// The folders, by project name, then by path. The disk is read off the
    /// caller's actor.
    @concurrent
    package static func read() async -> [URL] {
        let support = AppStorageDirectory.appSupportDirectoryURL()
        let projects = support.appending(path: ProjectAgentSelectionStore.directoryName)
        var listed: [String] = []
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] {
            let folder = projects.appending(path: entry)
            if let manifest = decode(ProjectManifest.self, at: folder.appending(path: "project.json")),
               manifest.version == 1 {
                listed += manifest.paths
            }
            let selection = folder.appending(path: ProjectAgentSelectionStore.manifestFilename)
            if let workspacePath = decode(AgentSelection.self, at: selection)?.workspacePath {
                listed.append(workspacePath)
            }
        }
        let excluded = [support.path, FileManager.default.temporaryDirectory.path, "/tmp"].map(resolved)
        let paths = Set(listed.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        return paths
            .filter { path in
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                      isDirectory.boolValue else {
                    return false
                }
                let target = resolved(path)
                return !excluded.contains { target == $0 || target.hasPrefix($0 + "/") }
            }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            .sorted {
                let order = ProjectStorageKey.projectName(for: $0)
                    .localizedStandardCompare(ProjectStorageKey.projectName(for: $1))
                return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
            }
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, at file: URL) -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}
