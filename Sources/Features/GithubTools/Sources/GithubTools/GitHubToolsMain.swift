import FeatureKit
import Foundation
import ToolCore

enum GitHubToolCatalog {
    static let tools: [AnyFeatureTool] = [
        AnyFeatureTool(GitHubAuthStatusTool()),
        AnyFeatureTool(GitHubSetupTool()),
        AnyFeatureTool(GitHubRepoGetTool()),
        AnyFeatureTool(GitHubPRListTool()),
        AnyFeatureTool(GitHubPRGetTool()),
        AnyFeatureTool(GitHubPRCreateTool()),
        AnyFeatureTool(GitHubPRUpdateTool()),
        AnyFeatureTool(GitHubPRMergeTool()),
        AnyFeatureTool(GitHubPRFilesTool()),
        AnyFeatureTool(GitHubPRCommentTool()),
        AnyFeatureTool(GitHubPRReviewTool()),
        AnyFeatureTool(GitHubPRRequestReviewersTool()),
        AnyFeatureTool(GitHubIssueListTool()),
        AnyFeatureTool(GitHubIssueGetTool()),
        AnyFeatureTool(GitHubIssueCreateTool()),
        AnyFeatureTool(GitHubIssueUpdateTool()),
        AnyFeatureTool(GitHubIssueCommentTool()),
        AnyFeatureTool(GitHubWorkflowListTool()),
        AnyFeatureTool(GitHubRunListTool()),
        AnyFeatureTool(GitHubRunGetTool()),
        AnyFeatureTool(GitHubJobLogsTool()),
        AnyFeatureTool(GitHubRunRerunTool()),
        AnyFeatureTool(GitHubRunCancelTool()),
        AnyFeatureTool(GitHubWorkflowDispatchTool()),
        AnyFeatureTool(GitHubArtifactListTool()),
        AnyFeatureTool(GitHubReleaseListTool()),
        AnyFeatureTool(GitHubReleaseGetTool()),
        AnyFeatureTool(GitHubReleaseCreateTool()),
        AnyFeatureTool(GitHubReleaseUpdateTool()),
        AnyFeatureTool(GitHubAPITool())
    ]

    /// Specs in catalog order, for tests and documentation.
    static let specs: [GHToolSpec] = [
        GitHubAuthStatusTool.spec, GitHubSetupTool.spec, GitHubRepoGetTool.spec,
        GitHubPRListTool.spec, GitHubPRGetTool.spec, GitHubPRCreateTool.spec, GitHubPRUpdateTool.spec,
        GitHubPRMergeTool.spec, GitHubPRFilesTool.spec, GitHubPRCommentTool.spec, GitHubPRReviewTool.spec,
        GitHubPRRequestReviewersTool.spec,
        GitHubIssueListTool.spec, GitHubIssueGetTool.spec, GitHubIssueCreateTool.spec,
        GitHubIssueUpdateTool.spec, GitHubIssueCommentTool.spec,
        GitHubWorkflowListTool.spec, GitHubRunListTool.spec, GitHubRunGetTool.spec, GitHubJobLogsTool.spec,
        GitHubRunRerunTool.spec, GitHubRunCancelTool.spec, GitHubWorkflowDispatchTool.spec,
        GitHubArtifactListTool.spec,
        GitHubReleaseListTool.spec, GitHubReleaseGetTool.spec, GitHubReleaseCreateTool.spec,
        GitHubReleaseUpdateTool.spec,
        GitHubAPITool.spec
    ]
}

@main
struct GitHubToolsFeatureMain {
    static func main() async {
        if CommandLine.arguments.dropFirst().contains("--setup") {
            let exitCode = await GitHubSetupRunner.run()
            FeatureProcessProtocol.terminate(code: exitCode)
        }
        await FeatureRunner.run(GitHubToolCatalog.tools)
    }
}
