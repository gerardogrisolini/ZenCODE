//
//  MemoryCitedPaths.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Detects repository paths cited by a memory entry that are gone from the
//  current checkout, so the model knows what to verify before trusting it.
//

import Foundation

/// Pure staleness check for the paths a memory entry cites.
///
/// The check is deliberately conservative: a missing note that should have
/// been there costs the model one verification it would have done anyway,
/// while a false note teaches it to distrust correct memory. A token is
/// therefore looked up only when it unmistakably reads as a path of this
/// repository, and everything ambiguous is ignored:
///
/// - the text is split on whitespace and backticks, and each token loses its
///   surrounding punctuation, a `#fragment` (`#L12`, `#L12-L20`, a Markdown
///   anchor), a `:N`, `:N-M` or `:N:M` line suffix, and a leading `./`;
/// - a token without `/`, a URL, a glob, a truncated path (`…`, `...`), a
///   parent-directory reference (`..`), a home-relative or option-like token
///   (`~`, `-` first), and any token with a character outside letters, digits
///   and `_ - . / +` are ignored. `@` is not allowed: `Docs/builder.md@v6.1.1`
///   names a tag of a file, not a file of the checkout;
/// - an absolute token counts only inside the workspace root;
/// - a relative token counts only when its first component is the exact name,
///   capitals included, of an entry of the workspace root (`Sources`, `Docs`,
///   …), and, when the token has more than one component, that entry is a
///   directory. The anchor keeps `feat/x`, `IT/EN` or `lessicale/semantica`
///   from being reported; the exact-name rule keeps `tests/29` (from "186
///   tests/29 suites") from anchoring to `Tests` on a case-insensitive file
///   system; the directory rule keeps `Package.swift/Package.resolved` or
///   `agents.md/architecture.md` (a slash meaning "and/or") from being
///   reported;
/// - a missing path whose last component has no extension is ignored when its
///   parent directory (if it exists) or the workspace root holds an entry with
///   that name before its extension: `Docs/architecture` in "Docs/architecture
///   aggiornati" is prose about `Docs/architecture.md`, and `Docs/CHANGELOG`
///   about the `CHANGELOG.md` of the root.
///
/// The functions only ask the file manager about paths under the workspace
/// root; nothing is cached across calls, because a turn checks a few dozen at
/// most. The names of the root are listed once per call of `missing` or
/// `existing`.
enum MemoryCitedPaths {
    /// Cited paths that do not exist under `workspaceRoot`, deduplicated and in
    /// order of first appearance, in their normalized textual form (without
    /// punctuation, line suffix, fragment, leading `./` or trailing `/`).
    static func missing(
        in text: String,
        workspaceRoot: URL,
        fileManager: FileManager = .default
    ) -> [String] {
        guard let lookup = lookup(for: text, workspaceRoot: workspaceRoot, fileManager: fileManager) else {
            return []
        }
        return candidates(in: text, lookup: lookup)
            .filter {
                !fileManager.fileExists(atPath: $0.path)
                    && !isNamedLikeExistingEntry($0.path, lookup: lookup)
            }
            .map(\.display)
    }

    /// Cited paths that exist under `workspaceRoot`, read with the same rules as
    /// ``missing(in:workspaceRoot:fileManager:)``, as paths relative to the root
    /// (no leading `./` or `/`, no trailing `/`), deduplicated and in order of
    /// first appearance. An absolute token and a relative one naming the same
    /// file count once; the root itself is not a path of the entry and is left
    /// out.
    static func existing(
        in text: String,
        workspaceRoot: URL,
        fileManager: FileManager = .default
    ) -> [String] {
        guard let lookup = lookup(for: text, workspaceRoot: workspaceRoot, fileManager: fileManager) else {
            return []
        }
        var seen = Set<String>()
        var existing: [String] = []
        for candidate in candidates(in: text, lookup: lookup)
        where fileManager.fileExists(atPath: candidate.path) {
            guard candidate.path.hasPrefix(lookup.rootPrefix) else {
                continue
            }
            let relative = String(candidate.path.dropFirst(lookup.rootPrefix.count))
            if !relative.isEmpty, seen.insert(relative).inserted {
                existing.append(relative)
            }
        }
        return existing
    }

    /// The workspace root read once, for a caller that reads many entries
    /// (`/memory verify`). Its entries are asked what they are with
    /// `attributesOfItem`, which does not follow a link, and a token with more
    /// than one component is anchored on a directory or a symbolic link, never
    /// through `fileExists` (which follows it): the caller can then refuse the
    /// link instead of looking through it.
    struct Root {
        fileprivate let lookup: Lookup

        init(_ workspaceRoot: URL, fileManager: FileManager = .default) {
            let rootPath = workspaceRoot.standardizedFileURL.path
            let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            let names = (try? fileManager.contentsOfDirectory(atPath: rootPath)) ?? []
            let anchors = names.filter { name in
                let type = (try? fileManager.attributesOfItem(atPath: rootPrefix + name))?[.type] as? FileAttributeType
                return type == .typeDirectory || type == .typeSymbolicLink
            }
            lookup = Lookup(
                rootPath: rootPath,
                rootPrefix: rootPrefix,
                rootEntries: Set(names),
                fileManager: fileManager,
                anchorDirectories: Set(anchors)
            )
        }

        /// The standardized path of the root.
        var path: String { lookup.rootPath }
        /// Exact names of the entries directly under the root.
        var entries: Set<String> { lookup.rootEntries }
    }

    /// Every path `text` cites under `root`, existing or not, read with the
    /// rules of ``missing(in:workspaceRoot:fileManager:)``, relative to the
    /// root, deduplicated and in order of first appearance. Nothing is looked
    /// up: the caller decides how.
    static func cited(in text: String, root: Root) -> [String] {
        guard text.contains("/") else {
            return []
        }
        let prefix = root.lookup.rootPrefix
        var seen = Set<String>()
        return candidates(in: text, lookup: root.lookup).compactMap { candidate in
            guard candidate.path.hasPrefix(prefix) else { return nil }
            let relative = String(candidate.path.dropFirst(prefix.count))
            return !relative.isEmpty && seen.insert(relative).inserted ? relative : nil
        }
    }

    /// Whether `name`, the last component of a missing path, has no extension
    /// while one of `names` is named like it before its extension: the rule
    /// that keeps prose about `Docs/architecture.md` from being reported.
    static func isNamedLike(_ name: String, oneOf names: some Sequence<String>) -> Bool {
        !name.isEmpty && !name.contains(".") && names.contains { nameWithoutExtension($0) == name }
    }

    /// The one-line note for `paths`, or `nil` when none is missing. At most
    /// `limit` paths are named; the remainder is only counted.
    static func note(forMissing paths: [String], limit: Int = 5) -> String? {
        guard !paths.isEmpty else {
            return nil
        }
        let shown = paths.prefix(max(limit, 1))
        var note = "Not found in the current checkout (verify before relying on this entry): "
        note += shown.map { "`\($0)`" }.joined(separator: ", ")
        if paths.count > shown.count {
            note += " (+\(paths.count - shown.count) more)"
        }
        return note + "."
    }

    /// The root as the heuristic sees it, or `nil` when `text` cannot cite a
    /// path (it has no `/`) and the root need not be listed.
    private static func lookup(
        for text: String,
        workspaceRoot: URL,
        fileManager: FileManager
    ) -> Lookup? {
        guard text.contains("/") else {
            return nil
        }
        let rootPath = workspaceRoot.standardizedFileURL.path
        return Lookup(
            rootPath: rootPath,
            rootPrefix: rootPath.hasSuffix("/") ? rootPath : rootPath + "/",
            rootEntries: Set((try? fileManager.contentsOfDirectory(atPath: rootPath)) ?? []),
            fileManager: fileManager
        )
    }

    /// Every token of `text` accepted as a path of this workspace, existing or
    /// not, deduplicated by its normalized form and in order of first
    /// appearance.
    private static func candidates(in text: String, lookup: Lookup) -> [Candidate] {
        var seen = Set<String>()
        var candidates: [Candidate] = []
        for token in text.split(whereSeparator: { $0.isWhitespace || $0 == "`" }) {
            guard let candidate = candidate(from: String(token), lookup: lookup),
                  seen.insert(candidate.display).inserted else {
                continue
            }
            candidates.append(candidate)
        }
        return candidates
    }

    // MARK: - Token interpretation

    /// The workspace root as the heuristic sees it.
    fileprivate struct Lookup {
        let rootPath: String
        /// `rootPath` with a trailing `/`, to build paths and test containment.
        let rootPrefix: String
        /// Exact names of the entries directly under the root.
        let rootEntries: Set<String>
        let fileManager: FileManager
        /// Entries of the root a multi-component token may start with, read
        /// once without following links (``Root``); `nil`: ask `fileExists`.
        var anchorDirectories: Set<String>? = nil
    }

    /// A token accepted as a path of this workspace.
    private struct Candidate {
        /// Normalized text reported to the model.
        let display: String
        /// Absolute path to look up.
        let path: String
    }

    private static let leadingPunctuation: Set<Character> = ["(", "\"", "'", "[", "<"]
    private static let trailingPunctuation: Set<Character> = [
        ")", "\"", "'", "]", ",", ";", ":", ".", "!", "?", ">"
    ]
    private static let allowedSymbols: Set<Character> = ["_", "-", ".", "/", "+"]
    /// `~` and `@` already fail `isPathCharacter`; `-` is allowed inside a name
    /// but marks an option when it comes first.
    private static let rejectedFirstCharacters: Set<Character> = ["~", "-", "@"]
    /// `:N`, `:N-M` or `:N:M` at the end of a token.
    private static let lineSuffixPattern = #":[0-9]+(-[0-9]+)?(:[0-9]+)?$"#

    private static func candidate(from rawToken: String, lookup: Lookup) -> Candidate? {
        // Checked before the punctuation strip below, which would eat the dots
        // of `...` and leave a truncated path looking whole.
        guard !rawToken.contains("…"), !rawToken.contains("...") else {
            return nil
        }
        var text = Substring(rawToken)
        while let first = text.first, leadingPunctuation.contains(first) {
            text = text.dropFirst()
        }
        while let last = text.last, trailingPunctuation.contains(last) {
            text = text.dropLast()
        }
        var token = String(text)
        if let fragment = token.firstIndex(of: "#") {
            token = String(token[..<fragment])
        }
        if let suffix = token.range(of: lineSuffixPattern, options: .regularExpression) {
            token.removeSubrange(suffix)
        }
        while token.hasPrefix("./") {
            token.removeFirst(2)
        }

        guard token.contains("/"),
              !token.contains("://"),
              let first = token.first,
              !rejectedFirstCharacters.contains(first),
              token.allSatisfy(isPathCharacter) else {
            return nil
        }
        while token.count > 1, token.hasSuffix("/") {
            token.removeLast()
        }

        if token.hasPrefix("/") {
            let standardized = URL(fileURLWithPath: token).standardizedFileURL.path
            guard standardized == lookup.rootPath || standardized.hasPrefix(lookup.rootPrefix) else {
                return nil
            }
            return Candidate(display: token, path: standardized)
        }

        let components = token
            .split(separator: "/", omittingEmptySubsequences: true)
            .filter { $0 != "." }
        guard let anchor = components.first,
              !components.contains(".."),
              // Exact, case-sensitive: a case-insensitive file system would
              // let `tests/29` or `docs/X.md` find `Tests` and `Docs`.
              lookup.rootEntries.contains(String(anchor)) else {
            return nil
        }
        if components.count > 1 {
            // `Package.swift/Package.resolved`: a file cannot hold a path.
            let anchor = String(anchor)
            if let directories = lookup.anchorDirectories {
                guard directories.contains(anchor) else {
                    return nil
                }
            } else {
                var isDirectory: ObjCBool = false
                guard lookup.fileManager.fileExists(
                    atPath: lookup.rootPrefix + anchor,
                    isDirectory: &isDirectory
                ), isDirectory.boolValue else {
                    return nil
                }
            }
        }
        let relative = components.joined(separator: "/")
        return Candidate(display: relative, path: lookup.rootPrefix + relative)
    }

    /// Whether a missing `path` without extension is most likely prose about an
    /// existing file: its parent directory (if present) or the workspace root
    /// holds an entry named like it before the extension.
    private static func isNamedLikeExistingEntry(_ path: String, lookup: Lookup) -> Bool {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        if isNamedLike(name, oneOf: lookup.rootEntries) {
            return true
        }
        let parent = url.deletingLastPathComponent().path
        guard parent != lookup.rootPath,
              let siblings = try? lookup.fileManager.contentsOfDirectory(atPath: parent) else {
            return false
        }
        return isNamedLike(name, oneOf: siblings)
    }

    /// `architecture.md` → `architecture`; a leading dot (`.github`) is part of
    /// the name, not an extension.
    private static func nameWithoutExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else {
            return name
        }
        return String(name[..<dot])
    }

    /// Letters, digits and `_ - . / +`. This also excludes every character the
    /// heuristic names explicitly (`* ? { } [ ] < > $ | \`), `@`, and the
    /// `:`/`,`/`=`/quote residue of prose that merely sits next to a path.
    private static func isPathCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || allowedSymbols.contains(character)
    }
}
