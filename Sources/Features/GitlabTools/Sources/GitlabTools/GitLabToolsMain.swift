import FeatureKit
import Foundation
import ToolCore

enum GitLabToolCatalog {
    static let tools: [AnyFeatureTool] = [
        AnyFeatureTool(GitLabAuthStatusTool()),
        AnyFeatureTool(GitLabSetupTool()),
        AnyFeatureTool(GitLabProjectGetTool()),
        AnyFeatureTool(GitLabMRListTool()),
        AnyFeatureTool(GitLabMRGetTool()),
        AnyFeatureTool(GitLabMRChangesTool()),
        AnyFeatureTool(GitLabMRCreateTool()),
        AnyFeatureTool(GitLabMRUpdateTool()),
        AnyFeatureTool(GitLabMRMergeTool()),
        AnyFeatureTool(GitLabMRCommentTool()),
        AnyFeatureTool(GitLabMRApproveTool()),
        AnyFeatureTool(GitLabMRDiscussionsTool()),
        AnyFeatureTool(GitLabIssueListTool()),
        AnyFeatureTool(GitLabIssueGetTool()),
        AnyFeatureTool(GitLabIssueCreateTool()),
        AnyFeatureTool(GitLabIssueUpdateTool()),
        AnyFeatureTool(GitLabIssueCommentTool()),
        AnyFeatureTool(GitLabPipelineListTool()),
        AnyFeatureTool(GitLabPipelineGetTool()),
        AnyFeatureTool(GitLabJobLogsTool()),
        AnyFeatureTool(GitLabPipelineCreateTool()),
        AnyFeatureTool(GitLabPipelineRetryTool()),
        AnyFeatureTool(GitLabPipelineCancelTool()),
        AnyFeatureTool(GitLabJobRetryTool()),
        AnyFeatureTool(GitLabJobCancelTool()),
        AnyFeatureTool(GitLabJobPlayTool()),
        AnyFeatureTool(GitLabJobArtifactsTool()),
        AnyFeatureTool(GitLabReleaseListTool()),
        AnyFeatureTool(GitLabReleaseGetTool()),
        AnyFeatureTool(GitLabReleaseCreateTool()),
        AnyFeatureTool(GitLabReleaseUpdateTool()),
        AnyFeatureTool(GitLabAPITool())
    ]
}

@main
struct GitLabToolsFeatureMain {
    static func main() async {
        if CommandLine.arguments.dropFirst().contains("--setup") {
            let exitCode = await GitLabSetupRunner.run()
            FeatureProcessProtocol.terminate(code: exitCode)
        }
        await FeatureRunner.run(GitLabToolCatalog.tools)
    }
}
