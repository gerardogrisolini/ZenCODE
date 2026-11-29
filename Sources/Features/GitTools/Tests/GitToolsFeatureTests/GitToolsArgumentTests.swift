import Foundation
import Testing
@testable import GitToolsFeature

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

@Suite("GitTools argument hardening")
struct GitToolsArgumentTests {
    @Test func pushRejectsForceAsRemote() throws {
        let input = try decode(GitPushTool.Input.self, #"{"remote":"--force","branch":"main"}"#)
        #expect(throws: GitToolsFeatureError.self) { try GitPushTool.arguments(for: input) }
    }

    @Test func pushRejectsForcedRefspec() throws {
        let input = try decode(GitPushTool.Input.self, #"{"remote":"origin","refspec":"+refs/heads/main:refs/heads/main"}"#)
        #expect(throws: GitToolsFeatureError.self) { try GitPushTool.arguments(for: input) }
    }

    @Test func pushRejectsExtHelper() throws {
        let input = try decode(GitPushTool.Input.self, #"{"remote":"EXT::sh -c id","branch":"main"}"#)
        #expect(throws: GitToolsFeatureError.self) { try GitPushTool.arguments(for: input) }
        let fd = try decode(GitPushTool.Input.self, #"{"remote":"fd::3","branch":"main"}"#)
        #expect(throws: GitToolsFeatureError.self) { try GitPushTool.arguments(for: fd) }
    }





    @Test func revisionArgumentsAreValidated() throws {
        let diff = try decode(GitDiffTool.Input.self, #"{"baseRevision":"--output=/tmp/x"}"#)
        #expect(throws: GitToolsFeatureError.self) { try GitDiffTool.arguments(for: diff) }
        let show = try decode(GitShowTool.Input.self, #"{"revision":"--help"}"#)
        #expect(throws: GitToolsFeatureError.self) { try GitShowTool.arguments(for: show) }
        let branch = try decode(GitBranchTool.Input.self, #"{"contains":"-x"}"#)
        #expect(throws: GitToolsFeatureError.self) { try GitBranchTool.arguments(for: branch) }
        let sw = try decode(GitSwitchTool.Input.self, #"{"branch":"--orphan"}"#)
        #expect(throws: GitToolsFeatureError.self) { try GitSwitchTool.arguments(for: sw) }
        let stash = try decode(GitStashTool.Input.self, #"{"action":"drop","stash":"--all"}"#)
        #expect(throws: GitToolsFeatureError.self) { try GitToolsSupport.gitStashArguments(action: "drop", input: stash) }
    }






    @Test func pullDefaultsToFastForwardOnly() throws {
        let plain = try decode(GitPullTool.Input.self, #"{}"#)
        #expect(try GitPullTool.arguments(for: plain) == ["pull", "--ff-only"])
        let rebase = try decode(GitPullTool.Input.self, #"{"rebase":true,"remote":"origin","branch":"main"}"#)
        #expect(try GitPullTool.arguments(for: rebase) == ["pull", "--rebase", "origin", "main"])
        let merge = try decode(GitPullTool.Input.self, #"{"ffOnly":false}"#)
        #expect(try GitPullTool.arguments(for: merge) == ["pull"])
    }
}
