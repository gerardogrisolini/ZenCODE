import Foundation
import FeatureKit
import ToolCore

private func gitPresentation(
    title: String,
    action: String,
    targetKeys: [String] = ["path", "workingDirectory"]
) -> ToolPresentationDefinition {
    .standard(title: title, action: action, kind: .read, targetKeyPaths: targetKeys)
}

extension GitStatusTool {
    static var presentation: ToolPresentationDefinition { gitPresentation(title: "Git status", action: "Inspect") }
}

extension GitDiffTool {
    static var presentation: ToolPresentationDefinition {
        ToolPresentationDefinition(
            title: "Git diff",
            action: "Inspect",
            kind: .read,
            target: .argument(["file_path", "file", "baseRevision", "base_revision", "base", "path"], format: .text),
            sections: [
                .parameters(),
                .code(label: "diff", value: .resultOutput(), languageHint: .literal("diff"))
            ],
            summary: ToolPresentationSummaryDefinition(value: .resultSummary(), strategy: .firstLine, label: "summary")
        )
    }
}

extension GitShowTool {
    static var presentation: ToolPresentationDefinition {
        gitPresentation(title: "Git object", action: "Show", targetKeys: ["revision", "rev", "commit", "file_path", "path"])
    }
}

extension GitLogTool {
    static var presentation: ToolPresentationDefinition {
        gitPresentation(
            title: "Git history",
            action: "List",
            targetKeys: ["file", "file_path", "filePath", "path", "workingDirectory"]
        )
    }
}

extension GitBlameTool {
    static var presentation: ToolPresentationDefinition {
        gitPresentation(title: "Git blame", action: "Inspect", targetKeys: ["file", "file_path", "path"])
    }
}
