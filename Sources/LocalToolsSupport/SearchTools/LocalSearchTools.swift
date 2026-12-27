import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import FeatureKit
import ToolCore

/// Directories that are skipped by recursive text searches: VCS metadata and
/// build products dwarf real sources and produce noisy, slow matches.
let searchExcludedDirectories = [".git", ".build", ".swiftpm", "node_modules", "DerivedData"]

private func runGrep(
    pattern: String,
    path: URL,
    fileNameGlob: String? = nil,
    maximumMatches: Int?,
    options: [String],
    stdoutLineLimit: Int,
    context: FeatureContext
) async throws -> FeatureProcessResult {
    var arguments = ["-E", "-R", "-n", "-I"]
    arguments.append(contentsOf: searchExcludedDirectories.map { "--exclude-dir=\($0)" })
    if let fileNameGlob {
        arguments.append("--include=\(fileNameGlob)")
    }
    arguments.append(contentsOf: options)
    if let maximumMatches {
        arguments.append(contentsOf: ["-m", "\(maximumMatches)"])
    }
    let listsFilesOnly = options.contains("-l")
    if !listsFilesOnly {
        arguments.append("--null")
    }
    arguments.append(contentsOf: ["-e", pattern, "--", path.path])
    var lineLimit = stdoutLineLimit
    while true {
        let result = try await FeatureProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/grep"),
            arguments: arguments,
            workingDirectory: context.workingDirectory,
            environment: context.environment,
            timeout: 60,
            stdoutLineLimit: lineLimit
        )
        let output = GrepOutput(
            grepResultInterpretingLineLimit(result),
            listsFilesOnly: listsFilesOnly,
            protectedFiles: LocalProtectedFiles.current,
            fileNameGlob: fileNameGlob
        )
        // The lines of a hidden file must not take the place of the others.
        guard output.hidesLines, output.lineCount < stdoutLineLimit, wasStoppedByLineLimit(result) else {
            return output.result
        }
        lineLimit *= 2
    }
}

/// The file name glob in `glob`, where a leading `**/` adds nothing. grep's
/// `--include` knows neither folders nor `{a,b}` nor `!`: it would find nothing
/// without saying why.
private func fileNameGlob(_ glob: String?) throws -> String? {
    guard var name = glob?.nilIfBlank else {
        return nil
    }
    while name.hasPrefix("**/") {
        name.removeFirst(3)
    }
    guard !name.isEmpty, !name.hasPrefix("!"), !name.contains("/"), !name.contains("{") else {
        throw LocalToolsFeatureError.invalidArgument(
            "glob matches file names only, such as *.swift; folders, {a,b}, and ! are not supported. "
                + "Use path to search one folder, and one call for each file name glob."
        )
    }
    return name
}

/// Whether grep was stopped because it had written the lines asked for, and not
/// by the timeout or by the byte limit.
private func wasStoppedByLineLimit(_ result: FeatureProcessResult) -> Bool {
    result.stdoutWasTruncated
        && !result.timedOut
        && result.stdoutData.count < FeatureProcessRunner.defaultMaximumOutputBytesPerStream
}

/// `-m` bounds matches per file, not in total, so the callers' cut also stops
/// grep once stdout holds `stdoutLineLimit` complete lines. That run reads as a
/// completed one: no safety-limit banner, and grep's own exit status (matches
/// found, `2` if an error was already reported) instead of the stopping signal.
/// Errors grep would have met after the cut are not reported. Reaching the
/// 16 MiB byte bound or the timeout keeps the banner and the real exit status.
func grepResultInterpretingLineLimit(_ result: FeatureProcessResult) -> FeatureProcessResult {
    guard wasStoppedByLineLimit(result) else {
        return result
    }
    let exitCode: Int32
    switch result.exitCode {
    case 0, 1, 2:
        // grep finished on its own before the stop request.
        exitCode = result.exitCode
    default:
        exitCode = result.stderrData.isEmpty ? 0 : 2
    }
    return FeatureProcessResult(
        exitCode: exitCode,
        stdoutData: result.stdoutData,
        stderrData: result.stderrData,
        timedOut: result.timedOut,
        stdoutWasTruncated: false,
        stderrWasTruncated: result.stderrWasTruncated
    )
}

struct SearchGlobTool: FeatureTool {
    struct Input: Decodable, Sendable {
        let pattern: String?
        let path: String?
        let maxResults: Int?
        let max_results: Int?
    }

    static let name = "search.glob"
    static let description = "Finds files under a local path. Pass pattern for a glob such as **/*.swift; omit pattern to list files recursively. Contents of VCS and build directories (.git, .build, .swiftpm, node_modules, DerivedData) are not listed unless path is inside one or pattern names one."
    static let inputSchema = buildInputSchema([.string("pattern"), .string("path")] + CommonSchemaProperties.limit)

    func run(_ input: Input, context: FeatureContext) async throws -> String {
        try await LocalIOOffloader.run {
            try LocalToolsSupport.glob(input: input, context: context)
        }
    }
}

struct SearchGrepTool: FeatureTool {
    struct Input: Decodable, Sendable {
        let pattern: String?
        let path: String?
        let glob: String?
        let maxResults: Int?
        let max_results: Int?
        let context: Int?
        let filesOnly: Bool?
        let files_only: Bool?
    }

    static let name = "search.grep"
    static let description = "Searches text with grep from a local path. Use context for surrounding lines and filesOnly to list only matching file paths. VCS and build directories (.git, .build, .swiftpm, node_modules, DerivedData) are skipped. The search stops once maxResults is reached, so errors in files not yet searched are not reported."
    static let inputSchema = buildInputSchema(
        [.string("pattern"), .string("path"),
         .string("glob", description: "Search only the files whose name matches, for example *.swift.")]
            + CommonSchemaProperties.limit
            + [.number("context"), .boolean("filesOnly")],
        required: ["pattern"]
    )

    func run(_ input: Input, context: FeatureContext) async throws -> String {
        guard let pattern = input.pattern?.nilIfBlank else {
            throw LocalToolsFeatureError.missingArgument("pattern")
        }
        let path = try LocalToolsSupport.resolve(input.path ?? ".", context: context)
        let maxResults = max(1, input.maxResults ?? input.max_results ?? 200)
        let filesOnly = input.filesOnly ?? input.files_only ?? false
        var options: [String] = []
        if filesOnly {
            options.append("-l")
        } else if let contextLines = input.context, contextLines > 0 {
            options.append(contentsOf: ["-C", "\(min(contextLines, 20))"])
        }
        let result = try await runGrep(
            pattern: pattern, path: path,
            fileNameGlob: try fileNameGlob(input.glob),
            maximumMatches: maxResults < 10000 ? maxResults : nil,
            options: options,
            // The cut below keeps `maxResults` rendered lines, headers included;
            // context lines and `--` separators are stdout lines too, and each
            // stdout line renders as at least one line.
            stdoutLineLimit: maxResults,
            context: context
        )
        if result.exitCode == 1,
           result.stdout.isEmpty,
           result.stderr.isEmpty {
            return "No matches found."
        }
        return result.renderedProcessOutput
            .components(separatedBy: .newlines)
            .prefix(maxResults)
            .joined(separator: "\n")
    }
}

struct SearchLocateTool: FeatureTool {
    struct Input: Decodable, Sendable {
        let pattern: String?
        let path: String?
        let maxResults: Int?
        let max_results: Int?
        let context: Int?
    }

    static let name = "search.locate"
    static let description = "Locates text matches compactly and returns file:line snippets plus local.read suggestions for focused follow-up reads. The search stops once maxResults is reached, so errors in files not yet searched are not reported."
    static let inputSchema = buildInputSchema(
        [.string("pattern"), .string("path")]
            + CommonSchemaProperties.limit
            + [.number("context")],
        required: ["pattern"]
    )

    func run(_ input: Input, context: FeatureContext) async throws -> String {
        guard let pattern = input.pattern?.nilIfBlank else {
            throw LocalToolsFeatureError.missingArgument("pattern")
        }

        let path = try LocalToolsSupport.resolve(input.path ?? ".", context: context)
        let maxResults = min(max(1, input.maxResults ?? input.max_results ?? 40), 500)
        let result = try await runGrep(
            pattern: pattern, path: path, maximumMatches: maxResults,
            // Every match line yields one non-empty `path:line:` entry.
            options: [], stdoutLineLimit: maxResults, context: context
        )
        if result.exitCode == 1,
           result.stdout.isEmpty,
           result.stderr.isEmpty {
            return "No matches found."
        }

        let allMatchLines = result.stdout
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
        let matchLines = Array(allMatchLines.prefix(upTo: min(maxResults, allMatchLines.count)))
        var output = ["matches: \(matchLines.count)"]
        output.append(contentsOf: matchLines)

        let suggestions = readSuggestions(from: matchLines, contextLines: input.context ?? 20, maxSuggestions: 8)
        if !suggestions.isEmpty {
            output.append("suggested_reads:")
            output.append(contentsOf: suggestions)
        }
        if result.exitCode != 0,
           !result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            output.append("stderr:\n\(result.stderr)")
        }
        return output.joined(separator: "\n")
    }

    private func readSuggestions(from matchLines: [String], contextLines: Int, maxSuggestions: Int) -> [String] {
        let safeContext = min(max(contextLines, 0), 100)
        let readLimit = min(max((safeContext * 2) + 1, 20), 220)
        var seen = Set<String>()
        var suggestions: [String] = []
        for line in matchLines {
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count >= 3,
                  let lineNumber = Int(parts[1]) else {
                continue
            }
            let path = String(parts[0])
            let offset = max(1, lineNumber - (readLimit / 2))
            let key = "\(path):\(offset):\(readLimit)"
            guard seen.insert(key).inserted else {
                continue
            }
            suggestions.append("- local.read path=\"\(path)\" offset=\(offset) limit=\(readLimit)")
            if suggestions.count >= maxSuggestions {
                break
            }
        }
        return suggestions
    }
}

extension SearchGlobTool {
    static var presentation: ToolPresentationDefinition {
        .standard(title: "Files", action: "Find", kind: .search, targetKeyPaths: ["pattern", "path"])
    }
}

extension SearchGrepTool {
    static var presentation: ToolPresentationDefinition {
        .standard(title: "Text", action: "Search", kind: .search, targetKeyPaths: ["pattern"])
    }
}

extension SearchLocateTool {
    static var presentation: ToolPresentationDefinition {
        .standard(title: "Text", action: "Locate", kind: .search, targetKeyPaths: ["pattern"])
    }
}
