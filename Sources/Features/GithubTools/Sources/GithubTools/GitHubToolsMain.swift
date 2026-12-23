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
