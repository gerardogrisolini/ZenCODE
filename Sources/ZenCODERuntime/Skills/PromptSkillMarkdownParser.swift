//
//  PromptSkillMarkdownParser.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

public enum PromptSkillMarkdownParser {
    /// Keep remote/local skill parsing bounded before `Data(contentsOf:)`; a
    /// repository-controlled SKILL.md must not turn installation into an
    /// unbounded read from a device or a huge regular file.
    public static let maximumSkillMarkdownBytes = 1_000_000

    public static func parse(url: URL) throws -> PromptSkillPayload {
        #if os(macOS)
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        #endif

        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [
                .isSymbolicLinkKey,
                .isRegularFileKey,
                .fileSizeKey
            ])
        } catch {
            throw PromptSkillError.unreadableFile(url)
        }
        guard values.isSymbolicLink != true, values.isRegularFile == true else {
            throw PromptSkillError.unsafeFile(url)
        }
        guard let fileSize = values.fileSize,
              fileSize <= maximumSkillMarkdownBytes else {
            throw PromptSkillError.fileTooLarge(
                url,
                maximumBytes: maximumSkillMarkdownBytes
            )
        }

        guard let markdownData = try? Data(contentsOf: url),
              let markdown = String(data: markdownData, encoding: .utf8) else {
            throw PromptSkillError.unreadableFile(url)
        }

        return try parse(
            markdown: markdown,
            sourceFilename: url.lastPathComponent,
            sourceDirectoryPath: url.deletingLastPathComponent().path
        )
    }

    public static func parse(
        markdown: String,
        sourceFilename: String,
        sourceDirectoryPath: String? = nil
    ) throws -> PromptSkillPayload {
        let normalizedMarkdown = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let split = try splitFrontMatter(from: normalizedMarkdown, sourceFilename: sourceFilename)
        let metadata = parseFrontMatter(split.frontMatter)
        let promptBody = split.body.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !promptBody.isEmpty else {
            throw PromptSkillError.emptySkillBody(sourceFilename)
        }

        let explicitTitle =
            metadata["title"]
            ?? metadata["display_title"]
            ?? metadata["displayTitle"]
            ?? metadata["label"]
        let metadataName = metadata["name"]
        let preferredHeading = firstPreferredHeading(in: promptBody)
        let fallbackTitleSource = explicitTitle
            ?? metadataName.flatMap(displayTitle(fromMetadataName:))
            ?? preferredHeading
            ?? sourceFilename.replacingOccurrences(of: ".md", with: "")
        let canonicalName = normalizedCanonicalName(
            metadataName
                ?? explicitTitle
                ?? preferredHeading
                ?? sourceFilename.replacingOccurrences(of: ".md", with: "")
        )
        let title = normalizedTitle(
            fallbackTitleSource.isEmpty
                ? prettyTitle(from: canonicalName)
                : fallbackTitleSource
        )
        let summary = normalizedSummary(
            metadata["description"]
                ?? firstParagraph(in: promptBody)
                ?? "Imported skill from \(sourceFilename)."
        )
        let symbolName = metadata["symbol"] ?? metadata["symbolName"] ?? metadata["sf_symbol"]

        return PromptSkillPayload(
            canonicalName: canonicalName,
            title: title,
            summary: summary,
            symbolName: normalizedOptional(symbolName),
            rawMarkdown: normalizedMarkdown,
            promptBody: promptBody,
            sourceFilename: sourceFilename,
            sourceDirectoryPath: normalizedOptional(sourceDirectoryPath),
            sourceHash: hash(normalizedMarkdown)
        )
    }

    private static func splitFrontMatter(
        from markdown: String,
        sourceFilename: String
    ) throws -> (frontMatter: String, body: String) {
        let lines = markdown.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == "---" else {
            return ("", markdown)
        }

        guard let closingIndex = lines.dropFirst().firstIndex(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == "---"
        }) else {
            throw PromptSkillError.invalidFrontMatter(sourceFilename)
        }

        let frontMatterLines = Array(lines[1..<closingIndex])
        let bodyStartIndex = lines.index(after: closingIndex)
        let bodyLines = bodyStartIndex < lines.endIndex ? Array(lines[bodyStartIndex...]) : []

        return (
            frontMatterLines.joined(separator: "\n"),
            bodyLines.joined(separator: "\n")
        )
    }

    /// Reads the top-level scalar values of a front matter.
    ///
    /// This is the small subset of YAML that skill metadata needs, not a YAML
    /// parser, and it never fails:
    /// - keys are read only at the smallest indentation of the content, so a
    ///   key nested under another one, such as `metadata`, is ignored;
    /// - `|` and `>` block scalars, where `-` drops the trailing line breaks;
    /// - single- and double-quoted scalars, on one or more lines, with their
    ///   escapes; without a closing quote, or with text other than a comment
    ///   after it, the value is read as a plain scalar, quotes included;
    /// - plain scalars, folded with their indented continuation lines, where a
    ///   line that opens with `#` is a comment;
    /// - a value may start on the line after its key; nested mappings and lists
    ///   have none.
    ///
    /// Unlike YAML, ` #` opens a comment inside a plain scalar only for the
    /// identifier keys (`name`, `symbol`, `symbolName`, `sf_symbol`). For every
    /// other key `#` is text, also right after the colon.
    ///
    /// The last occurrence of a key wins and empty values are not recorded.
    private static func parseFrontMatter(_ rawFrontMatter: String) -> [String: String] {
        let lines = rawFrontMatter.components(separatedBy: "\n")
        let baseIndent = lines
            .filter { !isBlankOrComment($0) }
            .map(indentation(of:))
            .min() ?? 0

        var metadata: [String: String] = [:]
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            guard !isBlankOrComment(line),
                  indentation(of: line) == baseIndent,
                  let separatorIndex = line.firstIndex(of: ":") else {
                continue
            }

            let key = line[..<separatorIndex]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else {
                continue
            }

            // Trailing whitespace stays: a quoted scalar may escape it.
            let rest = String(line[line.index(after: separatorIndex)...].drop(while: \.isWhitespace))
            let block = entryBlock(in: lines, from: index, baseIndent: baseIndent)
            index += block.count

            // Names and symbols are identifiers, which never contain " #", so
            // there it can only open a comment. In free text such as a
            // description, `#` is text (issue #12, #hashtag).
            let stripsComments = ["name", "symbol", "symbolName", "sf_symbol"].contains(key)
            let value = scalarValue(rest: rest, block: block, stripsComments: stripsComments)
            if let value, !value.isEmpty {
                metadata[key] = value
            }
        }

        return metadata
    }

    /// The lines that follow a key and belong to it: the blank and nested ones,
    /// without the trailing blank ones.
    private static func entryBlock(
        in lines: [String],
        from start: Int,
        baseIndent: Int
    ) -> [String] {
        let block = lines[start...].prefix {
            isBlank($0) || indentation(of: $0) > baseIndent
        }
        let trailingBlankCount = block.reversed().prefix(while: isBlank).count
        return Array(block.dropLast(trailingBlankCount))
    }

    /// The value of an entry, chosen by how the text after its colon starts.
    private static func scalarValue(
        rest: String,
        block: [String],
        stripsComments: Bool
    ) -> String? {
        switch rest.first {
        case "|", ">":
            return blockScalar(header: rest, lines: block)
        case "\"", "'":
            return unquote([rest] + block)
                ?? plainScalar(rest, continuation: block, stripsComments: stripsComments)
        case nil,
             "#" where stripsComments:
            return valueOnFollowingLines(block, stripsComments: stripsComments)
        default:
            return plainScalar(rest, continuation: block, stripsComments: stripsComments)
        }
    }

    /// The value of a key with nothing, or only a comment, after its colon, or
    /// `nil` when a nested list or mapping follows it.
    private static func valueOnFollowingLines(
        _ block: [String],
        stripsComments: Bool
    ) -> String? {
        let content = Array(block.drop(while: isBlankOrComment))
        guard let firstLine = content.first else {
            return nil
        }

        let lines = content.filter { !isComment($0) }
        switch firstLine.drop(while: \.isWhitespace).first {
        case "\"", "'":
            return unquote(content) ?? foldedLines(lines, stripsComments: stripsComments)
        default:
            return isListItem(firstLine) || isMappingLike(firstLine)
                ? nil
                : foldedLines(lines, stripsComments: stripsComments)
        }
    }

    /// A plain scalar that starts after the colon. Its continuation ends at the
    /// first line that looks like a nested list or mapping.
    private static func plainScalar(
        _ firstLine: String,
        continuation: [String],
        stripsComments: Bool
    ) -> String {
        let lines = continuation
            .prefix { !isListItem($0) && !isMappingLike($0) }
            .filter { !isComment($0) }
        return foldedLines([firstLine] + lines, stripsComments: stripsComments)
    }

    /// Folds the lines of a plain scalar: consecutive lines are joined by a
    /// space, lines separated by blank ones by a single line break. The caller
    /// has already left out the comment lines.
    private static func foldedLines(_ lines: [String], stripsComments: Bool) -> String {
        var value = ""
        var followsBlankLine = false
        for line in lines {
            if isBlank(line) {
                followsBlankLine = true
                continue
            }

            let text = stripsComments
                ? uncommented(line)
                : line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                continue
            }
            if !value.isEmpty {
                value += followsBlankLine ? "\n" : " "
            }
            value += text
            followsBlankLine = false
        }
        return value
    }

    /// A block scalar: `|` keeps the line breaks and `>` folds them.
    private static func blockScalar(header: String, lines: [String]) -> String {
        let texts = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let value: String
        if header.first == "|" {
            value = texts.joined(separator: "\n")
        } else {
            value = texts.reduce(into: "") { result, next in
                if next.isEmpty {
                    result += "\n"
                } else if result.isEmpty || result.hasSuffix("\n") {
                    result += next
                } else {
                    result += " " + next
                }
            }
        }
        return header.dropFirst().first == "-"
            ? value.trimmingCharacters(in: .newlines)
            : value
    }

    /// Decodes the quoted scalar that opens `lines`. Returns `nil` when they do
    /// not hold one: the closing quote is missing, or text other than a comment
    /// follows it.
    private static func unquote(_ lines: [String]) -> String? {
        guard let quote = lines.first?.drop(while: \.isWhitespace).first else {
            return nil
        }

        var value = ""
        var followsBlankLine = false
        var joinsNextLine = false
        for (lineIndex, line) in lines.enumerated() {
            var text = line.drop(while: isIndentation)
            if lineIndex == 0 {
                text = text.dropFirst()
            } else if isBlank(line) {
                followsBlankLine = true
                continue
            } else {
                if followsBlankLine {
                    value += "\n"
                } else if !joinsNextLine {
                    value += " "
                }
                followsBlankLine = false
                joinsNextLine = false
            }

            // Kept only when something else follows on the same line.
            var whitespace = ""
            while let character = text.popFirst() {
                if isIndentation(character) {
                    whitespace.append(character)
                    continue
                }
                value += whitespace
                whitespace = ""

                if character == quote {
                    guard quote == "'", text.first == "'" else {
                        return isEndOfLine(text) ? value : nil
                    }
                    value.append(text.removeFirst())
                } else if character == "\\", quote == "\"" {
                    if text.isEmpty {
                        joinsNextLine = true
                    } else {
                        value.append(decodedEscape(&text))
                    }
                } else {
                    value.append(character)
                }
            }
        }

        return nil
    }

    /// Consumes the escape that follows a backslash in a double-quoted scalar.
    /// An unknown one stands for its own character.
    private static func decodedEscape(_ text: inout Substring) -> Character {
        let code = text.removeFirst()
        switch code {
        case "n": return "\n"
        case "t": return "\t"
        case "r": return "\r"
        case "0": return "\0"
        case "x": return hexEscape(&text, length: 2) ?? code
        case "u": return hexEscape(&text, length: 4) ?? code
        case "U": return hexEscape(&text, length: 8) ?? code
        default: return code
        }
    }

    private static func hexEscape(_ text: inout Substring, length: Int) -> Character? {
        let digits = text.prefix(length)
        guard digits.count == length,
              digits.allSatisfy(\.isHexDigit),
              let codePoint = UInt32(digits, radix: 16),
              let scalar = Unicode.Scalar(codePoint) else {
            return nil
        }
        text.removeFirst(length)
        return Character(scalar)
    }

    /// Whether only a comment, if anything, follows a closing quote.
    private static func isEndOfLine(_ tail: Substring) -> Bool {
        let text = tail.drop(while: \.isWhitespace)
        return text.isEmpty || text.hasPrefix("#") && tail.first?.isWhitespace == true
    }

    /// A line without its comment and surrounding whitespace. A `#` opens a
    /// comment at the start of the line or after whitespace, so `C#` stays.
    private static func uncommented(_ line: String) -> String {
        var text = ""
        var followsWhitespace = true
        for character in line {
            if character == "#", followsWhitespace {
                break
            }
            followsWhitespace = character.isWhitespace
            text.append(character)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isListItem(_ line: String) -> Bool {
        let text = uncommented(line)
        return text == "-" || text.hasPrefix("- ")
    }

    private static func isMappingLike(_ line: String) -> Bool {
        let text = uncommented(line)
        guard !text.hasPrefix("\""), !text.hasPrefix("'") else {
            return false
        }
        return text.contains(": ") || text.hasSuffix(":")
    }

    private static func isBlank(_ line: String) -> Bool {
        line.allSatisfy(\.isWhitespace)
    }

    private static func isComment(_ line: String) -> Bool {
        line.drop(while: \.isWhitespace).hasPrefix("#")
    }

    private static func isBlankOrComment(_ line: String) -> Bool {
        isBlank(line) || isComment(line)
    }

    private static func isIndentation(_ character: Character) -> Bool {
        character == " " || character == "\t"
    }

    private static func indentation(of line: String) -> Int {
        line.prefix(while: isIndentation).count
    }

    private static func firstPreferredHeading(in body: String) -> String? {
        let headings = headings(in: body)
        if let preferredHeading = headings.first(where: {
            !genericSkillHeadingTitles.contains(
                $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            )
        }) {
            return preferredHeading
        }

        return headings.first
    }

    private static func headings(in body: String) -> [String] {
        let lines = body.components(separatedBy: "\n")
        var headings: [String] = []
        var index = 0

        while index < lines.count {
            let trimmedLine = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedLine.hasPrefix("#") {
                let heading = trimmedLine.drop { $0 == "#" || $0 == " " }
                let normalizedHeading = String(heading).trimmingCharacters(in: .whitespacesAndNewlines)
                if !normalizedHeading.isEmpty {
                    headings.append(normalizedHeading)
                }
                index += 1
                continue
            }

            if !trimmedLine.isEmpty,
               index + 1 < lines.count,
               isSetextHeadingUnderline(lines[index + 1]) {
                headings.append(trimmedLine)
                index += 2
                continue
            }

            index += 1
        }

        return headings
    }

    private static func firstParagraph(in body: String) -> String? {
        let lines = body.components(separatedBy: "\n")
        var paragraphLines: [String] = []

        for line in lines {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedLine.isEmpty {
                if !paragraphLines.isEmpty {
                    break
                }
                continue
            }

            guard !trimmedLine.hasPrefix("#"), !trimmedLine.hasPrefix("```") else {
                continue
            }

            paragraphLines.append(trimmedLine)
        }

        let paragraph = paragraphLines.joined(separator: " ")
        return paragraph.isEmpty ? nil : paragraph
    }

    private static func normalizedCanonicalName(_ value: String) -> String {
        let loweredValue = value.lowercased()
        let scalars = loweredValue.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(String(scalar)) : "-"
        }

        let candidate = String(scalars)
            .replacingOccurrences(of: "--", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))

        return candidate.isEmpty ? UUID().uuidString.lowercased() : candidate
    }

    private static func normalizedTitle(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedSummary(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedOptional(_ value: String?) -> String? {
        guard let value else {
            return nil
        }

        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedValue.isEmpty ? nil : trimmedValue
    }

    private static func displayTitle(fromMetadataName rawValue: String) -> String? {
        let normalizedValue = normalizedOptional(rawValue)
        guard let normalizedValue else {
            return nil
        }

        let looksLikeIdentifier =
            normalizedValue.contains("-")
            || normalizedValue.contains("_")
            || !normalizedValue.contains(" ")
                && normalizedValue == normalizedValue.lowercased()

        if looksLikeIdentifier {
            return prettyTitle(from: normalizedCanonicalName(normalizedValue))
        }

        return normalizedValue
    }

    private static func prettyTitle(from canonicalName: String) -> String {
        canonicalName
            .split(separator: "-")
            .map { component in
                let normalizedComponent = component.lowercased()
                if let preferredComponent = preferredTitleComponents[normalizedComponent] {
                    return preferredComponent
                }
                return component.prefix(1).uppercased() + String(component.dropFirst())
            }
            .joined(separator: " ")
    }

    private static func hash(_ value: String) -> String {
        Data(value.utf8).sha256Hex()
    }

    private static func isSetextHeadingUnderline(_ rawLine: String) -> Bool {
        let trimmedLine = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLine.isEmpty else {
            return false
        }

        return trimmedLine.allSatisfy { $0 == "=" } || trimmedLine.allSatisfy { $0 == "-" }
    }
}
