//
//  CoreFeatureNameDetector.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation

/// Finds the references to optional features in core sources.
///
/// The forbidden names come only from feature declarations, as the generated
/// catalog carries them: no name and no file is listed here.
struct CoreFeatureNameDetector {
    struct Finding: Hashable {
        let line: Int
        let name: String
    }

    private enum Rule {
        /// A reference wherever it appears: IDs, products, source folders, and
        /// declared tool aliases.
        case name
        /// An ID of a single word cannot be told from ordinary text, such as the
        /// name of a platform: it counts only where it is used as an ID, that is
        /// as `feature:<id>` or as the argument of an identifier (`id: "<id>"`).
        case wordID
        /// A tool namespace. It is read only in string literals and comments, so
        /// that a member access in code is not taken for a tool name.
        case namespace
    }

    private struct Forbidden: Hashable {
        let name: [UInt8]
        let rule: Rule
    }

    /// By first byte, so that a word is compared only with the few names that
    /// can start it.
    private var forbidden: [UInt8: Set<Forbidden>] = [:]

    /// - Parameter declarations: catalog records as JSON
    ///   (`ZenBundledFeatureMetadata.declarationJSON`).
    init(declarations: [String]) throws {
        for json in declarations {
            let declaration = try JSONDecoder().decode(Declaration.self, from: Data(json.utf8))
            let host = declaration.host
            for id in [declaration.id, declaration.productName] + (host?.legacyIDs ?? []) {
                forbid(id, id.contains("-") ? .name : .wordID)
            }
            let folder = URL(fileURLWithPath: declaration.sourceRelativePath).lastPathComponent
            for name in [declaration.sourceRelativePath, folder] + (declaration.toolNameAliases ?? []) {
                forbid(name, .name)
            }
            for prefix in declaration.toolNamePrefixes ?? [] {
                forbid(prefix, .namespace)
            }
            // A tool the host block names may be of an earlier namespace.
            let hostTools = (host?.consentRequiredTools ?? [])
                + (host?.liveFrameTools ?? [])
                + (host?.services ?? []).map(\.tool)
                + Array((host?.toolFileAccess ?? [:]).keys)
            for tool in hostTools {
                if let dot = tool.lastIndex(of: ".") {
                    forbid(String(tool[...dot]), .namespace)
                } else {
                    forbid(tool, .name)
                }
            }
        }
    }

    private mutating func forbid(_ name: String, _ rule: Rule) {
        let bytes = Array(name.utf8)
        if let first = bytes.first {
            forbidden[first, default: []].insert(Forbidden(name: bytes, rule: rule))
        }
    }

    private struct Declaration: Decodable {
        struct Host: Decodable {
            struct Service: Decodable {
                let tool: String
            }

            /// Only the tool names of the keys matter.
            struct FileAccess: Decodable {}

            let legacyIDs: [String]?
            let consentRequiredTools: [String]?
            let liveFrameTools: [String]?
            let services: [Service]?
            let toolFileAccess: [String: FileAccess]?
        }

        let id: String
        let productName: String
        let sourceRelativePath: String
        let toolNamePrefixes: [String]?
        let toolNameAliases: [String]?
        let host: Host?
    }

    /// The references in `source`, in order of appearance. A name inside a
    /// longer one, such as a folder inside its path, is not reported again.
    func findings(in source: String) -> [Finding] {
        let bytes = Array(source.utf8)
        let text = SwiftTextLexer.textOnly(bytes)
        var findings: [Finding] = []
        var reported = 0
        var line = 1
        var counted = 0
        for offset in bytes.indices where Self.startsWord(bytes, at: offset) {
            guard offset >= reported, let candidates = forbidden[bytes[offset]] else {
                continue
            }
            let longest = candidates
                .compactMap { Self.reference(to: $0, in: bytes, text: text, at: offset) }
                .max { $0.count < $1.count }
            if let longest {
                line += bytes[counted..<offset].count { $0 == UInt8(ascii: "\n") }
                counted = offset
                reported = offset + longest.count
                findings.append(Finding(line: line, name: String(decoding: longest, as: UTF8.self)))
            }
        }
        return findings
    }

    // MARK: - Rules

    /// SwiftPM's manifest directive, which starts like a feature ID.
    private static let toolsVersionDirective = Array("swift-tools-version".utf8)

    /// Endings that make `<namespace><ending>` a domain rather than a tool name.
    private static let domainEndings = Set(["com", "org", "net", "io"].map { Array($0.utf8) })

    /// The reference to `forbidden` that starts at `offset`, if there is one.
    private static func reference(to forbidden: Forbidden, in bytes: [UInt8], text: [UInt8], at offset: Int) -> [UInt8]? {
        let name = forbidden.name
        if forbidden.rule == .namespace {
            return matches(name, in: text, at: offset) ? toolReference(of: name, in: text, at: offset) : nil
        }
        guard matches(name, in: bytes, at: offset),
              !isWord(byte(bytes, at: offset + name.count)),
              !matches(toolsVersionDirective, in: bytes, at: offset),
              forbidden.rule == .name || isUsedAsID(length: name.count, in: bytes, at: offset) else {
            return nil
        }
        return name
    }

    /// Whether the word ID at `offset` is written as `feature:<id>` or as
    /// `id: "<id>"`, the label being any that ends in `id`.
    private static func isUsedAsID(length: Int, in bytes: [UInt8], at offset: Int) -> Bool {
        let prefix = String(decoding: bytes[max(0, offset - 80)..<offset], as: UTF8.self)
        if prefix.hasSuffix("feature:") {
            return true
        }
        guard byte(bytes, at: offset + length) == UInt8(ascii: "\""), prefix.hasSuffix("\"") else {
            return false
        }
        let label = prefix.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        guard label.hasSuffix(":") else {
            return false
        }
        let identifier = String(
            label.dropLast().reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed()
        )
        return identifier == "id" || identifier.hasSuffix("ID") || identifier.hasSuffix("Id")
    }

    /// The reference made by `namespace` at `offset`, if it names a tool there:
    /// a namespace followed by a name or `*`, or a literal that is the namespace
    /// alone or followed by an interpolation (`"sample."`, `"sample.\(verb)"`).
    private static func toolReference(of namespace: [UInt8], in text: [UInt8], at offset: Int) -> [UInt8]? {
        let previous = byte(text, at: offset - 1)
        // `api.example.com` is one dotted name.
        if previous == UInt8(ascii: "."), isWord(byte(text, at: offset - 2)) {
            return nil
        }
        let start = offset + namespace.count
        let first = byte(text, at: start)
        let isDotted = namespace.last == UInt8(ascii: ".")
        if first == UInt8(ascii: "*") {
            return namespace + [first]
        }
        if isDotted, previous == UInt8(ascii: "\""), first == UInt8(ascii: "\"") || first == UInt8(ascii: "\\") {
            return namespace
        }
        // A prefix without a dot is part of a CamelCase name: `SampleRead`.
        guard isDotted ? isLetter(first) || first == UInt8(ascii: "_") : isUppercase(first) || isDigit(first) else {
            return nil
        }
        var end = start
        while isWord(byte(text, at: end)) {
            end += 1
        }
        if domainEndings.contains(Array(text[start..<end])) {
            return nil
        }
        // A file path component, such as `/SampleDefault.toolchain/`.
        let next = byte(text, at: end)
        if previous == UInt8(ascii: "/"),
           next == UInt8(ascii: "/") || next == UInt8(ascii: ".") && isLetter(byte(text, at: end + 1)) {
            return nil
        }
        return Array(text[offset..<end])
    }

    // MARK: - Bytes

    private static func byte(_ bytes: [UInt8], at offset: Int) -> UInt8 {
        bytes.indices.contains(offset) ? bytes[offset] : 0
    }

    private static func matches(_ name: [UInt8], in bytes: [UInt8], at offset: Int) -> Bool {
        offset + name.count <= bytes.count && bytes[offset..<offset + name.count].elementsEqual(name)
    }

    private static func startsWord(_ bytes: [UInt8], at offset: Int) -> Bool {
        isWord(bytes[offset]) && !isWord(byte(bytes, at: offset - 1))
    }

    private static func isUppercase(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        isUppercase(byte) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private static func isWord(_ byte: UInt8) -> Bool {
        isLetter(byte) || isDigit(byte) || byte == UInt8(ascii: "_")
    }
}

/// Splits Swift source into code and text. It reads line and nested block
/// comments, plain, multiline and raw string literals with their
/// interpolations, and `#/…/#` literals. Bare `/…/` regex literals are not
/// recognized; the core has none.
private struct SwiftTextLexer {
    private let source: [UInt8]
    private var text: [UInt8]
    private var offset = 0

    /// `source` with everything but comments and string literals blanked.
    /// Offsets and line breaks are preserved.
    static func textOnly(_ source: [UInt8]) -> [UInt8] {
        var lexer = SwiftTextLexer(
            source: source,
            text: source.map { $0 == UInt8(ascii: "\n") ? $0 : UInt8(ascii: " ") }
        )
        lexer.code(isInterpolation: false)
        return lexer.text
    }

    private init(source: [UInt8], text: [UInt8]) {
        self.source = source
        self.text = text
    }

    private func starts(_ token: String) -> Bool {
        var index = offset
        for byte in token.utf8 {
            guard index < source.count, source[index] == byte else {
                return false
            }
            index += 1
        }
        return true
    }

    private mutating func keep(_ count: Int) {
        for _ in 0..<count where offset < source.count {
            text[offset] = source[offset]
            offset += 1
        }
    }

    /// Reads code, up to the end of the source or, inside an interpolation, up
    /// to the parenthesis that closes it.
    private mutating func code(isInterpolation: Bool) {
        var depth = 0
        while offset < source.count {
            switch source[offset] {
            case UInt8(ascii: "/") where starts("//"):
                while offset < source.count, source[offset] != UInt8(ascii: "\n") {
                    keep(1)
                }
            case UInt8(ascii: "/") where starts("/*"):
                blockComment()
            case UInt8(ascii: "\""):
                string(hashes: "")
            case UInt8(ascii: "#"):
                poundLiteral()
            case UInt8(ascii: "("):
                depth += 1
                offset += 1
            case UInt8(ascii: ")"):
                if isInterpolation && depth == 0 {
                    return
                }
                depth -= 1
                offset += 1
            default:
                offset += 1
            }
        }
    }

    /// A raw string or a `#/…/#` literal; any other `#` is code.
    private mutating func poundLiteral() {
        var hashes = ""
        while starts("#") {
            hashes += "#"
            offset += 1
        }
        if starts("\"") {
            string(hashes: hashes)
        } else if starts("/") {
            repeat {
                keep(1)
            } while offset < source.count && !starts("/" + hashes) && !starts("\n")
            keep(1 + hashes.utf8.count)
        }
    }

    private mutating func blockComment() {
        var depth = 0
        repeat {
            if starts("/*") {
                depth += 1
                keep(2)
            } else if starts("*/") {
                depth -= 1
                keep(2)
            } else {
                keep(1)
            }
        } while depth > 0 && offset < source.count
    }

    private mutating func string(hashes: String) {
        let isMultiline = starts("\"\"\"")
        let quotes = isMultiline ? "\"\"\"" : "\""
        let terminator = quotes + hashes
        let escape = "\\" + hashes
        keep(quotes.utf8.count)
        while offset < source.count {
            switch source[offset] {
            case UInt8(ascii: "\"") where starts(terminator):
                keep(terminator.utf8.count)
                return
            case UInt8(ascii: "\\") where starts(escape):
                keep(escape.utf8.count)
                if starts("(") {
                    keep(1)
                    code(isInterpolation: true)
                }
                // The escaped character, or the end of the interpolation.
                keep(1)
            case UInt8(ascii: "\n") where !isMultiline:
                return
            default:
                keep(1)
            }
        }
    }
}
