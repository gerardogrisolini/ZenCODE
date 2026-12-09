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

    /// Specs in catalog order, for tests and documentation.
    static let specs: [GLToolSpec] = [
        GitLabAuthStatusTool.spec, GitLabSetupTool.spec, GitLabProjectGetTool.spec,
        GitLabMRListTool.spec, GitLabMRGetTool.spec, GitLabMRChangesTool.spec, GitLabMRCreateTool.spec,
        GitLabMRUpdateTool.spec, GitLabMRMergeTool.spec, GitLabMRCommentTool.spec, GitLabMRApproveTool.spec,
        GitLabMRDiscussionsTool.spec,
        GitLabIssueListTool.spec, GitLabIssueGetTool.spec, GitLabIssueCreateTool.spec,
        GitLabIssueUpdateTool.spec, GitLabIssueCommentTool.spec,
        GitLabPipelineListTool.spec, GitLabPipelineGetTool.spec, GitLabJobLogsTool.spec,
        GitLabPipelineCreateTool.spec, GitLabPipelineRetryTool.spec, GitLabPipelineCancelTool.spec,
        GitLabJobRetryTool.spec, GitLabJobCancelTool.spec, GitLabJobPlayTool.spec, GitLabJobArtifactsTool.spec,
        GitLabReleaseListTool.spec, GitLabReleaseGetTool.spec, GitLabReleaseCreateTool.spec,
        GitLabReleaseUpdateTool.spec,
        GitLabAPITool.spec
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
