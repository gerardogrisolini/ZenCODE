import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import GitToolsFeature

/// What `git.push` and `git.restore` ask the user before they run, and what the
/// git tools declare to their host.
@Suite
struct GitToolsConsentTests {
    /// Runs `body` with a session directory that has a second repository folder
    /// in it.
    private func withSession(_ body: (FeatureContext) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("git-consent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("other repo"), withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(FeatureContext(workingDirectory: root, environment: [:]))
    }

    /// The preflight of the arguments as the host sends them.
    private func authorization(
        _ tool: some FeatureTool, _ json: String, _ context: FeatureContext
    ) async throws -> FeatureToolAuthorization? {
        try await AnyFeatureTool(tool).preflight(inputData: Data(json.utf8), context: context).authorization
    }

    @Test
    func aPushShowsTheCommandItRuns() async throws {
        try await withSession { context in
            let commands = [
                "{}": "git push",
                #"{"remote":"origin"}"#: "git push origin",
                #"{"remote":"origin","branch":"main"}"#: "git push origin main",
                #"{"remote":"origin","refspec":"main:release"}"#: "git push origin main:release",
                #"{"remote":"origin","branch":"main","forceWithLease":true}"#: "git push --force-with-lease origin main",
                #"{"remote":"origin","branch":"main","force_with_lease":true}"#: "git push --force-with-lease origin main",
                #"{"remote":"/tmp/my repo","branch":"it's"}"#: #"git push '/tmp/my repo' 'it'\''s'"#,
                #"{"remote":"origin","branch":"main","dryRun":false}"#: "git push origin main",
                #"{"remote":"origin","branch":"main","setUpstream":true,"tags":true}"#:
                    "git push --set-upstream --tags origin main",
            ]
            for (json, command) in commands {
                let asked = try await authorization(GitPushTool(), json, context)
                #expect(asked == .operation(title: "Push to remote", command: command, destructive: true), "\(json)")
            }
        }
    }

    /// `branch` wins over `refspec` when the push runs, so it is what is shown.
    @Test
    func aPushWithBothSpellingsShowsTheOneItSends() async throws {
        try await withSession { context in
            let json = #"{"remote":"origin","branch":"main","refspec":"feature"}"#
            let input = try JSONDecoder().decode(GitPushTool.Input.self, from: Data(json.utf8))
            #expect(try GitPushTool.arguments(for: input) == ["push", "origin", "main"])
            let asked = try await authorization(GitPushTool(), json, context)
            #expect(asked == .operation(title: "Push to remote", command: "git push origin main", destructive: true))
        }
    }

    @Test(arguments: ["dryRun", "dry_run"])
    func aDryRunNeedsNoConsent(key: String) async throws {
        try await withSession { context in
            let asked = try await authorization(GitPushTool(), #"{"remote":"origin","\#(key)":true}"#, context)
            #expect(asked == nil)
        }
    }

    /// The command is the one that runs, `--` included.
    @Test
    func discardingWorktreeChangesShowsWhatIsLost() async throws {
        try await withSession { context in
            let commands = [
                #""paths":["a.swift","b c.swift"]"#: "git restore --worktree -- a.swift 'b c.swift'",
                #""path":"a.swift""#: "git restore --worktree -- a.swift",
                #""paths":["a.swift"],"path":"b.swift""#: "git restore --worktree -- a.swift",
                #""staged":true,"path":"a.swift""#: "git restore --staged --worktree -- a.swift",
                #""staged":false"#: "git restore --worktree -- .",
                #""path":"--staged""#: "git restore --worktree -- --staged",
            ]
            for (arguments, command) in commands {
                let json = #"{"worktree":true,"discardChanges":true,\#(arguments)}"#
                let asked = try await authorization(GitRestoreTool(), json, context)
                let input = try JSONDecoder().decode(GitRestoreTool.Input.self, from: Data(json.utf8))
                let executed = try GitRestoreTool.arguments(for: input)
                #expect(command == (["git"] + executed.map(FeatureShellQuoting.quoted)).joined(separator: " "))
                #expect(
                    asked == .operation(title: "Discard worktree changes", command: command, destructive: true),
                    "\(arguments)"
                )
            }
        }
    }

    @Test
    func unstagingNeedsNoConsent() async throws {
        try await withSession { context in
            for json in [#"{"staged":true,"path":"a.swift"}"#, #"{"staged":true,"discardChanges":true}"#] {
                let asked = try await authorization(GitRestoreTool(), json, context)
                #expect(asked == nil)
            }
        }
    }

    /// The directory is the one the command runs in: `path` selects it for a push
    /// and is a pathspec for a restore.
    @Test
    func anotherDirectoryIsShown() async throws {
        try await withSession { context in
            let other = context.workingDirectory.appendingPathComponent("other repo").path
            func command(_ tool: some FeatureTool, _ json: String) async throws -> String? {
                guard case let .operation(_, command, _)? = try await authorization(tool, json, context) else { return nil }
                return command
            }
            for json in [#"{"workingDirectory":"other repo"}"#, #"{"path":"other repo"}"#] {
                let push = try await command(GitPushTool(), json)
                #expect(push == "git -C '\(other)' push")
            }
            let here = try await command(GitPushTool(), #"{"workingDirectory":"."}"#)
            #expect(here == "git push")
            let restore = try await command(
                GitRestoreTool(),
                #"{"worktree":true,"discardChanges":true,"path":"a","workingDirectory":"other repo"}"#
            )
            #expect(restore == "git -C '\(other)' restore --worktree -- a")
        }
    }

    /// A call that would fail anyway is refused before anyone is asked.
    @Test
    func invalidArgumentsAreRefusedBeforeTheRequest() async throws {
        try await withSession { context in
            for json in [
                #"{"remote":"--exec=x"}"#, #"{"remote":"ext::sh -c x"}"#, #"{"remote":"origin","branch":"+main"}"#,
                #"{"setUpstream":true}"#, #"{"workingDirectory":"missing"}"#, #"{"dryRun":"yes"}"#,
            ] {
                await #expect(throws: (any Error).self, "\(json)") {
                    try await authorization(GitPushTool(), json, context)
                }
            }
            for json in ["{}", #"{"worktree":true}"#] {
                await #expect(throws: GitToolsFeatureError.self, "\(json)") {
                    try await authorization(GitRestoreTool(), json, context)
                }
            }
        }
    }

    @Test
    func theDeclaredContracts() {
        #expect(GitPushTool.hostContract == ToolHostContract(requiresPreflight: true))
        #expect(GitRestoreTool.hostContract == ToolHostContract(
            requiresPreflight: true,
            fileAccess: ToolFileAccess(
                editsFilesWhen: ["worktree", "discardChanges"],
                locations: [ToolPathArgument(keys: ["paths", "path"], style: .pathspec, baseKey: "workingDirectory")]
            )
        ))
        let observations: [any FeatureTool.Type] = [
            GitStatusTool.self, GitDiffTool.self, GitLogTool.self, GitShowTool.self, GitGrepTool.self,
            GitLsFilesTool.self, GitBlameTool.self, GitBranchTool.self, GitRemoteTool.self,
        ]
        for tool in observations {
            #expect(tool.hostContract == ToolHostContract(effect: .observation), "\(tool.name)")
        }
        let mutations: [any FeatureTool.Type] = [
            GitAddTool.self, GitCommitTool.self, GitFetchTool.self, GitPullTool.self, GitStashTool.self, GitSwitchTool.self,
        ]
        for tool in mutations {
            #expect(tool.hostContract == nil, "\(tool.name)")
        }
    }
}
