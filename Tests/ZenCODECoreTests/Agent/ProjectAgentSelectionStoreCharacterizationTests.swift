//
//  ProjectAgentSelectionStoreCharacterizationTests.swift
//  ZenCODE
//
//  Pins the on-disk contract of the per-project `agents.json`: its location,
//  its exact bytes after `save` and what `load` accepts. Other files that live
//  in the same project directory (the known-project registry's `project.json`)
//  must change neither.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ProjectAgentSelectionStoreCharacterizationTests {
    /// What `save` writes for `agentIDs`, spelled out byte by byte. The default
    /// JSON encoder escapes every `/`, so the workspace path is escaped too.
    private func expectedManifest(agentIDs: [String], workspacePath: String) -> Data {
        let escapedPath = workspacePath.replacingOccurrences(of: "/", with: "\\/")
        let identifiers = agentIDs.map { "    \"\($0)\"" }.joined(separator: ",\n")
        let text = """
        {
          "agentIDs" : [
        \(identifiers)
          ],
          "version" : 1,
          "workspacePath" : "\(escapedPath)"
        }
        """
        return Data(text.utf8)
    }

    @Test
    func manifestLivesNextToTheProjectKeyInTheSupportDirectory() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { support, workspace in
            let url = ProjectAgentSelectionStore.manifestURL(workspaceRootURL: workspace)
            let expected = support
                .appendingPathComponent("projects", isDirectory: true)
                .appendingPathComponent(ProjectStorageKey.key(for: workspace), isDirectory: true)
                .appendingPathComponent("agents.json", isDirectory: false)
                .standardizedFileURL
            #expect(url == expected)
        }
    }

    @Test
    func saveWritesTheExactBytes() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            // De-duplicated by normalized key, blanks dropped, written in the
            // order of the normalized keys with the original spelling.
            try ProjectAgentSelectionStore.save(
                agentIDs: ["Reviewer-Custom", "developer", "DEVELOPER", "  ", ""],
                workspaceRootURL: workspace
            )
            let url = ProjectAgentSelectionStore.manifestURL(workspaceRootURL: workspace)
            let data = try Data(contentsOf: url)
            #expect(data == expectedManifest(
                agentIDs: ["developer", "Reviewer-Custom"],
                workspacePath: workspace.standardizedFileURL.path
            ))
        }
    }

    @Test
    func savingTheSameSelectionTwiceKeepsTheSameBytes() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            try ProjectAgentSelectionStore.save(
                agentIDs: ["developer", "reviewer"],
                workspaceRootURL: workspace
            )
            let url = ProjectAgentSelectionStore.manifestURL(workspaceRootURL: workspace)
            let first = try Data(contentsOf: url)
            try ProjectAgentSelectionStore.save(
                agentIDs: ["reviewer", "developer"],
                workspaceRootURL: workspace
            )
            #expect(try Data(contentsOf: url) == first)
        }
    }

    @Test
    func saveRecordsTheStandardizedPathWithoutResolvingSymlinks() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            let link = workspace.deletingLastPathComponent()
                .appendingPathComponent("link-to-workspace", isDirectory: true)
            try FileManager.default.createSymbolicLink(
                at: link,
                withDestinationURL: workspace
            )

            try ProjectAgentSelectionStore.save(agentIDs: ["developer"], workspaceRootURL: link)

            let url = ProjectAgentSelectionStore.manifestURL(workspaceRootURL: link)
            let data = try Data(contentsOf: url)
            let manifest = try #require(
                JSONSerialization.jsonObject(with: data) as? [String: Any]
            )
            let recorded = try #require(manifest["workspacePath"] as? String)
            #expect(recorded == link.standardizedFileURL.path)
            #expect(recorded.hasSuffix("/link-to-workspace"))
            // The project is keyed by the name of the folder as launched.
            #expect(url.deletingLastPathComponent().lastPathComponent
                == ProjectStorageKey.key(forProjectName: "link-to-workspace"))
        }
    }

    @Test
    func loadReturnsNilWithoutAFile() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            #expect(ProjectAgentSelectionStore.load(workspaceRootURL: workspace) == nil)
        }
    }

    @Test
    func loadReturnsTheNormalizedKeysOfASavedSelection() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            try ProjectAgentSelectionStore.save(
                agentIDs: ["Developer", "Reviewer-Custom"],
                workspaceRootURL: workspace
            )
            #expect(
                ProjectAgentSelectionStore.load(workspaceRootURL: workspace)
                    == ["developer", "reviewer-custom"]
            )
        }
    }

    @Test
    func anEmptySelectionIsALiteralSelection() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            try ProjectAgentSelectionStore.save(agentIDs: [String](), workspaceRootURL: workspace)
            #expect(ProjectAgentSelectionStore.load(workspaceRootURL: workspace) == [])
        }
    }

    @Test
    func loadTreatsAnUnreadableOrUnsupportedFileAsNoSelection() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            let url = ProjectAgentSelectionStore.manifestURL(workspaceRootURL: workspace)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let contents = [
                "not json at all",
                #"{"version":2,"workspacePath":"/x","agentIDs":["developer"]}"#,
                #"{"version":0,"workspacePath":"/x","agentIDs":["developer"]}"#,
                #"{"version":1,"agentIDs":["developer"]}"#,
                #"{"version":1,"workspacePath":"/x"}"#
            ]
            for content in contents {
                try Data(content.utf8).write(to: url)
                #expect(
                    ProjectAgentSelectionStore.load(workspaceRootURL: workspace) == nil,
                    "\(content)"
                )
            }
        }
    }

    @Test
    func aSiblingFileChangesNeitherLoadNorTheBytes() throws {
        try ProjectAgentSelectionTestSupport.withTemporaryProject { _, workspace in
            let manifestURL = ProjectAgentSelectionStore.manifestURL(workspaceRootURL: workspace)
            let directory = manifestURL.deletingLastPathComponent()
            let sibling = directory.appendingPathComponent("project.json")

            // The bytes and the selection a project gets without any sibling.
            try ProjectAgentSelectionStore.save(
                agentIDs: ["developer", "reviewer"],
                workspaceRootURL: workspace
            )
            let alone = try Data(contentsOf: manifestURL)
            let aloneSelection = ProjectAgentSelectionStore.load(workspaceRootURL: workspace)
            try FileManager.default.removeItem(at: manifestURL)

            for content in [
                #"{"paths":["\#(workspace.path)"],"version":1}"#,
                #"{"paths":[],"version":99}"#,
                "garbage"
            ] {
                try Data(content.utf8).write(to: sibling)
                #expect(ProjectAgentSelectionStore.load(workspaceRootURL: workspace) == nil)

                try ProjectAgentSelectionStore.save(
                    agentIDs: ["developer", "reviewer"],
                    workspaceRootURL: workspace
                )
                #expect(try Data(contentsOf: manifestURL) == alone, "\(content)")
                #expect(
                    ProjectAgentSelectionStore.load(workspaceRootURL: workspace)
                        == aloneSelection
                )
                // Neither does saving touch the sibling.
                #expect(try Data(contentsOf: sibling) == Data(content.utf8))
                try FileManager.default.removeItem(at: manifestURL)
            }
        }
    }
}
