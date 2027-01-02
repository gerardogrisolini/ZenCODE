import Foundation
import FeatureKit
import ToolCore

struct GitStatusTool: GitArgumentTool {
    struct Input: Decodable, Sendable, GitWorkingDirectoryInput {
        static let pathSelectsWorkingDirectory = true
        let path: String?
        let workingDirectory: String?
    }

    static let name = "git.status"
    static let description = "Runs git status --short --branch in the working directory."
    static let inputSchema = buildInputSchema(CommonSchemaProperties.workingDirectory)
    static let command = FeatureReadOnlyGit.Command.status

    static func arguments(for _: Input) -> [String] {
        ["--short", "--branch"]
    }
}

struct GitDiffTool: GitArgumentTool {
    struct Input: Decodable, Sendable, GitWorkingDirectoryInput {
        let path: String?
        let workingDirectory: String?
        let staged: Bool?
        let cached: Bool?
        let file: String?
        let file_path: String?
        let filePath: String?
        let baseRevision: String?
        let base_revision: String?
        let base: String?
        let stat: Bool?
    }

    static let name = "git.diff"
    static let description = "Runs git diff. Pass staged=true for --staged, stat=true for the per-file summary only."
    static let inputSchema = buildInputSchema(
        CommonSchemaProperties.workingDirectory
            + CommonSchemaProperties.staged
            + [.string("file")]
            + CommonSchemaProperties.baseRevision
            + [.boolean("stat")]
    )
    static let command = FeatureReadOnlyGit.Command.diff

    static func arguments(for input: Input) throws -> [String] {
        var args = input.stat == true ? ["--stat"] : []
        if input.staged == true || input.cached == true {
            args.append("--cached")
        }
        if let baseRevision = firstNonBlank(input.baseRevision, input.base_revision, input.base) {
            args.append(try GitToolsSupport.positional(baseRevision, named: "baseRevision"))
        }
        if let file = firstNonBlank(input.file, input.file_path, input.filePath, input.path) {
            args.append("--")
            args.append(file)
        }
        return args
    }
}

struct GitShowTool: GitArgumentTool {
    struct Input: Decodable, Sendable, GitWorkingDirectoryInput {
        let path: String?
        let workingDirectory: String?
        let revision: String?
        let rev: String?
        let commit: String?
        let file: String?
        let file_path: String?
        let filePath: String?
        let stat: Bool?
    }

    static let name = "git.show"
    static let description = "Runs git show for a revision or object. Pass stat=true for the per-file summary only."
    static let inputSchema = buildInputSchema(
        [.string("revision")]
            + CommonSchemaProperties.pathAliases
            + [.string("workingDirectory"), .boolean("stat")]
    )
    static let command = FeatureReadOnlyGit.Command.show

    static func arguments(for input: Input) throws -> [String] {
        let revision = try GitToolsSupport.positional(
            firstNonBlank(input.revision, input.rev, input.commit) ?? "HEAD",
            named: "revision"
        )
        var args = input.stat == true ? ["--stat", revision] : [revision]
        if let file = firstNonBlank(input.file, input.file_path, input.filePath, input.path) {
            args.append("--")
            args.append(file)
        }
        return args
    }
}

struct GitLogTool: GitArgumentTool {
    struct Input: Decodable, Sendable, GitWorkingDirectoryInput {
        let path: String?
        let workingDirectory: String?
        let limit: Int?
        let n: Int?
        let file: String?
        let file_path: String?
        let filePath: String?
    }

    static let name = "git.log"
    static let description = "Runs git log --oneline. Pass file to limit it to a file or folder."
    static let inputSchema = buildInputSchema(
        CommonSchemaProperties.workingDirectory
            + [.number("limit"), .string("file")]
    )
    static let command = FeatureReadOnlyGit.Command.log

    static func arguments(for input: Input) -> [String] {
        let limit = max(1, min(input.limit ?? input.n ?? 20, 200))
        var args = ["--oneline", "-n", "\(limit)"]
        if let file = firstNonBlank(input.file, input.file_path, input.filePath, input.path) {
            args.append("--")
            args.append(file)
        }
        return args
    }
}

struct GitBlameTool: GitArgumentTool {
    struct Input: Decodable, Sendable, GitWorkingDirectoryInput {
        let path: String?
        let workingDirectory: String?
        let file: String?
        let file_path: String?
        let startLine: Int?
        let endLine: Int?
    }

    static let name = "git.blame"
    static let description = "Shows git blame for a file, optionally scoped to a line range."
    static let inputSchema = buildInputSchema(
        [.string("file"),
         .string("workingDirectory"),
         .number("startLine"), .number("endLine")],
        required: ["file"]
    )
    static let command = FeatureReadOnlyGit.Command.blame

    static func arguments(for input: Input) throws -> [String] {
        guard let file = firstNonBlank(input.file, input.path, input.file_path) else {
            throw GitToolsFeatureError.missingArgument("file")
        }
        var args: [String] = []
        if let range = try lineRange(startLine: input.startLine, endLine: input.endLine) {
            args.append(contentsOf: ["-L", range])
        }
        args.append("--")
        args.append(file)
        return args
    }

    /// `-L` value for the requested bounds: `start,end`, an open `start,` or
    /// `,end` when only one bound is given, nil when none is. Line numbers are
    /// 1-based; a non-positive bound is rejected instead of being handed to git.
    static func lineRange(startLine: Int?, endLine: Int?) throws -> String? {
        for (name, value) in [("startLine", startLine), ("endLine", endLine)] {
            if let value, value < 1 {
                throw GitToolsFeatureError.permissionDenied("Argument '\(name)' must be a 1-based line number, got \(value).")
            }
        }
        switch (startLine, endLine) {
        case (nil, nil):
            return nil
        case let (start?, end?):
            return "\(start),\(end)"
        case let (start?, nil):
            return "\(start),"
        case let (nil, end?):
            return ",\(end)"
        }
    }
}
