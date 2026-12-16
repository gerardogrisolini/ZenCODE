//
//  CodeLanguage.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  The names of the languages a fenced code block can carry: the canonical
//  name of a fence alias, the diff fences, the header title and the language
//  of a file. Shared by the terminal renderer and the macOS app so a fence
//  reads the same in both.
//

import Foundation

/// The canonical names of the code languages and the rules that read them off
/// a Markdown fence.
public enum CodeLanguage {
    /// The canonical name of a fence language: trimmed, lowercased, and mapped
    /// from its aliases (`sh` and `bash` are `shell`, `py` is `python`, `h` is
    /// `c`, `svg` is `xml`, `txt` is `text`, …). A name that is not an alias is
    /// returned as written. `nil` for a missing or blank language.
    public static func canonicalName(_ language: String?) -> String? {
        guard let raw = language?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty else {
            return nil
        }
        switch raw {
        case "bash", "sh", "shell", "zsh", "fish", "console", "shellsession":
            return "shell"
        case "c++", "cc", "cpp", "cxx", "hpp", "h++":
            return "cpp"
        case "h":
            return "c"
        case "c#", "cs", "csharp":
            return "csharp"
        case "dockerfile":
            return "docker"
        case "htm", "xhtml":
            return "html"
        case "plist", "svg", "xsd", "xslt":
            return "xml"
        case "javascript", "js", "jsx", "mjs", "cjs":
            return "javascript"
        case "kt", "kts":
            return "kotlin"
        case "md", "markdown":
            return "markdown"
        case "objective-c", "objc", "objective-c++", "objcpp", "m", "mm":
            return "objc"
        case "py", "python3":
            return "python"
        case "rb":
            return "ruby"
        case "rs":
            return "rust"
        case "golang":
            return "go"
        case "swift", "swiftui":
            return "swift"
        case "ts", "tsx":
            return "typescript"
        case "yml":
            return "yaml"
        case "json5":
            return "jsonc"
        case "txt", "plaintext", "plain", "output", "log":
            return "text"
        default:
            return raw
        }
    }

    /// Whether a fence marks a diff: `diff`, `patch`, `diff-<language>`, or an
    /// artifact diff. A single fence token keeps both the diff semantics and
    /// the source language through CommonMark's language-only API.
    public static func isDiff(_ language: String?) -> Bool {
        guard let language = canonicalName(language) else { return false }
        return language == "diff" || language == "patch" || language.hasPrefix("diff-")
            || isArtifactDiff(language)
    }

    /// Whether a fence marks the transient artifact diff, which carries a
    /// line-number gutter: `artifact-diff` or `artifact-diff-<language>`.
    package static func isArtifactDiff(_ language: String?) -> Bool {
        guard let language = canonicalName(language) else { return false }
        return language == "artifact-diff" || language.hasPrefix("artifact-diff-")
    }

    /// The canonical language of the source a diff fence carries
    /// (`diff-py` is `python`, `artifact-diff-ts` is `typescript`); `nil` when
    /// the fence names none.
    package static func diffSourceLanguage(_ language: String?) -> String? {
        guard var language = canonicalName(language) else { return nil }
        if isArtifactDiff(language) { language = String(language.dropFirst(9)) }
        guard language.hasPrefix("diff-") else { return nil }
        let source = canonicalName(String(language.dropFirst(5)))
        guard let source, !isDiff(source) else { return nil }
        return source
    }

    /// The title of a code block header: `Code`, `Code · Swift`, `Code · Diff`,
    /// `Code · Diff · Swift`.
    package static func headerTitle(language: String?) -> String {
        headerTitle(language: language, isDiff: isDiff(language))
    }

    /// The title of a code block header, for a caller that has decided on its
    /// own whether the block is a diff, e.g. from its content. A diff names the
    /// source language only when the fence carries one.
    public static func headerTitle(language: String?, isDiff: Bool) -> String {
        if isDiff {
            return "Code · Diff" + (diffSourceLanguage(language).map { " · \(capitalized($0))" } ?? "")
        }
        guard let name = canonicalName(language) else { return "Code" }
        return "Code · \(capitalized(name))"
    }

    /// The canonical language of a file, chosen strictly from its extension
    /// (`swift`, `python`, `typescript`, …). Text, documentation,
    /// configuration, and unknown extensions return `nil` and stay neutral.
    package static func canonicalName(forPath path: String) -> String? {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "swift": return "swift"
        case "c", "h": return "c"
        case "cc", "cpp", "cxx", "hh", "hpp", "hxx": return "cpp"
        case "m": return "objc"
        case "js", "jsx", "mjs", "cjs": return "javascript"
        case "ts", "tsx": return "typescript"
        case "py": return "python"
        case "sh", "bash", "zsh": return "shell"
        case "rs": return "rust"
        case "go": return "go"
        case "java": return "java"
        case "kt", "kts": return "kotlin"
        case "cs": return "csharp"
        case "rb": return "ruby"
        case "php": return "php"
        case "json", "jsonl", "jsonc": return "json"
        case "yaml", "yml": return "yaml"
        case "toml": return "toml"
        case "html", "htm": return "html"
        case "xml": return "xml"
        case "css": return "css"
        case "sql": return "sql"
        default: return nil
        }
    }

    private static func capitalized(_ name: String) -> String {
        "\(name.prefix(1).uppercased())\(name.dropFirst())"
    }
}
