//
//  ToolMutationClassifierTests.swift
//  ZenCODE
//

import Testing
@testable import ZenCODECore

/// After which tools the terminal and the macOS app read the git summary of
/// the status bar again.
@Suite
struct ToolMutationClassifierTests {
    @Test(arguments: [
        "local.write", "local.edit", "local.applyPatch",
        "local.exec", " local.exec ", "exec.job",
        "sample.restore", "sample.package", "agent.wait", "someServer.unknownTool"
    ])
    func toolsThatMayChangeFilesRefreshTheGitSummary(name: String) {
        #expect(ToolMutationClassifier.mayChangeWorkingTree(name))
    }

    @Test(arguments: ["local.read", "local.ls", "search.grep", "text.head", "memory.search", "tasks.list"])
    func coreReadOnlyToolsDoNotRefreshTheGitSummary(name: String) {
        #expect(!ToolMutationClassifier.mayChangeWorkingTree(name))
    }
}
