import Foundation
import FeatureKit
import ToolCore

public enum GitToolsFeatureRunner {
    static let tools = [
        AnyFeatureTool(GitStatusTool()),
        AnyFeatureTool(GitDiffTool()),
        AnyFeatureTool(GitShowTool()),
        AnyFeatureTool(GitLogTool()),
        AnyFeatureTool(GitBlameTool())
    ]

    public static func run() async {
        await FeatureRunner.run(tools)
    }
}
