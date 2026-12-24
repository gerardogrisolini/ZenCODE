import ToolCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import FeatureKit

enum LocalToolsSupport {
    struct FileOutlineEntry {
        let line: Int
        let kind: String
        let name: String
    }

    static func requiredPath(_ paths: String?..., context: FeatureContext) throws -> URL {
        try requiredPath(paths, for: .contents, context: context)
    }

    static func requiredPath(_ paths: [String?], for access: LocalPathAccess, context: FeatureContext) throws -> URL {
        guard let path = paths.compactMap({ $0?.nilIfBlank }).first else {
            throw LocalToolsFeatureError.missingArgument("path")
        }
        return try resolve(path, for: access, context: context)
    }

    static func requiredRawString(_ values: String?..., name: String) throws -> String {
        guard let value = values.compactMap({ $0 }).first(where: { !$0.isEmpty }) else {
            throw LocalToolsFeatureError.missingArgument(name)
        }
        return value
    }

    static func listDirectory(_ url: URL, includeHidden: Bool) throws -> String {
        let entries = try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: includeHidden ? [] : [.skipsHiddenFiles]
        )
        guard !entries.isEmpty else {
            return "<empty>"
        }
        return try entries.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { entry in
                let isDirectory = try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                return isDirectory ? "\(entry.lastPathComponent)/" : entry.lastPathComponent
            }
            .joined(separator: "\n")
    }

    static func readFile(_ url: URL, offset: Int?, limit: Int?) throws -> String {
        renderFileText(try String(contentsOf: url, encoding: .utf8), offset: offset, limit: limit)
    }

    static func renderFileText(_ text: String, offset: Int?, limit: Int?) -> String {
        let lines = text.components(separatedBy: .newlines)
        let requestedOffset = offset ?? 1
        let startIndex = requestedOffset > 1 ? requestedOffset - 1 : 0
        guard startIndex < lines.count else {
            return "<empty>"
        }
        let requestedLimit = limit ?? min(lines.count, 240)
        let safeLimit = max(requestedLimit, 1)
        let availableLines = lines.count - startIndex
        let endIndex = startIndex + min(safeLimit, availableLines)
        return (startIndex..<endIndex)
            .map { index in "\(index + 1)\t\(lines[index])" }
            .joined(separator: "\n")
    }

    static func inspectFile(_ url: URL, maxSymbols: Int?) throws -> String {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let lines = text.isEmpty ? [] : text.components(separatedBy: .newlines)
        let lineCount = lines.count
        let readLimit = min(max(lineCount, 1), 80)
        var output = [
            "File: \(url.path)",
            "bytes: \(data.count)",
            "lines: \(lineCount)",
            "characters: \(text.count)",
            "suggested_reads:"
        ]

        if lineCount == 0 {
            output.append("- <empty>")
        } else {
            output.append("- local.read path=\"\(url.path)\" offset=1 limit=\(readLimit)")
            if lineCount > readLimit {
                let tailOffset = max(lineCount - readLimit + 1, 1)
                output.append("- local.read path=\"\(url.path)\" offset=\(tailOffset) limit=\(readLimit)")
            }
        }

        let maxEntries = max(maxSymbols ?? 80, 1)
        let outline = outlineEntries(in: lines, maxEntries: maxEntries)
        output.append("outline:")
        if outline.entries.isEmpty {
            output.append("<no symbol-like lines found>")
        } else {
            output.append(contentsOf: outline.entries.map {
                "\($0.line)\t\($0.kind)\t\($0.name)"
            })
            if outline.truncated {
                output.append("... outline truncated to \(maxEntries) entries ...")
            }
        }
        return output.joined(separator: "\n")
    }

    static func outlineEntries(in lines: [String], maxEntries: Int) -> (entries: [FileOutlineEntry], truncated: Bool) {
        var entries: [FileOutlineEntry] = []
        for (index, line) in lines.enumerated() {
            guard let entry = outlineEntry(for: line, lineNumber: index + 1) else {
                continue
            }
            guard entries.count < maxEntries else {
                return (entries, true)
            }
            entries.append(entry)
        }
        return (entries, false)
    }

    static func outlineEntry(for line: String, lineNumber: Int) -> FileOutlineEntry? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return nil
        }

        if trimmed.hasPrefix("// MARK:") {
            let name = trimmed.replacingOccurrences(of: "// MARK:", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : FileOutlineEntry(line: lineNumber, kind: "mark", name: name)
        }

        if trimmed.hasPrefix("#") {
            let title = trimmed.drop { $0 == "#" || $0.isWhitespace }
            return title.isEmpty ? nil : FileOutlineEntry(line: lineNumber, kind: "heading", name: String(title))
        }

        guard !trimmed.hasPrefix("//"),
              !trimmed.hasPrefix("*"),
              !trimmed.hasPrefix("/*") else {
            return nil
        }

        var tokens = trimmed.split { character in
            character.isWhitespace || "({:<=".contains(character)
        }.map(String.init)
        let modifiers: Set<String> = [
            "public", "private", "fileprivate", "internal", "open",
            "static", "final", "override", "mutating",
            "nonmutating", "nonisolated", "async", "throws", "rethrows"
        ]
        while let first = tokens.first,
              first.hasPrefix("@") || modifiers.contains(first) {
            tokens.removeFirst()
        }

        guard let keyword = tokens.first else {
            return nil
        }
        switch keyword {
        case "class" where tokens.count > 2 && tokens[1] == "func":
            return FileOutlineEntry(line: lineNumber, kind: "func", name: tokens[2])
        case "struct", "class", "enum", "protocol", "actor", "extension":
            guard tokens.count > 1 else {
                return nil
            }
            return FileOutlineEntry(line: lineNumber, kind: keyword, name: tokens[1])
        case "func":
            guard tokens.count > 1 else {
                return nil
            }
            return FileOutlineEntry(line: lineNumber, kind: "func", name: tokens[1])
        case "init":
            return FileOutlineEntry(line: lineNumber, kind: "init", name: "init")
        case "def":
            guard tokens.count > 1 else {
                return nil
            }
            return FileOutlineEntry(line: lineNumber, kind: "func", name: tokens[1])
        case "function":
            guard tokens.count > 1 else {
                return nil
            }
            return FileOutlineEntry(line: lineNumber, kind: "func", name: tokens[1])
        default:
            return nil
        }
    }

    static func glob(input: SearchGlobTool.Input, context: FeatureContext) throws -> String {
        var pattern = input.pattern?.nilIfBlank
        let root: URL
        if input.path?.nilIfBlank == nil,
           let rawPattern = pattern,
           let patternPath = existingGlobPatternPath(rawPattern, context: context) {
            root = patternPath
            pattern = nil
        } else {
            root = try resolve(input.path ?? ".", context: context)
        }
        let maxResults = max(1, input.maxResults ?? input.max_results ?? 200)
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: []) else {
            return "<empty>"
        }
        // Like grep, do not descend into VCS and build directories met below the
        // root; the directory entry itself is still listed. A root that is, or
        // lies inside, one of them is searched without pruning, and so is a
        // pattern that names one (`.build/checkouts/**/Package.swift`).
        let prunesExcludedDirectories = !isInsideSearchExcludedDirectory(root)
            && !globPatternNamesSearchExcludedDirectory(pattern)
        let protectedFiles = LocalProtectedFiles.current
        var matches: [String] = []
        var visited = 0
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        for case let url as URL in enumerator {
            visited += 1
            if visited.isMultiple(of: 64) {
                try Task.checkCancellation()
            }
            if prunesExcludedDirectories, searchExcludedDirectories.contains(url.lastPathComponent) {
                // A no-op for a regular file with the same name.
                enumerator.skipDescendants()
            }
            let relative: String
            if url.path.hasPrefix(rootPrefix) {
                relative = String(url.path.dropFirst(rootPrefix.count))
            } else {
                relative = String(url.path.dropFirst(root.path.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
            guard !relative.isEmpty else {
                continue
            }
            let isMatch: Bool
            if let pattern {
                isMatch = fnmatch(pattern, relative, 0) == 0
                    || fnmatch(pattern, url.lastPathComponent, 0) == 0
            } else {
                isMatch = true
            }
            if isMatch, protectedFiles?.covers(url.path) != true {
                matches.append(relative)
                if matches.count >= maxResults {
                    break
                }
            }
        }
        return matches.isEmpty ? "<empty>" : matches.joined(separator: "\n")
    }

    /// Whether `root`, as requested or with symlinks resolved, is or lies inside
    /// a directory listed in `searchExcludedDirectories`.
    static func isInsideSearchExcludedDirectory(_ root: URL) -> Bool {
        [root, root.resolvingSymlinksInPath()].contains { url in
            url.pathComponents.contains { searchExcludedDirectories.contains($0) }
        }
    }

    /// Whether a path component of `pattern` is a directory listed in
    /// `searchExcludedDirectories`, as in `node_modules/react/package.json`.
    static func globPatternNamesSearchExcludedDirectory(_ pattern: String?) -> Bool {
        guard let pattern else {
            return false
        }
        return pattern.split(separator: "/").contains { searchExcludedDirectories.contains(String($0)) }
    }

    static func existingGlobPatternPath(_ pattern: String, context: FeatureContext) -> URL? {
        guard !pattern.contains("*"),
              !pattern.contains("?"),
              !pattern.contains("[") else {
            return nil
        }

        let url = context.resolvePath(pattern)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }
        return url
    }
}
