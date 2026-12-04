//
//  ToolCallPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import LocalToolsSupport
import ToolCore

/// Shared presentation metadata for direct-agent tool calls.
public enum ToolCallPresentation {
    public static func resolved(
        for toolCall: DirectAgentToolCall,
        result: DirectAgentToolResult? = nil,
        mode: ToolPresentationMode
    ) -> ResolvedToolPresentation {
        ToolPresentationResolver.resolve(
            call: toolCall,
            result: result,
            mode: mode
        )
    }

    /// Keeps the exact tool identity visible to compact clients such as ACP,
    /// while appending the safest available target context when one exists.
    public static func toolTitle(for toolCall: DirectAgentToolCall) -> String {
        guard let target = compactTarget(for: toolCall) else {
            return toolCall.name
        }
        return "\(toolCall.name) \(target)"
    }

    /// The compact target a client shows next to a call's tool name, the one
    /// ``toolTitle(for:)`` appends to it: the tool-owned compact target (with a
    /// safe scalar argument or the tool's semantic title when it has none) for
    /// a call that carries a presentation, and a safe scalar argument alone
    /// (`path`, `command`, and the like) for one that does not.
    ///
    /// - Parameter toolCall: The call, completed with its descriptor's
    ///   presentation when the caller knows it.
    /// - Returns: The target, or `nil` when the call has none, as for a tool
    ///   without arguments.
    public static func compactTarget(for toolCall: DirectAgentToolCall) -> String? {
        if toolCall.presentation != nil {
            return compactDisplayTarget(
                for: toolCall,
                presentation: resolved(for: toolCall, mode: .compact)
            )
        }
        return fallbackArgumentTarget(for: toolCall)
    }

    public static func toolIcon(for toolName: String) -> String {
        "🛠️"
    }

    /// Formats the elapsed time of a tool call the way every client writes it
    /// (TUI, Telegram, ACP, and the Zen app), always with the `en_US_POSIX`
    /// locale so the decimal separator never depends on the user's region.
    ///
    /// - One second or more: seconds with two decimals (`1.25s`).
    /// - Below one second: milliseconds, with two decimals under 10ms
    ///   (`8.40ms`), one decimal under 100ms (`45.5ms`), none from 100ms
    ///   (`420ms`).
    /// - Positive but below 0.01ms: `<0.01ms`.
    /// - Zero or negative: `0ms`.
    ///
    /// - Parameter duration: The elapsed time measured by the tool executor.
    /// - Returns: The compact, human-readable duration text.
    public static func elapsedTimeText(_ duration: Duration) -> String {
        let seconds = max(
            0,
            Double(duration.components.seconds)
                + Double(duration.components.attoseconds) / 1_000_000_000_000_000_000
        )
        let locale = Locale(identifier: "en_US_POSIX")
        guard seconds < 1 else {
            return String(format: "%.2fs", locale: locale, seconds)
        }

        let milliseconds = seconds * 1_000
        guard milliseconds > 0 else {
            return "0ms"
        }
        guard milliseconds >= 0.01 else {
            return "<0.01ms"
        }

        let format = milliseconds < 10 ? "%.2fms" : milliseconds < 100 ? "%.1fms" : "%.0fms"
        return String(format: format, locale: locale, milliseconds)
    }

    private static let locationStringArgumentKeys = [
        "path",
        "file_path",
        "sourcePath",
        "destinationPath",
        "workingDirectory",
        "filePath",
        "sourceFilePath",
        "directoryPath"
    ]

    private static let readFilesPathArrayArgumentKeys = ["paths", "file_paths"]

    /// The two paths of the Xcode move tool: the canonical names its feature
    /// normalizes a request to, and the aliases it accepts (`from`/`to` and
    /// their snake_case forms). The bridge sees the arguments as the model
    /// issued them, so every spelling must reach the file the move touches.
    private static let xcodeMoveSourcePathKeys = ["sourcePath", "source_path", "from"]
    private static let xcodeMoveDestinationPathKeys = ["destinationPath", "destination_path", "to"]

    /// Conservative, name-independent fallback keys for compact rendering.
    /// Payload-like fields such as `content`, `message`, `prompt`, credentials,
    /// and tokens are deliberately excluded: a tool that wants to expose one of
    /// those values must opt in through its own presentation definition.
    private static let compactFallbackStringArgumentKeys = [
        "file_path",
        "filePath",
        "file_name",
        "fileName",
        "filename",
        "file",
        "sourceFilePath",
        "sourcePath",
        "destinationPath",
        "directoryPath",
        "path",
        "workingDirectory",
        "working_directory",
        "identifier",
        "id",
        "name",
        "query",
        "pattern",
        "command",
        "url",
        "uri"
    ]

    /// `workingDirectory` is the session working directory used by the tools
    /// themselves to resolve relative arguments. Consumers that report absolute
    /// locations (such as ACP clients) must pass it, otherwise a relative
    /// argument would be resolved against the agent process directory, which is
    /// chosen by the launching client and is unrelated to the session workspace.
    public static func toolLocations(
        for toolCall: DirectAgentToolCall,
        workingDirectory: URL? = nil
    ) -> [[String: Any]] {
        var seen = Set<String>()
        var locations: [[String: Any]] = []

        switch toolCall.name {
        case "xcode.XcodeMV":
            appendLocations(
                xcodeMovePaths(from: toolCall.argumentsObject),
                workingDirectory: workingDirectory,
                seen: &seen,
                locations: &locations
            )
        case "git.restore":
            let repository = gitRepositoryDirectory(
                from: toolCall.argumentsObject,
                workingDirectory: workingDirectory
            )
            for pathspec in gitRestorePaths(from: toolCall.argumentsObject) {
                let path = resolvedPathspec(pathspec, in: repository)
                guard seen.insert(path).inserted else { continue }
                locations.append(["path": path])
            }
        default:
            appendLocations(
                stringArguments(from: toolCall.argumentsObject, keys: locationStringArgumentKeys),
                workingDirectory: workingDirectory,
                seen: &seen,
                locations: &locations
            )
            if toolCall.name == "local.multiRead" {
                appendLocations(
                    pathArrayArguments(from: toolCall.argumentsObject, keys: readFilesPathArrayArgumentKeys),
                    workingDirectory: workingDirectory,
                    seen: &seen,
                    locations: &locations
                )
            }
            if toolCall.name == "local.applyPatch" {
                appendLocations(
                    patchPathTargets(from: toolCall.argumentsObject),
                    workingDirectory: workingDirectory,
                    seen: &seen,
                    locations: &locations
                )
            }
        }
        return locationsWithoutAncestorDuplicates(locations)
    }

    /// The source and the destination of an Xcode move, one per role, in the
    /// order the feature resolves the aliases. A role given twice resolves to
    /// the first spelling only, as the normalized request does.
    private static func xcodeMovePaths(from arguments: [String: Any]) -> [String] {
        [xcodeMoveSourcePathKeys, xcodeMoveDestinationPathKeys].compactMap { keys in
            stringArgument(arguments, keys: keys)
        }
    }

    /// The paths of a `git.restore`: `paths` wins over `path`, as the tool
    /// passes `paths ?? path ?? ["."]` to git, and a JSON `null` (decoded as
    /// `nil`) leaves `path` in charge. Every value after `--` is a pathspec the
    /// tool resolves itself, so a collective one (`.`, a glob, or pathspec
    /// magic) names no single file and is never a location. The value is
    /// returned as it is: git does not trim it and no shell expands its `~`.
    private static func gitRestorePaths(from arguments: [String: Any]) -> [String] {
        let paths: [String]
        if let rawPaths = arguments["paths"], !(rawPaths is NSNull) {
            paths = (rawPaths as? [String])
                ?? (rawPaths as? [Any])?.compactMap { $0 as? String }
                ?? []
        } else if let path = arguments["path"] as? String {
            paths = [path]
        } else {
            paths = []
        }
        return paths.filter(isExplicitPathspec)
    }

    /// The directory the git tool runs in, which every relative pathspec of a
    /// `git.restore` resolves against: `workingDirectory` is the repository
    /// (a session-relative or absolute path), and a missing one is the session
    /// working directory, exactly as the tool resolves it. The directory is
    /// where the paths resolve, never a file the call names, so it is not a
    /// location.
    private static func gitRepositoryDirectory(
        from arguments: [String: Any],
        workingDirectory: URL?
    ) -> URL {
        let argument = (arguments["workingDirectory"] as? String)?.nilIfBlank ?? "."
        return URL(
            fileURLWithPath: resolvedLocationPath(argument, workingDirectory: workingDirectory),
            isDirectory: true
        )
    }

    private static func isExplicitPathspec(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "./", !trimmed.hasPrefix(":") else {
            return false
        }
        return !trimmed.contains { "*?[]".contains($0) }
    }

    /// Resolves a git pathspec against the repository directory as git does,
    /// keeping its value literal: no shell expands `~`, and the spaces of a
    /// name are part of it. An absolute pathspec stays absolute.
    private static func resolvedPathspec(_ pathspec: String, in repository: URL) -> String {
        guard !pathspec.hasPrefix("/") else {
            return URL(fileURLWithPath: pathspec).standardizedFileURL.path
        }
        return repository
            .appendingPathComponent(pathspec)
            .standardizedFileURL
            .path
    }

    private static func appendLocations(
        _ paths: [String],
        workingDirectory: URL?,
        seen: inout Set<String>,
        locations: inout [[String: Any]]
    ) {
        for path in paths {
            let normalizedPath = resolvedLocationPath(path, workingDirectory: workingDirectory)
            guard seen.insert(normalizedPath).inserted else {
                continue
            }
            locations.append(["path": normalizedPath])
        }
    }

    /// Mirrors the path resolution performed by the tool runtime itself, so a
    /// reported location points at the file the tool actually touched.
    private static func resolvedLocationPath(
        _ path: String,
        workingDirectory: URL?
    ) -> String {
        let expandedPath = NSString(string: path).expandingTildeInPath
        guard !expandedPath.hasPrefix("/"),
              let workingDirectory else {
            return URL(fileURLWithPath: expandedPath).standardizedFileURL.path
        }
        return workingDirectory
            .appendingPathComponent(expandedPath)
            .standardizedFileURL
            .path
    }

    private static func locationsWithoutAncestorDuplicates(
        _ locations: [[String: Any]]
    ) -> [[String: Any]] {
        locations.filter { location in
            guard let path = location["path"] as? String else {
                return true
            }
            return !locations.contains { candidate in
                guard let candidatePath = candidate["path"] as? String else {
                    return false
                }
                return isAncestorLocation(path, of: candidatePath)
            }
        }
    }

    private static func isAncestorLocation(
        _ ancestorPath: String,
        of descendantPath: String
    ) -> Bool {
        let ancestor = URL(fileURLWithPath: ancestorPath)
            .standardizedFileURL
            .path
        let descendant = URL(fileURLWithPath: descendantPath)
            .standardizedFileURL
            .path
        guard ancestor != descendant else {
            return false
        }
        guard ancestor != "/" else {
            return descendant.hasPrefix("/")
        }
        return descendant.hasPrefix("\(ancestor)/")
    }

    public static func displayToolTarget(for toolCall: DirectAgentToolCall) -> String? {
        guard toolCall.presentation != nil else {
            return nil
        }
        return compactDisplayTarget(
            for: toolCall,
            presentation: resolved(for: toolCall, mode: .compact)
        )
    }

    /// The individual targets of a call whose presentation declares a list of
    /// them (`local.multiRead`), in argument order and deduplicated. A consumer
    /// that lays each target out on its own row uses this instead of splitting
    /// the joined ``displayToolTarget(for:)`` string, which cannot tell a
    /// separator inside a path from the one between two paths.
    public static func displayToolTargets(for toolCall: DirectAgentToolCall) -> [String] {
        guard toolCall.presentation != nil,
              toolCall.name == "local.multiRead" else {
            return []
        }
        let primaryPaths = pathArrayArguments(from: toolCall.argumentsObject, keys: ["paths"])
        let paths = primaryPaths.isEmpty
            ? pathArrayArguments(from: toolCall.argumentsObject, keys: ["file_paths"])
            : primaryPaths
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    /// Keeps a compact tool call from degrading to a context-free verb such as
    /// `List`, `Inspect`, or `Write`. The tool-owned target remains authoritative;
    /// a safe scalar argument is used only when that target is absent, followed
    /// by the tool-owned semantic title for genuinely argument-less operations.
    private static func compactDisplayTarget(
        for toolCall: DirectAgentToolCall,
        presentation: ResolvedToolPresentation
    ) -> String? {
        if let target = presentation.target?.nilIfBlank {
            return target
        }
        if let argument = fallbackArgumentTarget(for: toolCall) {
            return argument
        }
        guard let action = presentation.action?.nilIfBlank,
              let title = presentation.title.nilIfBlank,
              title.caseInsensitiveCompare(action) != .orderedSame else {
            return nil
        }
        return title
    }

    private static func fallbackArgumentTarget(
        for toolCall: DirectAgentToolCall
    ) -> String? {
        stringArgument(
            toolCall.argumentsObject,
            keys: compactFallbackStringArgumentKeys
        )
    }

    private static func stringArguments(
        from arguments: [String: Any],
        keys: [String]
    ) -> [String] {
        keys.compactMap { key in
            (arguments[key] as? String)?.nilIfBlank
        }
    }

    private static func pathArrayArguments(
        from arguments: [String: Any],
        keys: [String]
    ) -> [String] {
        keys.flatMap { key in
            var paths: [String] = []
            if let rawPaths = arguments[key] as? [String] {
                paths.append(contentsOf: rawPaths.compactMap { $0.nilIfBlank })
            }
            if let rawValues = arguments[key] as? [Any] {
                paths.append(contentsOf: rawValues.compactMap { ($0 as? String)?.nilIfBlank })
            }
            return paths
        }
    }

    public static func patchDisplayTarget(from arguments: [String: Any]) -> String? {
        let targets = patchPathTargets(from: arguments)
        guard let first = targets.first else {
            return nil
        }
        guard targets.count > 1 else {
            return first
        }
        return "\(first) (+\(targets.count - 1) more)"
    }

    private static func patchPathTargets(from arguments: [String: Any]) -> [String] {
        guard let rawPatch = stringArgument(arguments, keys: ["patch", "diff"]) else {
            return []
        }
        return patchPathCandidates(from: rawPatch)
    }

    private static func patchPathCandidates(from rawPatch: String) -> [String] {
        var seen = Set<String>()
        return PatchFileHeaders.rawPathValues(in: rawPatch).compactMap { value in
            guard let normalized = TextUtilities.normalizedPatchPath(value),
                  seen.insert(normalized).inserted else {
                return nil
            }
            return normalized
        }
    }


    private static func stringArgument(
        _ arguments: [String: Any],
        keys: [String]
    ) -> String? {
        for key in keys {
            if let value = arguments[key] as? String,
               let normalizedValue = value.nilIfBlank {
                return normalizedValue
            }
            if let value = arguments[key] as? JSONValue,
               let normalizedValue = value.stringValue?.nilIfBlank {
                return normalizedValue
            }
        }
        return nil
    }


}
