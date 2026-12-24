import FeatureKit
import ToolCore

// What the git tools declare to their host. A tool without a declaration here
// may change the workspace or the repository and needs no consent of its own.

private let observation = ToolHostContract(effect: .observation)

extension GitStatusTool {
    static var hostContract: ToolHostContract? { observation }
}

extension GitDiffTool {
    static var hostContract: ToolHostContract? { observation }
}

extension GitLogTool {
    static var hostContract: ToolHostContract? { observation }
}

extension GitShowTool {
    static var hostContract: ToolHostContract? { observation }
}

extension GitGrepTool {
    static var hostContract: ToolHostContract? { observation }
}

extension GitLsFilesTool {
    static var hostContract: ToolHostContract? { observation }
}

extension GitBlameTool {
    static var hostContract: ToolHostContract? { observation }
}

extension GitBranchTool {
    static var hostContract: ToolHostContract? { observation }
}

extension GitRemoteTool {
    static var hostContract: ToolHostContract? { observation }
}

extension GitRestoreTool {
    static var hostContract: ToolHostContract? {
        ToolHostContract(
            requiresPreflight: true,
            fileAccess: ToolFileAccess(
                editsFilesWhen: ["worktree", "discardChanges"],
                locations: [ToolPathArgument(keys: ["paths", "path"], style: .pathspec, baseKey: "workingDirectory")]
            )
        )
    }
}

extension GitPushTool {
    static var hostContract: ToolHostContract? { ToolHostContract(requiresPreflight: true) }
}
