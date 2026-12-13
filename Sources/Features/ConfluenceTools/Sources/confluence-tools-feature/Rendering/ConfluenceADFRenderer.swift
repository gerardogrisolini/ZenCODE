import Foundation
import ToolCore

/// Converts an Atlassian Document Format (ADF) document into bounded, safe
/// Markdown for an agent.
///
/// The renderer only reads the document: macros and extensions are described,
/// never executed or expanded, no HTML from the document is passed through,
/// and a link is emitted only for `http`, `https`, and `mailto` targets (a
/// site-relative target is resolved against the configured site). Unknown
/// nodes are reported by type and their readable children are kept.
enum ConfluenceADFRenderer {
    struct Limits: Sendable, Equatable {
        /// Nesting levels rendered before deeper content is replaced by a note.
        var maximumDepth = 48
        /// Nodes visited before the rest of the document is dropped with a note.
        var maximumNodes = 20_000

        init(maximumDepth: Int = 48, maximumNodes: Int = 20_000) {
            self.maximumDepth = maximumDepth
            self.maximumNodes = maximumNodes
        }
    }

    struct Output: Sendable, Equatable {
        let markdown: String
        /// Sorted, unique types of the nodes that had no Markdown equivalent.
        let unsupportedTypes: [String]
        let nodeLimitReached: Bool
        let depthLimitReached: Bool
    }

    static let depthNotice = "[Nested content omitted: nesting limit reached]"
    static let nodeNotice = "[Remaining content omitted: document size limit reached]"

    static func render(_ document: JSONValue, siteURL: URL?, limits: Limits = Limits()) -> Output {
        let walker = Walker(siteURL: siteURL, limits: limits)
        let roots: [JSONValue]
        if document["type"]?.stringValue == "doc" {
            roots = document["content"]?.arrayValue ?? []
        } else if let nodes = document.arrayValue {
            roots = nodes
        } else {
            roots = [document]
        }
        var blocks = walker.blocks(roots, depth: 0)
        if walker.nodeLimitReached {
            blocks.append(nodeNotice)
        }
        return Output(
            markdown: blocks.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines),
            unsupportedTypes: walker.unsupportedTypes.sorted(),
            nodeLimitReached: walker.nodeLimitReached,
            depthLimitReached: walker.depthLimitReached
        )
    }

    /// A link target that is safe to emit, or `nil`.
    static func safeLinkTarget(_ rawValue: String?, siteURL: URL?) -> String? {
        guard let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
              trimmed.utf8.count <= 2_048,
              !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            return nil
        }
        var value = trimmed
        if value.hasPrefix("/"), !value.hasPrefix("//") {
            guard let siteURL, let origin = ConfluenceLinks(siteURL: siteURL).origin else { return nil }
            value = origin + value
        }
        guard let scheme = URLComponents(string: value.replacingOccurrences(of: " ", with: "%20"))?.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else {
            return nil
        }
        for (character, replacement) in [(" ", "%20"), ("(", "%28"), (")", "%29"), ("<", "%3C"), (">", "%3E")] {
            value = value.replacingOccurrences(of: character, with: replacement)
        }
        return value
    }

    private static let inlineTypes: Set<String> = [
        "text", "hardBreak", "mention", "emoji", "date", "status", "inlineCard", "mediaInline", "placeholder",
        "inlineExtension"
    ]
    private static let listTypes: Set<String> = ["bulletList", "orderedList", "taskList", "decisionList"]

    private final class Walker {
        let siteURL: URL?
        let limits: Limits
        var visited = 0
        var unsupportedTypes = Set<String>()
        var nodeLimitReached = false
        var depthLimitReached = false

        init(siteURL: URL?, limits: Limits) {
            self.siteURL = siteURL
            self.limits = limits
        }

        // MARK: Traversal

        private func enter() -> Bool {
            guard visited < limits.maximumNodes else {
                nodeLimitReached = true
                return false
            }
            visited += 1
            return true
        }

        private func type(of node: JSONValue) -> String {
            node["type"]?.stringValue ?? ""
        }

        private func children(of node: JSONValue) -> [JSONValue] {
            node["content"]?.arrayValue ?? []
        }

        private func label(_ value: String?, limit: Int = 80) -> String? {
            guard let value else { return nil }
            return ConfluenceDiagnostics.singleLine(value, limit: limit).nilIfBlank
        }

        func blocks(_ nodes: [JSONValue], depth: Int) -> [String] {
            guard depth <= limits.maximumDepth else {
                depthLimitReached = true
                return nodes.isEmpty ? [] : [depthNotice]
            }
            var result: [String] = []
            var inlineRun: [JSONValue] = []
            func flushInlineRun() {
                guard !inlineRun.isEmpty else { return }
                let text = inline(inlineRun, depth: depth).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    result.append(text)
                }
                inlineRun = []
            }
            for node in nodes {
                if nodeLimitReached { break }
                if inlineTypes.contains(type(of: node)) {
                    inlineRun.append(node)
                    continue
                }
                flushInlineRun()
                if let block = block(node, depth: depth), !block.isEmpty {
                    result.append(block)
                }
            }
            flushInlineRun()
            return result
        }

        private func joined(_ nodes: [JSONValue], depth: Int) -> String {
            blocks(nodes, depth: depth).joined(separator: "\n\n")
        }

        // MARK: Blocks

        private func block(_ node: JSONValue, depth: Int) -> String? {
            guard enter() else { return nil }
            let content = children(of: node)
            let attributes = node["attrs"]
            switch type(of: node) {
            case "doc":
                return joined(content, depth: depth + 1)
            case "paragraph":
                return inline(content, depth: depth + 1).trimmingCharacters(in: .whitespacesAndNewlines)
            case "heading":
                let level = min(max(attributes?["level"]?.intValue ?? 1, 1), 6)
                let title = inline(content, depth: depth + 1)
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespaces)
                return title.isEmpty ? nil : "\(String(repeating: "#", count: level)) \(title)"
            case "bulletList":
                return list(content, start: nil, depth: depth)
            case "orderedList":
                return list(content, start: attributes?["order"]?.intValue ?? 1, depth: depth)
            case "taskList":
                return taskList(content, depth: depth)
            case "decisionList":
                return content.compactMap { item -> String? in
                    guard enter() else { return nil }
                    let text = inline(children(of: item), depth: depth + 2)
                        .replacingOccurrences(of: "\n", with: " ")
                    return text.isEmpty ? nil : "- Decision: \(text)"
                }.joined(separator: "\n")
            case "blockquote":
                return quote(joined(content, depth: depth + 1))
            case "panel":
                let kind = attributes?["panelType"]?.stringValue?.lowercased() ?? ""
                let titles = [
                    "info": "Info", "note": "Note", "warning": "Warning", "success": "Success", "error": "Error",
                    "tip": "Tip"
                ]
                let body = joined(content, depth: depth + 1)
                let heading = "**\(titles[kind] ?? "Panel")**"
                return quote(body.isEmpty ? heading : "\(heading)\n\n\(body)")
            case "codeBlock":
                return codeBlock(node)
            case "rule":
                return "---"
            case "table":
                return table(content, depth: depth)
            case "mediaSingle", "mediaGroup":
                return content.compactMap { child -> String? in
                    switch type(of: child) {
                    case "media":
                        return enter() ? media(child) : nil
                    case "caption":
                        guard enter() else { return nil }
                        let caption = inline(children(of: child), depth: depth + 2)
                            .replacingOccurrences(of: "\n", with: " ")
                        return caption.isEmpty ? nil : "*\(caption)*"
                    default:
                        return block(child, depth: depth + 1)
                    }
                }.joined(separator: "\n")
            case "media":
                return media(node)
            case "expand", "nestedExpand":
                let title = label(attributes?["title"]?.stringValue, limit: 200)
                let heading = title.map { "**Expand: \($0)**" } ?? "**Expand**"
                let body = joined(content, depth: depth + 1)
                return body.isEmpty ? heading : "\(heading)\n\n\(body)"
            case "layoutSection", "layoutColumn", "tableRow", "tableCell", "tableHeader", "listItem", "taskItem",
                 "blockTaskItem", "decisionItem", "caption":
                // Containers met outside their usual parent keep their content.
                return joined(content, depth: depth + 1)
            case "extension", "bodiedExtension", "multiBodiedExtension", "extensionFrame":
                let note = macroNote(attributes)
                let body = joined(content, depth: depth + 1)
                return body.isEmpty ? note : "\(note)\n\n\(body)"
            case "blockCard", "embedCard":
                return card(attributes)
            default:
                return unsupported(node, depth: depth)
            }
        }

        private func unsupported(_ node: JSONValue, depth: Int) -> String? {
            let name = label(type(of: node), limit: 40) ?? "unnamed node"
            unsupportedTypes.insert(name)
            let note = "[Unsupported Confluence content: \(name)]"
            let content = children(of: node)
            if !content.isEmpty {
                let body = joined(content, depth: depth + 1)
                return body.isEmpty ? note : "\(note)\n\n\(body)"
            }
            if let text = node["text"]?.stringValue?.nilIfBlank {
                return "\(note) \(text)"
            }
            return note
        }

        private func macroNote(_ attributes: JSONValue?) -> String {
            let key = label(attributes?["extensionKey"]?.stringValue, limit: 60)
            let title = label(
                attributes?["parameters"]?["macroMetadata"]?["title"]?.stringValue
                    ?? attributes?["text"]?.stringValue,
                limit: 120
            )
            var note = "[Confluence macro"
            if let key {
                note += " \"\(key)\""
            }
            if let title, title != key {
                note += " (\(title))"
            }
            return note + " not rendered]"
        }

        private func card(_ attributes: JSONValue?) -> String {
            guard let target = safeLinkTarget(attributes?["url"]?.stringValue, siteURL: siteURL) else {
                return "[Smart link]"
            }
            return "[\(target)](\(target))"
        }

        private func media(_ node: JSONValue) -> String {
            let attributes = node["attrs"]
            let alternative = label(attributes?["alt"]?.stringValue, limit: 160)
            if attributes?["type"]?.stringValue == "external" || attributes?["type"]?.stringValue == "link",
               let target = safeLinkTarget(attributes?["url"]?.stringValue, siteURL: siteURL) {
                return "[Image: \(escapeLinkText(alternative ?? "external"))](\(target))"
            }
            var parts: [String] = []
            if let alternative {
                parts.append(alternative)
            }
            if let identifier = label(attributes?["id"]?.stringValue, limit: 80) {
                parts.append("media ID \(identifier)")
            }
            return parts.isEmpty ? "[Attachment]" : "[Attachment: \(parts.joined(separator: ", "))]"
        }

        private func codeBlock(_ node: JSONValue) -> String {
            var code = ""
            for child in children(of: node) {
                guard enter() else { break }
                if type(of: child) == "hardBreak" {
                    code += "\n"
                } else {
                    code += child["text"]?.stringValue ?? ""
                }
            }
            let language = (node["attrs"]?["language"]?.stringValue ?? "").filter {
                $0.isASCII && ($0.isLetter || $0.isNumber || "+#._-".contains($0))
            }
            var longestRun = 0
            var run = 0
            for character in code {
                run = character == "`" ? run + 1 : 0
                longestRun = max(longestRun, run)
            }
            let fence = String(repeating: "`", count: max(3, longestRun + 1))
            return "\(fence)\(String(language.prefix(32)))\n\(code)\n\(fence)"
        }

        private func quote(_ text: String) -> String {
            text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> \($0)" }
                .joined(separator: "\n")
        }

        private func prefixed(_ marker: String, _ body: String) -> String {
            let indentation = String(repeating: " ", count: marker.count)
            let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
            guard !lines.isEmpty else { return marker.trimmingCharacters(in: .whitespaces) }
            return lines.enumerated().map { index, line in
                if index == 0 { return marker + line }
                return line.isEmpty ? "" : indentation + line
            }.joined(separator: "\n")
        }

        /// Blocks of one list item: a nested list follows its paragraph
        /// directly, other blocks are separated by a blank line.
        private func listItemBody(_ nodes: [JSONValue], depth: Int) -> String {
            var body = ""
            var pendingInline: [JSONValue] = []
            func append(_ text: String, tight: Bool) {
                guard !text.isEmpty else { return }
                if !body.isEmpty {
                    body += tight ? "\n" : "\n\n"
                }
                body += text
            }
            func flush() {
                guard !pendingInline.isEmpty else { return }
                append(inline(pendingInline, depth: depth).trimmingCharacters(in: .whitespacesAndNewlines), tight: false)
                pendingInline = []
            }
            for node in nodes {
                if nodeLimitReached { break }
                let nodeType = type(of: node)
                if inlineTypes.contains(nodeType) {
                    pendingInline.append(node)
                    continue
                }
                flush()
                append(block(node, depth: depth) ?? "", tight: listTypes.contains(nodeType))
            }
            flush()
            return body
        }

        private func list(_ items: [JSONValue], start: Int?, depth: Int) -> String {
            guard depth < limits.maximumDepth else {
                depthLimitReached = true
                return depthNotice
            }
            var number = start ?? 1
            var lines: [String] = []
            for item in items {
                guard enter() else { break }
                if type(of: item) == "listItem" {
                    let marker = start == nil ? "- " : "\(number). "
                    number += 1
                    lines.append(prefixed(marker, listItemBody(children(of: item), depth: depth + 2)))
                } else if let nested = block(item, depth: depth + 1), !nested.isEmpty {
                    lines.append(prefixed("  ", nested))
                }
            }
            return lines.joined(separator: "\n")
        }

        private func taskList(_ items: [JSONValue], depth: Int) -> String {
            guard depth < limits.maximumDepth else {
                depthLimitReached = true
                return depthNotice
            }
            var lines: [String] = []
            for item in items {
                guard enter() else { break }
                switch type(of: item) {
                case "taskItem", "blockTaskItem":
                    let done = item["attrs"]?["state"]?.stringValue?.uppercased() == "DONE"
                    lines.append(prefixed(done ? "- [x] " : "- [ ] ", listItemBody(children(of: item), depth: depth + 2)))
                default:
                    if let nested = block(item, depth: depth + 1), !nested.isEmpty {
                        lines.append(prefixed("  ", nested))
                    }
                }
            }
            return lines.joined(separator: "\n")
        }

        private func table(_ rows: [JSONValue], depth: Int) -> String? {
            guard depth < limits.maximumDepth else {
                depthLimitReached = true
                return depthNotice
            }
            var renderedRows: [(cells: [String], isHeader: Bool)] = []
            for row in rows {
                guard enter() else { break }
                guard type(of: row) == "tableRow" else { continue }
                var cells: [String] = []
                var headerCells = 0
                for cell in children(of: row) {
                    guard enter() else { break }
                    if type(of: cell) == "tableHeader" {
                        headerCells += 1
                    }
                    cells.append(tableCell(joined(children(of: cell), depth: depth + 3)))
                }
                renderedRows.append((cells, !cells.isEmpty && headerCells == cells.count))
            }
            let columns = renderedRows.map(\.cells.count).max() ?? 0
            guard columns > 0 else { return nil }
            func line(_ cells: [String]) -> String {
                let padded = cells + Array(repeating: "", count: columns - cells.count)
                return "| " + padded.joined(separator: " | ") + " |"
            }
            var lines: [String] = []
            var body = renderedRows[...]
            if let first = renderedRows.first, first.isHeader {
                lines.append(line(first.cells))
                body = renderedRows.dropFirst()
            } else {
                lines.append(line([]))
            }
            lines.append(line(Array(repeating: "---", count: columns)))
            lines += body.map { line($0.cells) }
            return lines.joined(separator: "\n")
        }

        private func tableCell(_ text: String) -> String {
            text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: "<br>")
                .replacingOccurrences(of: "|", with: "\\|")
        }

        // MARK: Inline

        func inline(_ nodes: [JSONValue], depth: Int) -> String {
            guard depth <= limits.maximumDepth else {
                depthLimitReached = true
                return nodes.isEmpty ? "" : depthNotice
            }
            var result = ""
            for node in nodes {
                guard enter() else { break }
                result += inlineNode(node, depth: depth)
            }
            return result
        }

        private func inlineNode(_ node: JSONValue, depth: Int) -> String {
            let attributes = node["attrs"]
            switch type(of: node) {
            case "text":
                return text(node)
            case "hardBreak":
                return "\n"
            case "mention":
                if let name = label(attributes?["text"]?.stringValue, limit: 120) {
                    return name.hasPrefix("@") ? name : "@\(name)"
                }
                return label(attributes?["id"]?.stringValue).map { "@user:\($0)" } ?? "@unknown"
            case "emoji":
                return label(attributes?["text"]?.stringValue, limit: 40)
                    ?? label(attributes?["shortName"]?.stringValue, limit: 40) ?? ""
            case "date":
                return date(attributes?["timestamp"])
            case "status":
                return label(attributes?["text"]?.stringValue, limit: 80).map { "[Status: \($0)]" } ?? ""
            case "inlineCard":
                return card(attributes)
            case "mediaInline":
                return media(node)
            case "placeholder":
                return label(attributes?["text"]?.stringValue, limit: 200) ?? ""
            case "inlineExtension":
                return macroNote(attributes)
            default:
                let name = label(type(of: node), limit: 40) ?? "unnamed node"
                unsupportedTypes.insert(name)
                let note = "[Unsupported Confluence content: \(name)]"
                let content = children(of: node)
                if !content.isEmpty {
                    return "\(note) \(inline(content, depth: depth + 1))"
                }
                if let text = node["text"]?.stringValue?.nilIfBlank {
                    return "\(note) \(text)"
                }
                return note
            }
        }

        private func date(_ value: JSONValue?) -> String {
            let milliseconds = value?.stringValue.flatMap { Double($0) } ?? value?.numberValue
            guard let milliseconds, milliseconds.isFinite, abs(milliseconds) < 1e14 else { return "[date]" }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate]
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            return formatter.string(from: Date(timeIntervalSince1970: milliseconds / 1_000))
        }

        private func text(_ node: JSONValue) -> String {
            var value = node["text"]?.stringValue ?? ""
            guard !value.isEmpty else { return "" }
            let marks = node["marks"]?.arrayValue ?? []
            let types = Set(marks.compactMap { $0["type"]?.stringValue })
            if types.contains("code") {
                value = inlineCode(value)
            } else {
                if types.contains("strong") { value = wrap(value, with: "**") }
                if types.contains("em") { value = wrap(value, with: "*") }
                if types.contains("strike") { value = wrap(value, with: "~~") }
            }
            guard let link = marks.first(where: { $0["type"]?.stringValue == "link" }) else { return value }
            let href = link["attrs"]?["href"]?.stringValue
            if href?.trimmingCharacters(in: .whitespaces).hasPrefix("#") == true {
                return value
            }
            guard let target = safeLinkTarget(href, siteURL: siteURL) else {
                return "\(value) [link omitted: unsupported target]"
            }
            let core = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !core.isEmpty else { return value }
            return wrapCore(value) { "[\(self.escapeLinkText($0))](\(target))" }
        }

        /// Applies `transform` to the text without its leading and trailing
        /// whitespace, which Markdown delimiters must not touch.
        private func wrapCore(_ value: String, _ transform: (String) -> String) -> String {
            let leading = value.prefix(while: \.isWhitespace)
            let trailing = String(value.reversed().prefix(while: \.isWhitespace).reversed())
            guard leading.count < value.count else { return value }
            let core = String(value.dropFirst(leading.count).dropLast(trailing.count))
            return leading + transform(core) + trailing
        }

        private func wrap(_ value: String, with delimiter: String) -> String {
            wrapCore(value) { "\(delimiter)\($0)\(delimiter)" }
        }

        private func inlineCode(_ value: String) -> String {
            let flattened = value.replacingOccurrences(of: "\n", with: " ")
            var longestRun = 0
            var run = 0
            for character in flattened {
                run = character == "`" ? run + 1 : 0
                longestRun = max(longestRun, run)
            }
            let delimiter = String(repeating: "`", count: longestRun + 1)
            let padding = flattened.hasPrefix("`") || flattened.hasSuffix("`") ? " " : ""
            return "\(delimiter)\(padding)\(flattened)\(padding)\(delimiter)"
        }

        func escapeLinkText(_ value: String) -> String {
            value
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
        }
    }
}
